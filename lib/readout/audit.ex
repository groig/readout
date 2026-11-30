defmodule Readout.Audit do
  @moduledoc """
  The audit log: invitations, role changes, deactivations, link changes and
  downloads. Each entry records who, what and when.

  Writing is open to every context (it is a side effect of an authorized
  action); reading is limited to owners and admins.
  """

  import Ecto.Query, warn: false

  alias Readout.Accounts.{Membership, Scope, User}
  alias Readout.Audit.Event
  alias Readout.{Policy, Repo, Workspace}

  @system_topic "system:audit"
  @pending_events {__MODULE__, :pending_events}

  # Known actions. Keep in sync with the labels in ReadoutWeb.AuditLabels.
  @actions ~w(
    workspace.created workspace.updated workspace.archived workspace.ownership_transferred
    membership.created membership.updated membership.removed
    invitation.created invitation.resent invitation.revoked invitation.accepted
    user.role_changed user.deactivated user.reactivated
    document.deleted document.downloaded analytics.exported
    link.created link.updated link.enabled link.disabled
    room.created room.deleted
  )

  def actions, do: @actions

  @doc "Records audit rows in the transaction and publishes their ids after it succeeds."
  def transact(fun) do
    if Process.get(@pending_events) do
      Repo.transact(fun)
    else
      Process.put(@pending_events, [])

      try do
        result = Repo.transact(fun)

        if match?({:ok, _}, result) do
          @pending_events |> Process.get() |> Enum.reverse() |> Enum.each(&publish/1)
        end

        result
      after
        Process.delete(@pending_events)
      end
    end
  end

  @doc """
  Records an event. `actor` is a scope, a user or nil (the system).
  `subject` is any struct with an id, or nil.
  """
  def log(actor, action, subject \\ nil, metadata \\ %{}) when is_binary(action) do
    actor_user = actor_user(actor)

    attrs = %{
      action: action,
      actor_id: actor_user && actor_user.id,
      actor_name: actor_user && User.display_name(actor_user),
      workspace_id: workspace_id(actor, subject),
      subject_type: subject_type(subject),
      subject_id: subject && Map.get(subject, :id),
      subject_label: subject_label(subject),
      metadata: stringify(metadata),
      # Set here, not by the database: now() is fixed for a whole transaction.
      inserted_at: DateTime.utc_now()
    }

    event = Repo.insert!(struct(Event, attrs))

    case Process.get(@pending_events) do
      nil -> publish(event)
      events -> Process.put(@pending_events, [event | events])
    end

    event
  end

  defp publish(event) do
    Phoenix.PubSub.broadcast(Readout.PubSub, @system_topic, {:audit_event, event.id})

    if event.workspace_id do
      Phoenix.PubSub.broadcast(
        Readout.PubSub,
        Workspace.topic(event.workspace_id, "audit"),
        {:audit_event, event.id}
      )
    end
  end

  defp workspace_id(_actor, %Workspace.Settings{id: id}), do: id
  defp workspace_id(_actor, %{workspace_id: id}) when is_binary(id), do: id
  defp workspace_id(actor, _subject), do: Scope.workspace_id(actor)

  defp actor_user(%Scope{user: user}), do: user
  defp actor_user(%User{} = user), do: user
  defp actor_user(nil), do: nil

  defp subject_type(nil), do: nil
  defp subject_type(%Workspace.Settings{}), do: "workspace"

  defp subject_type(%module{}),
    do: module |> Module.split() |> List.last() |> Macro.underscore()

  defp subject_type(_map), do: nil

  defp subject_label(nil), do: nil
  defp subject_label(%User{} = user), do: user.email
  defp subject_label(%Membership{user: %User{email: email}}), do: email
  defp subject_label(%{email: email}) when is_binary(email), do: email
  defp subject_label(%{name: name}) when is_binary(name), do: name
  defp subject_label(%{title: title}) when is_binary(title), do: title
  defp subject_label(_), do: nil

  defp stringify(map) do
    Map.new(map, fn {k, v} -> {to_string(k), stringify_value(v)} end)
  end

  defp stringify_value(v) when is_atom(v) and v not in [nil, true, false], do: to_string(v)
  defp stringify_value(v), do: v

  @doc "Subscribes the caller to new audit events (owners and admins only)."
  def subscribe(%Scope{} = scope) do
    cond do
      Policy.can?(scope, :view_all_audit_log, :system) ->
        Phoenix.PubSub.subscribe(Readout.PubSub, @system_topic)

      Policy.can?(scope, :view_audit_log, :workspace) ->
        Phoenix.PubSub.subscribe(
          Readout.PubSub,
          Workspace.topic(Scope.workspace_id(scope), "audit")
        )

      true ->
        {:error, :unauthorized}
    end
  end

  @doc """
  Lists events, newest first.

  ## Options

    * `:action` - an exact action, or an action prefix ending in `.` (e.g. `"user."`)
    * `:actor_id` - only events by that user
    * `:query` - matches the actor name or the subject label
    * `:before` - an `inserted_at` cursor for pagination
    * `:limit` - defaults to 50
  """
  def list_events(%Scope{} = scope, opts \\ []) do
    with {:ok, query} <- visible_events(scope) do
      limit = Keyword.get(opts, :limit, 50)

      events =
        query
        |> filter(opts)
        |> preload(:workspace)
        |> order_by(desc: :inserted_at, desc: :id)
        |> limit(^limit)
        |> Repo.all()

      {:ok, events}
    end
  end

  def get_event(%Scope{} = scope, id) do
    with {:ok, _} <- Ecto.UUID.cast(id),
         {:ok, query} <- visible_events(scope) do
      Repo.one(from e in query, where: e.id == ^id, preload: :workspace)
    else
      _ -> nil
    end
  end

  defp visible_events(scope) do
    if Policy.can?(scope, :view_all_audit_log, :system) do
      {:ok, Event}
    else
      with :ok <- Policy.authorize(scope, :view_audit_log, :workspace),
           do: {:ok, Workspace.in_scope(Event, scope)}
    end
  end

  defp filter(query, opts) do
    Enum.reduce(opts, query, fn
      {:action, action}, q when action in [nil, ""] ->
        q

      {:action, action}, q ->
        if String.ends_with?(action, "."),
          do: where(q, [e], like(e.action, ^"#{action}%")),
          else: where(q, [e], e.action == ^action)

      {:actor_id, id}, q when id in [nil, ""] ->
        q

      {:actor_id, id}, q ->
        where(q, [e], e.actor_id == ^id)

      {:query, text}, q when text in [nil, ""] ->
        q

      {:query, text}, q ->
        pattern = "%" <> escape_like(text) <> "%"
        where(q, [e], ilike(e.actor_name, ^pattern) or ilike(e.subject_label, ^pattern))

      {:before, nil}, q ->
        q

      {:before, %DateTime{} = ts}, q ->
        where(q, [e], e.inserted_at < ^ts)

      _, q ->
        q
    end)
  end

  @doc false
  def escape_like(text), do: String.replace(text, ["\\", "%", "_"], &("\\" <> &1))
end
