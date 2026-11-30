defmodule Readout.Accounts do
  @moduledoc """
  Team accounts: sign-in, invitations, members, roles and profiles.

  There is no open registration. The first owner is created on the first-run
  setup screen, and everyone else joins through an invitation.

  Functions that act on behalf of someone take a `%Scope{}` first and check it
  with `Readout.Policy`. Functions that end or change someone's sessions return
  the affected session tokens so the web layer can disconnect their LiveViews.
  """

  import Ecto.Query, warn: false

  alias Readout.{Audit, Policy, Repo, Workspace}
  alias Readout.Accounts.{Invitation, Membership, Scope, User, UserNotifier, UserToken}

  @doc "Subscribes to member and invitation changes in the current workspace."
  def subscribe_members(%Scope{} = scope) do
    with :ok <- Policy.authorize(scope, :view_members, :workspace),
         do:
           Phoenix.PubSub.subscribe(
             Readout.PubSub,
             Workspace.topic(Scope.workspace_id(scope), "members")
           )
  end

  defp broadcast_members(workspace_id, message) do
    Phoenix.PubSub.broadcast(Readout.PubSub, Workspace.topic(workspace_id, "members"), message)
  end

  ## Database getters

  @doc "Gets a user by email."
  def get_user_by_email(email) when is_binary(email) do
    Repo.get_by(User, email: email)
  end

  @doc """
  Gets an active user by email and password. Deactivated users can't sign in.
  """
  def get_user_by_email_and_password(email, password)
      when is_binary(email) and is_binary(password) do
    user = Repo.get_by(User, email: email)

    if User.valid_password?(user, password) and User.active?(user), do: user
  end

  @doc "Gets a single user. Raises if not found."
  def get_user!(id), do: Repo.get!(User, id)

  ## First run

  @doc "Whether any account exists. The setup screen is only open when not."
  def any_users?, do: Repo.exists?(User)

  def change_setup(attrs \\ %{}) do
    User.create_changeset(%User{}, attrs, :owner)
  end

  @doc """
  Creates the first owner. Fails with `{:error, :already_set_up}` once any user
  exists, so the setup screen can't be replayed.
  """
  def bootstrap_owner(attrs) do
    Audit.transact(fn ->
      # Serialise concurrent first-run submissions.
      Repo.query!("SELECT pg_advisory_xact_lock(hashtext('readout:bootstrap'))")

      if any_users?() do
        {:error, :already_set_up}
      else
        with {:ok, user} <- %User{} |> User.create_changeset(attrs, :owner) |> Repo.insert() do
          scope = Scope.for_user(user)
          Audit.log(scope, "workspace.created", scope.workspace)
          {:ok, user}
        end
      end
    end)
  end

  ## Members

  @doc "Lists the current workspace's members and their workspace roles."
  def list_members(%Scope{} = scope, opts \\ []) do
    if Policy.can?(scope, :view_members, :workspace) do
      scope
      |> member_query()
      |> filter_members(opts)
      |> order_by([u], asc: fragment("lower(coalesce(nullif(?, ''), ?))", u.name, u.email))
      |> select_merge([_u, m], %{workspace_role: m.role})
      |> Repo.all()
    else
      []
    end
  end

  def get_member(%Scope{} = scope, id) do
    with :ok <- Policy.authorize(scope, :view_members, :workspace),
         {:ok, _} <- Ecto.UUID.cast(id) do
      from([u, m] in member_query(scope),
        where: u.id == ^id,
        select_merge: %{workspace_role: m.role}
      )
      |> Repo.one()
    else
      _ -> nil
    end
  end

  defp member_query(scope) do
    from u in User,
      join: m in Membership,
      on: m.user_id == u.id and m.workspace_id == ^Scope.workspace_id(scope),
      where: u.role != :owner
  end

  defp filter_members(query, opts) do
    Enum.reduce(opts, query, fn
      {:query, text}, q when is_binary(text) and text != "" ->
        pattern = "%" <> Audit.escape_like(String.trim(text)) <> "%"
        where(q, [u], ilike(u.name, ^pattern) or ilike(u.email, ^pattern))

      {:role, role}, q when role not in [nil, ""] ->
        case parse_membership_role(role) do
          nil -> q
          role -> where(q, [_u, m], m.role == ^role)
        end

      {:status, "active"}, q ->
        where(q, [u], is_nil(u.deactivated_at))

      {:status, "deactivated"}, q ->
        where(q, [u], not is_nil(u.deactivated_at))

      _, q ->
        q
    end)
  end

  def count_members(%Scope{} = scope) do
    with :ok <- Policy.authorize(scope, :view_members, :workspace) do
      from(u in member_query(scope),
        select: %{
          total: count(u.id),
          active: filter(count(u.id), is_nil(u.deactivated_at)),
          deactivated: filter(count(u.id), not is_nil(u.deactivated_at))
        }
      )
      |> Repo.one()
    end
  end

  @doc "Checks whether an active person can enter a specific workspace."
  def workspace_access?(%User{} = user, workspace_id) do
    match?({:ok, %Scope{}}, Workspace.select(%Scope{user: user}, workspace_id))
  end

  def change_role(%Scope{} = scope, %User{id: id}, role) do
    update_local_membership(scope, id, role)
  end

  def remove_member(%Scope{} = scope, %User{id: id}) do
    update_local_membership(scope, id, :remove)
  end

  defp update_local_membership(scope, user_id, operation) do
    with :ok <- Policy.authorize(scope, :manage_members, :workspace) do
      workspace_id = Scope.workspace_id(scope)

      change_membership(scope, workspace_id, user_id, operation, fn user, membership ->
        with %Membership{} <- membership || {:error, :unauthorized},
             :ok <- Policy.authorize(scope, :manage_membership, {membership, user}) do
          :ok
        end
      end)
    end
  end

  ## System-wide user administration

  def list_users(%Scope{} = scope, opts \\ []) do
    with :ok <- Policy.authorize(scope, :manage_users, :system) do
      User
      |> filter_members(Keyword.delete(opts, :role))
      |> order_by(asc: :email)
      |> preload(memberships: :workspace)
      |> Repo.all()
    else
      _ -> []
    end
  end

  def get_system_user(%Scope{} = scope, id) do
    with :ok <- Policy.authorize(scope, :manage_users, :system),
         {:ok, _} <- Ecto.UUID.cast(id),
         do: Repo.get(User, id) |> Repo.preload(memberships: :workspace),
         else: (_ -> nil)
  end

  def put_membership(%Scope{} = scope, workspace_id, user_id, role) do
    with :ok <- Policy.authorize(scope, :manage_users, :system),
         {:ok, selected} <- Workspace.select(scope, workspace_id) do
      change_membership(selected, workspace_id, user_id, role, fn _user, _membership -> :ok end)
    end
  end

  def remove_membership(%Scope{} = scope, workspace_id, user_id) do
    with :ok <- Policy.authorize(scope, :manage_users, :system) do
      change_membership(scope, workspace_id, user_id, :remove, fn _user, membership ->
        if membership, do: :ok, else: {:error, :not_found}
      end)
    end
  end

  defp change_membership(scope, workspace_id, user_id, operation, authorize) do
    with {:ok, _} <- Ecto.UUID.cast(workspace_id),
         {:ok, _} <- Ecto.UUID.cast(user_id),
         {:ok, role} <- membership_operation(operation) do
      Audit.transact(fn ->
        user = Repo.one(from u in User, where: u.id == ^user_id, lock: "FOR UPDATE")
        membership = Repo.get_by(Membership, workspace_id: workspace_id, user_id: user_id)

        with %User{} <- user || {:error, :not_found},
             :ok <- authorize.(user, membership),
             :ok <- authorize_membership_role(scope, role),
             {:ok, updated} <- write_membership(scope, user, workspace_id, membership, role) do
          {:ok, {%{user | workspace_role: updated && updated.role}, session_tokens(user)}}
        end
      end)
      |> tap(fn
        {:ok, _} -> broadcast_members(workspace_id, {:member_updated, user_id})
        _ -> :ok
      end)
    else
      :error -> {:error, :not_found}
      error -> error
    end
  end

  defp membership_operation(:remove), do: {:ok, :remove}

  defp membership_operation(role) do
    case parse_membership_role(role) do
      nil -> {:error, :invalid_role}
      role -> {:ok, role}
    end
  end

  defp parse_membership_role(role) do
    Enum.find(Membership.roles(), &(&1 == role or Atom.to_string(&1) == role))
  end

  defp authorize_membership_role(_scope, :remove), do: :ok
  defp authorize_membership_role(scope, role), do: Policy.authorize(scope, :assign_role, role)

  defp write_membership(scope, user, workspace_id, membership, :remove) do
    if Policy.system_owner?(user) or
         Repo.exists?(
           from m in Membership,
             where: m.user_id == ^user.id and m.workspace_id != ^workspace_id
         ) do
      Repo.delete!(membership)

      documents =
        from d in Readout.Documents.Document, where: d.workspace_id == ^workspace_id, select: d.id

      Repo.delete_all(
        from m in Readout.Documents.Member,
          where: m.user_id == ^user.id and m.document_id in subquery(documents)
      )

      Repo.delete_all(
        from s in Readout.Notifications.Subscription,
          where: s.user_id == ^user.id and s.workspace_id == ^workspace_id
      )

      Audit.log(scope, "membership.removed", %{membership | user: user}, %{from: membership.role})

      {:ok, nil}
    else
      {:error, :last_membership}
    end
  end

  defp write_membership(_scope, _user, _workspace_id, %Membership{role: role} = membership, role),
    do: {:ok, membership}

  defp write_membership(scope, user, workspace_id, membership, role) do
    changeset =
      (membership || %Membership{user_id: user.id, workspace_id: workspace_id})
      |> Membership.changeset(role)

    with {:ok, updated} <- Repo.insert_or_update(changeset) do
      action = if membership, do: "membership.updated", else: "membership.created"

      Audit.log(scope, action, %{updated | user: user}, %{
        from: membership && membership.role,
        to: role
      })

      {:ok, updated}
    end
  end

  @doc "Changes whether a person is a system owner."
  def set_owner(%Scope{} = scope, %User{id: id}, owner?) when is_boolean(owner?) do
    global_user_change(scope, id, :change_role, fn target ->
      role = if owner?, do: :owner, else: :member

      with :ok <- ensure_owner_remains(target, role),
           :ok <- ensure_membership_for_role(target, role),
           {:ok, user} <- target |> User.role_changeset(role) |> Repo.update() do
        Audit.log(system_scope(scope), "user.role_changed", user, %{from: target.role, to: role})
        {:ok, {user, session_tokens(user)}}
      end
    end)
  end

  defp ensure_membership_for_role(%User{id: id}, :member) do
    if Repo.exists?(from m in Membership, where: m.user_id == ^id),
      do: :ok,
      else: {:error, :last_membership}
  end

  defp ensure_membership_for_role(_target, _role), do: :ok

  defp ensure_owner_remains(%User{role: :owner} = target, role) when role != :owner do
    if Repo.exists?(
         from u in User,
           where: u.role == :owner and is_nil(u.deactivated_at) and u.id != ^target.id
       ),
       do: :ok,
       else: {:error, :last_owner}
  end

  defp ensure_owner_remains(_target, _role), do: :ok

  @doc "Deactivates an account and returns its deleted tokens for live disconnect."
  def deactivate_user(%Scope{} = scope, %User{id: id}) do
    global_user_change(scope, id, :deactivate, fn target ->
      with :ok <- ensure_owner_remains(target, :deactivated),
           {:ok, user} <-
             target
             |> Ecto.Changeset.change(deactivated_at: DateTime.utc_now(:second))
             |> Repo.update() do
        tokens = Repo.all_by(UserToken, user_id: user.id)
        Repo.delete_all(from t in UserToken, where: t.user_id == ^user.id)
        revoke_open_invitations_for(user.email)
        Audit.log(system_scope(scope), "user.deactivated", user)
        {:ok, {user, tokens}}
      end
    end)
  end

  defp revoke_open_invitations_for(email) do
    from(i in Invitation,
      where: i.email == ^email and is_nil(i.accepted_at) and is_nil(i.revoked_at)
    )
    |> Repo.update_all(set: [revoked_at: DateTime.utc_now(:second)])
  end

  def reactivate_user(%Scope{} = scope, %User{id: id}) do
    global_user_change(scope, id, :reactivate, fn target ->
      with {:ok, user} <- target |> Ecto.Changeset.change(deactivated_at: nil) |> Repo.update() do
        Audit.log(system_scope(scope), "user.reactivated", user)
        {:ok, user}
      end
    end)
  end

  defp global_user_change(scope, id, action, update) do
    Audit.transact(fn ->
      lock_global_roles()
      actor = Repo.get(User, scope.user.id)
      target = Repo.one(from u in User, where: u.id == ^id, lock: "FOR UPDATE")

      with %User{} <- target || {:error, :not_found},
           :ok <- Policy.authorize(%{scope | user: actor}, action, target),
           do: update.(target)
    end)
    |> tap(fn
      {:ok, _} -> broadcast_user_memberships(id)
      _ -> :ok
    end)
  end

  defp lock_global_roles do
    Repo.query!("SELECT pg_advisory_xact_lock(hashtext('readout:global-roles'))")
    Repo.query!("SELECT set_config('readout.memberships_managed', 'on', true)")
  end

  defp system_scope(scope), do: %{scope | workspace: nil, role: nil}

  @doc "Transfers ownership and makes the former owner an admin in the current workspace."
  def transfer_ownership(%Scope{user: actor} = scope, %User{id: id}) do
    with :ok <- Policy.authorize(scope, :transfer_ownership, :workspace) do
      Audit.transact(fn ->
        lock_global_roles()

        actor = Repo.one!(from u in User, where: u.id == ^actor.id, lock: "FOR UPDATE")
        target = Repo.one(from u in User, where: u.id == ^id, lock: "FOR UPDATE")
        workspace_id = Scope.workspace_id(scope)

        with :ok <- Policy.authorize(%{scope | user: actor}, :transfer_ownership, :workspace),
             %User{deactivated_at: nil} <- target || {:error, :invalid_target},
             true <- actor.id != target.id || {:error, :invalid_target},
             membership = Repo.get_by(Membership, user_id: actor.id, workspace_id: workspace_id),
             {:ok, _} <- write_membership(scope, actor, workspace_id, membership, :admin),
             {:ok, new_owner} <- target |> User.role_changeset(:owner) |> Repo.update(),
             {:ok, former} <- actor |> User.role_changeset(:member) |> Repo.update() do
          Audit.log(scope, "workspace.ownership_transferred", new_owner, %{from: actor.email})
          {:ok, {new_owner, session_tokens(new_owner) ++ session_tokens(former)}}
        else
          %User{} -> {:error, :invalid_target}
          error -> error
        end
      end)
      |> tap(fn
        {:ok, _} ->
          broadcast_user_memberships(id)
          broadcast_user_memberships(actor.id)

        _ ->
          :ok
      end)
    end
  end

  defp session_tokens(%User{id: id}), do: Repo.all_by(UserToken, user_id: id, context: "session")

  defp broadcast_user_memberships(id) do
    for workspace_id <-
          Repo.all(from m in Membership, where: m.user_id == ^id, select: m.workspace_id) do
      broadcast_members(workspace_id, {:member_updated, id})
    end
  end

  ## Invitations

  @doc "Lists pending invitations in the current workspace, newest first."
  def list_pending_invitations(%Scope{} = scope) do
    if Policy.can?(scope, :invite, :workspace) do
      Invitation
      |> Workspace.in_scope(scope)
      |> pending_invitations()
      |> where([i], i.role != :owner or ^Policy.can?(scope, :assign_role, :owner))
      |> order_by(desc: :inserted_at)
      |> preload(:invited_by)
      |> Repo.all()
    else
      []
    end
  end

  defp pending_invitations(query) do
    where(query, [i], is_nil(i.accepted_at) and is_nil(i.revoked_at))
  end

  def change_invitation(attrs \\ %{}) do
    Invitation.changeset(%Invitation{role: :member}, attrs)
  end

  @doc "Creates an invitation to the current workspace and returns its one-time link token."
  def create_invitation(%Scope{} = scope, attrs, url_fun \\ nil) do
    changeset = change_invitation(attrs)
    role = Ecto.Changeset.get_field(changeset, :role)

    with :ok <- Policy.authorize(scope, :invite, :workspace),
         :ok <- Policy.authorize(scope, :assign_role, role),
         :ok <- validate_invitee(scope, changeset) do
      {token, hash} = Invitation.generate_token()

      Audit.transact(fn ->
        with {:ok, invitation} <-
               changeset
               |> Ecto.Changeset.change(
                 workspace_id: scope.workspace.id,
                 invited_by_id: scope.user.id,
                 token_hash: hash,
                 expires_at: Invitation.new_expiry(),
                 last_sent_at: DateTime.utc_now(:second)
               )
               |> Repo.insert() do
          Audit.log(scope, "invitation.created", invitation, %{role: invitation.role})
          {:ok, {invitation, token}}
        end
      end)
      |> invitation_sent(scope, url_fun)
    end
  end

  defp validate_invitee(scope, changeset) do
    email = Ecto.Changeset.get_field(changeset, :email)
    user = email && get_user_by_email(email)
    role = Ecto.Changeset.get_field(changeset, :role)

    if user &&
         (Policy.system_owner?(user) or
            (role != :owner and
               Repo.exists?(
                 from m in Membership,
                   where: m.user_id == ^user.id and m.workspace_id == ^scope.workspace.id
               ))) do
      {:error,
       Ecto.Changeset.add_error(changeset, :email, "is already a member")
       |> Map.put(:action, :insert)}
    else
      :ok
    end
  end

  @doc "Issues a fresh link and expiry for a pending invitation."
  def resend_invitation(%Scope{} = scope, %Invitation{id: id}, url_fun \\ nil) do
    {token, hash} = Invitation.generate_token()

    update_invitation(scope, id, "invitation.resent",
      token_hash: hash,
      expires_at: Invitation.new_expiry(),
      last_sent_at: DateTime.utc_now(:second)
    )
    |> case do
      {:ok, invitation} -> invitation_sent({:ok, {invitation, token}}, scope, url_fun)
      error -> error
    end
  end

  @doc "Revokes a pending invitation in the current workspace."
  def revoke_invitation(%Scope{} = scope, %Invitation{id: id}) do
    update_invitation(scope, id, "invitation.revoked", revoked_at: DateTime.utc_now(:second))
    |> tap(fn
      {:ok, invitation} -> broadcast_invitation(invitation)
      _ -> :ok
    end)
  end

  defp update_invitation(scope, id, action, attrs) do
    Audit.transact(fn ->
      with :ok <- Policy.authorize(scope, :invite, :workspace),
           %Invitation{} = invitation <-
             Invitation
             |> Workspace.in_scope(scope)
             |> pending_invitations()
             |> where([i], i.id == ^id)
             |> lock("FOR UPDATE")
             |> Repo.one() || {:error, :not_pending},
           :ok <- Policy.authorize(scope, :manage_invitation, invitation),
           {:ok, updated} <- invitation |> Ecto.Changeset.change(attrs) |> Repo.update() do
        Audit.log(scope, action, updated)
        {:ok, updated}
      end
    end)
  end

  defp invitation_sent({:ok, {invitation, token}} = result, scope, url_fun) do
    broadcast_invitation(invitation)

    if is_function(url_fun, 1) and Readout.Mailer.enabled?() do
      UserNotifier.deliver_invitation(invitation, url_fun.(token), scope.user, %{
        role: ReadoutWeb.Layouts.role_label(invitation.role),
        workspace: scope.workspace.name,
        expires_on: invitation.expires_at
      })
    end

    result
  end

  defp invitation_sent(error, _scope, _url_fun), do: error

  defp broadcast_invitation(invitation) do
    broadcast_members(invitation.workspace_id, {:invitation_updated, invitation.id})
  end

  @doc "Fetches an invitation for management in the caller's workspace."
  def get_pending_invitation(%Scope{} = scope, id) do
    with {:ok, _} <- Ecto.UUID.cast(id),
         :ok <- Policy.authorize(scope, :invite, :workspace),
         %Invitation{} = invitation <-
           Invitation
           |> Workspace.in_scope(scope)
           |> pending_invitations()
           |> where([i], i.id == ^id)
           |> Repo.one(),
         :ok <- Policy.authorize(scope, :manage_invitation, invitation),
         do: invitation,
         else: (_ -> nil)
  end

  @doc "Finds a usable invitation from the raw token."
  def get_invitation_by_token(token) when is_binary(token) do
    case invitation_by_token(token, false) do
      %Invitation{} = invitation -> Repo.preload(invitation, :invited_by)
      nil -> nil
    end
  end

  def existing_invitee?(%Invitation{email: email}) do
    Repo.exists?(from u in User, where: u.email == ^email)
  end

  defp invitation_by_token(token, lock?) do
    with hash when is_binary(hash) <- Invitation.hash_encoded(token),
         query = from(i in Invitation, where: i.token_hash == ^hash),
         query = if(lock?, do: lock(query, "FOR UPDATE"), else: query),
         %Invitation{} = invitation <- Repo.one(query),
         :pending <- Invitation.status(invitation),
         %Workspace.Settings{archived_at: nil} = workspace <-
           workspace_for_invitation(invitation.workspace_id, lock?) do
      %{invitation | workspace: workspace}
    else
      _ -> nil
    end
  end

  defp workspace_for_invitation(id, lock?) do
    query = from(w in Workspace.Settings, where: w.id == ^id)
    Repo.one(if(lock?, do: lock(query, "FOR SHARE"), else: query))
  end

  def change_acceptance(%Invitation{} = invitation, attrs \\ %{}) do
    User.create_changeset(%User{email: invitation.email}, attrs, account_role(invitation.role))
  end

  @doc "Creates a confirmed account and accepts its invitation in one transaction."
  def accept_invitation(token, attrs) when is_binary(token) do
    Audit.transact(fn ->
      with %Invitation{} = invitation <- invitation_by_token(token, true) || {:error, :invalid},
           attrs = Map.new(attrs, fn {k, v} -> {to_string(k), v} end),
           attrs = Map.put(attrs, "email", invitation.email),
           {:ok, user} <-
             %User{last_workspace_id: invitation.workspace_id}
             |> User.create_changeset(attrs, account_role(invitation.role))
             |> Repo.insert(),
           {:ok, user} <- join_invited_workspace(user, invitation) do
        {:ok, {user, invitation}}
      end
    end)
    |> case do
      {:ok, {user, invitation}} ->
        broadcast_acceptance(user, invitation)
        {:ok, user}

      error ->
        error
    end
  end

  @doc "Accepts an invitation on behalf of the authenticated account it was sent to."
  def accept_existing_invitation(%Scope{user: %User{id: id}}, token) when is_binary(token) do
    Audit.transact(fn ->
      lock_global_roles()

      with %Invitation{} = invitation <- invitation_by_token(token, true) || {:error, :invalid},
           %User{deactivated_at: nil} = user <-
             Repo.one(
               from u in User,
                 where: u.id == ^id and u.email == ^invitation.email,
                 lock: "FOR UPDATE"
             ),
           :ok <- Policy.authorize(%Scope{user: user}, :accept_invitation, invitation),
           {:ok, user} <- join_invited_workspace(user, invitation) do
        {:ok, {user, invitation, session_tokens(user)}}
      else
        %User{} -> {:error, :unauthorized}
        nil -> {:error, :unauthorized}
        error -> error
      end
    end)
    |> case do
      {:ok, {user, invitation, tokens}} ->
        broadcast_acceptance(user, invitation)
        {:ok, {user, tokens}}

      error ->
        error
    end
  end

  defp account_role(:owner), do: :owner
  defp account_role(_role), do: :member

  defp join_invited_workspace(user, invitation) do
    with {:ok, user} <- grant_invited_role(user, invitation),
         {:ok, user} <-
           user
           |> Ecto.Changeset.change(last_workspace_id: invitation.workspace_id)
           |> Repo.update(),
         {:ok, invitation} <-
           invitation
           |> Ecto.Changeset.change(accepted_at: DateTime.utc_now(:second), user_id: user.id)
           |> Repo.update() do
      Audit.log(user, "invitation.accepted", invitation, %{role: invitation.role})
      {:ok, user}
    end
  end

  defp grant_invited_role(user, %Invitation{role: :owner}) do
    user |> User.role_changeset(:owner) |> Repo.update()
  end

  defp grant_invited_role(user, invitation) do
    # A separate invitation must never overwrite an existing member's role.
    case %Membership{workspace_id: invitation.workspace_id, user_id: user.id}
         |> Membership.changeset(invitation.role)
         |> Repo.insert(on_conflict: :nothing, conflict_target: [:user_id, :workspace_id]) do
      {:ok, _} -> {:ok, user}
      error -> error
    end
  end

  defp broadcast_acceptance(user, invitation) do
    broadcast_members(invitation.workspace_id, {:member_updated, user.id})
    broadcast_invitation(invitation)
  end

  ## Profile

  def change_profile(%User{} = user, attrs \\ %{}) do
    User.profile_changeset(user, attrs)
  end

  @doc "Updates the caller's own profile and preferences."
  def update_profile(%Scope{user: user}, attrs) do
    with {:ok, user} <- user |> User.profile_changeset(attrs) |> Repo.update() do
      broadcast_user_memberships(user.id)
      {:ok, user}
    end
  end

  @doc "Updates only the theme preference (from the theme toggle)."
  def update_theme(%Scope{user: user}, theme) when theme in ["system", "light", "dark"] do
    user |> Ecto.Changeset.change(theme: theme) |> Repo.update()
  end

  ## First-time walkthrough

  @doc "Whether the walkthrough should show (never finished or skipped, or restarted)."
  def tour_pending?(%User{tour_completed_at: nil}), do: true
  def tour_pending?(%User{}), do: false

  # The tour writes go straight to the row: the scope's copy of the user is
  # the one loaded when the page mounted, so a changeset against it would
  # skip fields that only look unchanged.

  @doc "Remembers the caller's place in the walkthrough while it moves between pages."
  def update_tour_step(%Scope{user: user}, step) when is_integer(step) and step >= 0 do
    set_tour(user, tour_step: step)
  end

  @doc "Marks the walkthrough as done (finished or skipped): it won't start again by itself."
  def complete_tour(%Scope{user: user}) do
    set_tour(user, tour_completed_at: DateTime.utc_now(:second), tour_step: 0)
  end

  @doc "Starts the walkthrough again from the first step (\"Take the tour again\")."
  def restart_tour(%Scope{user: user}), do: set_tour(user, tour_completed_at: nil, tour_step: 0)

  defp set_tour(%User{id: id}, fields) do
    case from(u in User, where: u.id == ^id, select: u) |> Repo.update_all(set: fields) do
      {1, [user]} -> {:ok, user}
      {0, []} -> {:error, :not_found}
    end
  end

  @last_active_resolution_seconds 300

  @doc """
  Records activity, at most every five minutes per user, so "last active" in
  the members table stays meaningful without a write per request.
  """
  def touch_last_active(%User{} = user) do
    now = DateTime.utc_now(:second)

    if is_nil(user.last_active_at) or
         DateTime.diff(now, user.last_active_at) >= @last_active_resolution_seconds do
      from(u in User, where: u.id == ^user.id)
      |> Repo.update_all(set: [last_active_at: now])

      %{user | last_active_at: now}
    else
      user
    end
  end

  ## Settings (email and password)

  @doc """
  Checks whether the user is in sudo mode.

  The user is in sudo mode when the last authentication was done no further
  than 20 minutes ago. The limit can be given as second argument in minutes.
  """
  def sudo_mode?(user, minutes \\ -20)

  def sudo_mode?(%User{authenticated_at: ts}, minutes) when is_struct(ts, DateTime) do
    DateTime.after?(ts, DateTime.utc_now() |> DateTime.add(minutes, :minute))
  end

  def sudo_mode?(_user, _minutes), do: false

  @doc "Returns a changeset for changing the user email."
  def change_user_email(user, attrs \\ %{}, opts \\ []) do
    User.email_changeset(user, attrs, opts)
  end

  @doc """
  Updates the user email using the given token.

  If the token matches, the user email is updated and the token is deleted.
  """
  def update_user_email(user, token) do
    context = "change:#{user.email}"

    Repo.transact(fn ->
      with {:ok, query} <- UserToken.verify_change_email_token_query(token, context),
           %UserToken{sent_to: email} <- Repo.one(query),
           {:ok, user} <- Repo.update(User.email_changeset(user, %{email: email})),
           {_count, _result} <-
             Repo.delete_all(from(UserToken, where: [user_id: ^user.id, context: ^context])) do
        {:ok, user}
      else
        _ -> {:error, :transaction_aborted}
      end
    end)
  end

  @doc "Returns a changeset for changing the user password."
  def change_user_password(user, attrs \\ %{}, opts \\ []) do
    User.password_changeset(user, attrs, opts)
  end

  @doc """
  Updates the user password.

  Returns a tuple with the updated user, as well as a list of expired tokens.
  """
  def update_user_password(user, attrs) do
    user
    |> User.password_changeset(attrs)
    |> update_user_and_delete_all_tokens()
  end

  ## Session

  @doc "Generates a session token."
  def generate_user_session_token(user, workspace_id \\ nil) do
    {token, user_token} = UserToken.build_session_token(user, workspace_id)
    Repo.insert!(user_token)
    token
  end

  @doc "Updates the sign-in preference for the workspace the caller entered."
  def remember_workspace(%Scope{user: user} = scope) do
    with :ok <- Policy.authorize(scope, :access_workspace, :workspace) do
      workspace_id = Scope.workspace_id(scope)

      from(u in User,
        where:
          u.id == ^user.id and
            fragment("? IS DISTINCT FROM ?", u.last_workspace_id, type(^workspace_id, :binary_id))
      )
      |> Repo.update_all(set: [last_workspace_id: workspace_id])

      :ok
    end
  end

  @doc "Selects an available workspace for this session and remembers it for the next sign-in."
  def switch_workspace(%Scope{user: user} = scope, workspace_id, token) do
    Repo.transact(fn ->
      # Membership removal and account deactivation take the same user lock.
      user = Repo.one(from u in User, where: u.id == ^user.id, lock: "FOR UPDATE")

      with %User{} <- user || {:error, :unauthorized},
           {:ok, selected} <- Workspace.select(%{scope | user: user}, workspace_id),
           :ok <- Policy.authorize(selected, :access_workspace, :workspace),
           {1, _} <- pin_workspace(user, workspace_id, token),
           :ok <- remember_workspace(selected) do
        {:ok, selected}
      else
        {0, _} -> {:error, :unauthorized}
        error -> error
      end
    end)
  end

  defp pin_workspace(user, workspace_id, token) do
    from(t in UserToken,
      where: t.token == ^token and t.user_id == ^user.id and t.context == "session"
    )
    |> Repo.update_all([set: [workspace_id: workspace_id]], log: false)
  end

  @doc """
  Gets the user with the given signed token.

  If the token is valid `{user, token_inserted_at}` is returned, otherwise `nil` is returned.
  Deactivated users never resolve.
  """
  def get_user_by_session_token(token) do
    {:ok, query} = UserToken.verify_session_token_query(token)
    Repo.one(query)
  end

  @doc "Gets the user with the given magic link token."
  def get_user_by_magic_link_token(token) do
    with {:ok, query} <- UserToken.verify_magic_link_token_query(token),
         {user, _token} <- Repo.one(query) do
      user
    else
      _ -> nil
    end
  end

  @doc """
  Logs the user in by magic link.

  Every account is created confirmed (first-run setup or an accepted
  invitation), so a valid link simply signs the user in and is consumed.
  """
  def login_user_by_magic_link(token) do
    with {:ok, query} <- UserToken.verify_magic_link_token_query(token),
         {user, token} <- Repo.one(query) do
      Repo.delete!(token)
      {:ok, {user, []}}
    else
      _ -> {:error, :not_found}
    end
  end

  @doc "Delivers the update email instructions to the given user."
  def deliver_user_update_email_instructions(%User{} = user, current_email, update_email_url_fun)
      when is_function(update_email_url_fun, 1) do
    {encoded_token, user_token} = UserToken.build_email_token(user, "change:#{current_email}")

    Repo.insert!(user_token)
    UserNotifier.deliver_update_email_instructions(user, update_email_url_fun.(encoded_token))
  end

  @doc """
  Delivers the magic link login instructions to the given (active) user.
  At most 5 per address every 15 minutes.
  """
  def deliver_login_instructions(%User{} = user, magic_link_url_fun)
      when is_function(magic_link_url_fun, 1) do
    if User.active?(user) and
         Readout.RateLimit.hit({:login_email, user.id}, 5, :timer.minutes(15)) == :ok do
      {encoded_token, user_token} = UserToken.build_email_token(user, "login")
      Repo.insert!(user_token)
      UserNotifier.deliver_login_instructions(user, magic_link_url_fun.(encoded_token))
    else
      {:error, :deactivated}
    end
  end

  @doc """
  Emails a password reset link (valid for an hour). Silently does nothing for
  deactivated users or when rate-limited (5 per address every 15 minutes).
  """
  def deliver_reset_password_instructions(%User{} = user, url_fun) when is_function(url_fun, 1) do
    if User.active?(user) and
         Readout.RateLimit.hit({:reset_email, user.id}, 5, :timer.minutes(15)) == :ok do
      {encoded_token, user_token} = UserToken.build_email_token(user, "reset_password")
      Repo.insert!(user_token)
      UserNotifier.deliver_reset_password_instructions(user, url_fun.(encoded_token))
    else
      {:error, :not_sent}
    end
  end

  @doc "Gets the user for a valid password reset token, or nil."
  def get_user_by_reset_password_token(token) do
    with {:ok, query} <- UserToken.verify_reset_password_token_query(token),
         {user, _token} <- Repo.one(query) do
      user
    else
      _ -> nil
    end
  end

  @doc """
  Sets a new password from a reset link. Every session and token of the user
  is deleted (so the link can't be reused); the caller disconnects them.
  """
  def reset_user_password(%User{} = user, attrs) do
    user
    |> User.password_changeset(attrs)
    |> update_user_and_delete_all_tokens()
  end

  @doc "Deletes the signed token with the given context."
  def delete_user_session_token(token) do
    Repo.delete_all(from(UserToken, where: [token: ^token, context: "session"]))
    :ok
  end

  ## Token helper

  defp update_user_and_delete_all_tokens(changeset) do
    Repo.transact(fn ->
      with {:ok, user} <- Repo.update(changeset) do
        tokens_to_expire = Repo.all_by(UserToken, user_id: user.id)

        Repo.delete_all(from(t in UserToken, where: t.id in ^Enum.map(tokens_to_expire, & &1.id)))

        {:ok, {user, tokens_to_expire}}
      end
    end)
  end
end
