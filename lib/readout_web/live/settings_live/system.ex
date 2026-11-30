defmodule ReadoutWeb.SettingsLive.System do
  @moduledoc "System-wide workspace and account administration."
  use ReadoutWeb, :live_view

  on_mount ReadoutWeb.AdminNetwork
  on_mount {ReadoutWeb.UserAuth, {:can, :manage_workspaces, :system}}

  alias Readout.{Accounts, Policy, Workspace}
  alias Readout.Accounts.{Membership, Scope, User}
  alias Readout.Workspace.Settings
  alias ReadoutWeb.UserAuth

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} active={:settings}>
      <:crumb navigate={~p"/settings/workspace/system"}>{gettext("System administration")}</:crumb>
      <:crumb>{section_title(@live_action)}</:crumb>

      <Layouts.settings_nav current_scope={@current_scope} active={:system} />

      <div class="mb-5">
        <.tabs id="system-tabs">
          <:tab
            patch={~p"/settings/workspace/system"}
            active={@live_action == :index}
            id="system-tab-workspaces"
          >
            {gettext("Workspaces")}
          </:tab>
          <:tab
            patch={~p"/settings/workspace/system/users"}
            active={@live_action == :users}
            id="system-tab-users"
          >
            {gettext("Users")}
          </:tab>
        </.tabs>
      </div>

      <section
        :if={@live_action == :index}
        id="system-workspaces"
        aria-labelledby="system-workspaces-title"
      >
        <div class="mb-4 flex flex-wrap items-center justify-between gap-3">
          <h2 id="system-workspaces-title" class="text-lg font-semibold text-fg">
            {gettext("Workspaces")}
          </h2>
          <.button
            id="new-workspace-button"
            variant="primary"
            icon="hero-plus-mini"
            phx-click="new_workspace"
          >
            {gettext("New workspace")}
          </.button>
        </div>

        <.table id="system-workspace-list" rows={@streams.workspaces}>
          <:col :let={{_id, workspace}} label={gettext("Name")}>
            <div class="flex min-w-0 items-center gap-3">
              <span class="flex size-9 shrink-0 items-center justify-center rounded-lg border border-border bg-inset text-fg-muted">
                <.icon name="hero-building-office-2" class="size-4.5" />
              </span>
              <div class="min-w-0">
                <p class="truncate font-medium text-fg">{workspace.name}</p>
                <p class="truncate font-mono text-xs text-fg-subtle">{workspace.slug}</p>
              </div>
            </div>
          </:col>
          <:col :let={{_id, workspace}} label={gettext("Status")}>
            <%= cond do %>
              <% workspace.archived_at -> %>
                <.badge>{gettext("Archived")}</.badge>
              <% workspace.id == Scope.workspace_id(@current_scope) -> %>
                <.badge tone="accent" dot>{gettext("Current workspace")}</.badge>
              <% true -> %>
                <.badge tone="success" dot>{gettext("Active")}</.badge>
            <% end %>
          </:col>
          <:action :let={{id, workspace}}>
            <.dropdown id={"#{id}-actions"} keyboard>
              <:trigger>
                <.icon_button
                  icon="hero-ellipsis-horizontal-mini"
                  label={gettext("Actions for %{name}", name: workspace.name)}
                  tooltip={false}
                />
              </:trigger>
              <:item
                :if={!workspace.archived_at}
                icon="hero-arrow-right-mini"
                href={~p"/workspaces/#{workspace.id}/switch?open=documents"}
                method="post"
              >
                {gettext("Open workspace")}
              </:item>
              <:item
                :if={!workspace.archived_at}
                icon="hero-user-plus-mini"
                href={~p"/workspaces/#{workspace.id}/switch?open=invite"}
                method="post"
              >
                {gettext("Invite to workspace")}
              </:item>
              <:item
                icon="hero-pencil-square-mini"
                phx-click="rename_workspace"
                phx-value-id={workspace.id}
              >
                {gettext("Rename")}
              </:item>
              <:item
                :if={!workspace.archived_at}
                icon="hero-archive-box-mini"
                danger
                phx-click="confirm_archive"
                phx-value-id={workspace.id}
              >
                {gettext("Archive workspace")}
              </:item>
            </.dropdown>
          </:action>
        </.table>
      </section>

      <section :if={@live_action == :users} id="system-users" aria-labelledby="system-users-title">
        <h2 id="system-users-title" class="mb-4 text-lg font-semibold text-fg">{gettext("Users")}</h2>

        <.form
          id="system-user-search"
          for={@search_form}
          phx-change="search"
          phx-submit="search"
          class="mb-3"
        >
          <.search_input
            id="system-user-query"
            name="query"
            value={@search_form[:query].value}
            placeholder={gettext("Search by name or email")}
            shortcut
            phx-debounce="150"
            class="w-full sm:w-72"
          />
        </.form>

        <.table id="system-user-list" rows={@streams.users}>
          <:col :let={{_id, user}} label={gettext("Name")}>
            <div class="flex min-w-0 items-center gap-3">
              <.avatar name={User.display_name(user)} color={user.avatar_color} size="md" />
              <div class="min-w-0">
                <p class="flex flex-wrap items-center gap-1.5 font-medium text-fg">
                  {User.display_name(user)}
                  <.badge :if={user.id == @current_scope.user.id} tone="accent">
                    {gettext("You")}
                  </.badge>
                </p>
                <p class="truncate text-xs text-fg-muted">{user.email}</p>
              </div>
            </div>
          </:col>
          <:col :let={{_id, user}} label={gettext("Workspaces")}>
            <div class="flex flex-wrap items-center gap-1">
              <.badge :if={Scope.display_role(%Scope{user: user}) == :owner} tone="accent">
                {gettext("Owner")}
              </.badge>
              <.badge
                :for={membership <- user.memberships}
                title={Layouts.role_label(membership.role)}
              >
                {membership.workspace.name}
              </.badge>
              <span
                :if={user.memberships == [] && Scope.display_role(%Scope{user: user}) != :owner}
                class="text-xs text-fg-subtle"
              >
                {gettext("No workspace")}
              </span>
            </div>
          </:col>
          <:col :let={{_id, user}} label={gettext("Status")}>
            <.badge :if={User.active?(user)} tone="success" dot>{gettext("Active")}</.badge>
            <.badge :if={!User.active?(user)}>{gettext("Deactivated")}</.badge>
          </:col>
          <:action :let={{id, user}}>
            <.dropdown id={"#{id}-actions"} keyboard>
              <:trigger>
                <.icon_button
                  icon="hero-ellipsis-horizontal-mini"
                  label={gettext("Actions for %{name}", name: User.display_name(user))}
                  tooltip={false}
                />
              </:trigger>
              <:item icon="hero-building-office-2-mini" phx-click="memberships" phx-value-id={user.id}>
                {gettext("Manage memberships")}
              </:item>
              <:item
                :if={Policy.can?(@current_scope, :change_role, user) and User.active?(user)}
                icon="hero-key-mini"
                phx-click="confirm_owner"
                phx-value-id={user.id}
              >
                {if(Scope.display_role(%Scope{user: user}) == :owner,
                  do: gettext("Remove owner role"),
                  else: gettext("Make owner")
                )}
              </:item>
              <:item
                :if={Policy.can?(@current_scope, :deactivate, user) and User.active?(user)}
                icon="hero-no-symbol-mini"
                danger
                phx-click="confirm_deactivate"
                phx-value-id={user.id}
              >
                {gettext("Deactivate")}
              </:item>
              <:item
                :if={Policy.can?(@current_scope, :reactivate, user) and !User.active?(user)}
                icon="hero-arrow-uturn-left-mini"
                phx-click="reactivate"
                phx-value-id={user.id}
              >
                {gettext("Reactivate")}
              </:item>
            </.dropdown>
          </:action>
          <:empty>
            <.empty_state icon="hero-users" title={gettext("No one matches")} />
          </:empty>
        </.table>
      </section>

      <.dialog
        :if={@workspace_form}
        id="system-workspace-dialog"
        title={
          if(@editing_workspace, do: gettext("Rename workspace"), else: gettext("New workspace"))
        }
        show
        on_close={JS.push("close_workspace_form")}
      >
        <.form
          for={@workspace_form}
          id="system-workspace-form"
          phx-change="validate_workspace"
          phx-submit="save_workspace"
          class="space-y-4"
        >
          <.input field={@workspace_form[:name]} label={gettext("Workspace name")} required />
          <.input
            :if={!@editing_workspace}
            field={@workspace_form[:slug]}
            label={gettext("Workspace slug")}
            hint={gettext("Use lowercase letters, numbers and hyphens.")}
            required
          />
        </.form>
        <:footer>
          <.button phx-click={close_dialog("system-workspace-dialog")}>{gettext("Cancel")}</.button>
          <.button
            type="submit"
            form="system-workspace-form"
            variant="primary"
            id="save-system-workspace"
          >
            {if(@editing_workspace, do: gettext("Save"), else: gettext("Create workspace"))}
          </.button>
        </:footer>
      </.dialog>

      <.dialog
        :if={@confirm_archive}
        id="archive-workspace-dialog"
        title={gettext("Archive workspace?")}
        show
        on_close={JS.push("cancel_archive")}
      >
        <p class="text-sm text-fg-muted">
          {gettext(
            "Archiving %{name} closes access to its documents, rooms and share links. Its data stays in Readout.",
            name: @confirm_archive.name
          )}
        </p>
        <:footer>
          <.button phx-click={close_dialog("archive-workspace-dialog")}>{gettext("Cancel")}</.button>
          <.button id="confirm-archive-workspace" variant="danger" phx-click="archive_workspace">
            {gettext("Archive workspace")}
          </.button>
        </:footer>
      </.dialog>

      <.sheet
        :if={@membership_user}
        id="system-memberships"
        title={gettext("Manage memberships")}
        description={@membership_user.email}
        show
        on_close={JS.push("close_memberships")}
      >
        <ul id="system-membership-list" phx-update="stream" class="divide-y divide-border">
          <li id="system-membership-empty" class="hidden only:block">
            <.empty_state icon="hero-building-office-2" title={gettext("No memberships")} />
          </li>
          <li
            :for={{id, membership} <- @streams.memberships}
            id={id}
            class="flex items-center gap-3 py-2.5"
          >
            <div class="min-w-0 flex-1">
              <p class="truncate text-sm font-medium text-fg">{membership.workspace.name}</p>
              <p class="text-xs text-fg-muted">{Layouts.role_label(membership.role)}</p>
            </div>
            <.badge :if={membership.workspace.archived_at}>{gettext("Archived")}</.badge>
            <.icon_button
              icon="hero-user-minus-mini"
              label={gettext("Remove from %{workspace}", workspace: membership.workspace.name)}
              phx-click="remove_membership"
              phx-value-workspace={membership.workspace_id}
            />
          </li>
        </ul>
        <.form
          :if={@workspace_options != []}
          for={@membership_form}
          id="system-membership-form"
          phx-submit="save_membership"
          class="mt-6 space-y-4 border-t border-border pt-5"
        >
          <.input
            field={@membership_form[:workspace_id]}
            type="select"
            label={gettext("Workspace")}
            prompt={gettext("Choose a workspace")}
            options={@workspace_options}
            required
          />
          <.input
            field={@membership_form[:role]}
            type="select"
            label={gettext("Role")}
            options={for role <- Membership.roles(), do: {Layouts.role_label(role), role}}
          />
          <div class="flex justify-end">
            <.button id="save-membership" type="submit" variant="primary">{gettext("Save membership")}</.button>
          </div>
        </.form>
      </.sheet>

      <.dialog
        :if={@confirm_user}
        id="system-user-confirmation"
        title={user_action_label(@confirm_user.action)}
        show
        on_close={JS.push("cancel_user")}
      >
        <p class="text-sm text-fg-muted">{user_action_description(@confirm_user)}</p>
        <:footer>
          <.button phx-click={close_dialog("system-user-confirmation")}>{gettext("Cancel")}</.button>
          <.button id="confirm-system-user" variant="danger" phx-click="apply_user_action">
            {user_action_label(@confirm_user.action)}
          </.button>
        </:footer>
      </.dialog>
    </Layouts.app>
    """
  end

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(workspace_form: nil, editing_workspace: nil, confirm_archive: nil)
     |> assign(membership_user: nil, membership_form: nil, confirm_user: nil)
     |> assign(workspace_options: [], search_form: to_form(%{"query" => ""}))
     |> stream(:workspaces, [])
     |> stream(:users, [])
     |> stream(:memberships, [])}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    socket =
      socket
      |> assign(:page_title, section_title(socket.assigns.live_action))
      |> assign(:search_form, to_form(%{"query" => params["query"] || ""}))
      |> load()

    {:noreply, socket}
  end

  @impl true
  def handle_event("search", %{"query" => query}, socket) do
    params = if String.trim(query) == "", do: %{}, else: %{query: String.trim(query)}

    {:noreply,
     push_patch(socket, to: ~p"/settings/workspace/system/users?#{params}", replace: true)}
  end

  def handle_event("new_workspace", _params, socket) do
    {:noreply, assign(socket, editing_workspace: nil, workspace_form: workspace_form(nil))}
  end

  def handle_event("rename_workspace", %{"id" => id}, socket) do
    case Workspace.get_workspace(socket.assigns.current_scope, id) do
      %Settings{} = workspace ->
        {:noreply,
         assign(socket, editing_workspace: workspace, workspace_form: workspace_form(workspace))}

      nil ->
        {:noreply, denied(socket)}
    end
  end

  def handle_event("close_workspace_form", _params, socket) do
    {:noreply, assign(socket, workspace_form: nil, editing_workspace: nil)}
  end

  def handle_event("validate_workspace", %{"workspace" => attrs}, socket) do
    form = workspace_form(socket.assigns.editing_workspace, attrs, :validate)
    {:noreply, assign(socket, :workspace_form, form)}
  end

  def handle_event("save_workspace", %{"workspace" => attrs}, socket) do
    scope = socket.assigns.current_scope

    result =
      case socket.assigns.editing_workspace do
        nil -> Workspace.create_workspace(scope, attrs)
        workspace -> Workspace.rename_workspace(scope, workspace.id, attrs)
      end

    case result do
      {:ok, _} ->
        {:noreply,
         socket
         |> assign(workspace_form: nil, editing_workspace: nil)
         |> put_flash(:info, gettext("Workspace saved."))
         |> load()}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, :workspace_form, to_form(changeset, as: :workspace))}

      _ ->
        {:noreply, denied(socket)}
    end
  end

  def handle_event("confirm_archive", %{"id" => id}, socket) do
    case Workspace.get_workspace(socket.assigns.current_scope, id) do
      %Settings{archived_at: nil} = workspace ->
        {:noreply, assign(socket, :confirm_archive, workspace)}

      _ ->
        {:noreply, denied(socket)}
    end
  end

  def handle_event("cancel_archive", _params, socket),
    do: {:noreply, assign(socket, :confirm_archive, nil)}

  def handle_event("archive_workspace", _params, socket) do
    scope = socket.assigns.current_scope

    with %Settings{id: id} <- socket.assigns.confirm_archive,
         {:ok, _} <- Workspace.archive_workspace(scope, id) do
      socket = put_flash(socket, :info, gettext("Workspace archived."))

      if Scope.workspace_id(scope) == id do
        {:noreply, redirect(socket, to: ~p"/settings/workspace/system")}
      else
        {:noreply, socket |> assign(:confirm_archive, nil) |> load()}
      end
    else
      _ -> {:noreply, denied(socket)}
    end
  end

  def handle_event("memberships", %{"id" => id}, socket) do
    case Accounts.get_system_user(socket.assigns.current_scope, id) do
      %User{} = user ->
        {:noreply, show_memberships(socket, user)}

      nil ->
        {:noreply, denied(socket)}
    end
  end

  def handle_event("close_memberships", _params, socket),
    do: {:noreply, assign(socket, :membership_user, nil)}

  def handle_event(
        "save_membership",
        %{"membership" => %{"workspace_id" => id, "role" => role}},
        socket
      ) do
    change_membership(socket, &Accounts.put_membership(&1, id, &2.id, role))
  end

  def handle_event("remove_membership", %{"workspace" => id}, socket) do
    change_membership(socket, &Accounts.remove_membership(&1, id, &2.id))
  end

  def handle_event("confirm_owner", %{"id" => id}, socket) do
    scope = socket.assigns.current_scope

    with %User{} = user <- Accounts.get_system_user(scope, id),
         true <- Policy.can?(scope, :change_role, user) do
      action =
        if Scope.display_role(%Scope{user: user}) == :owner, do: :remove_owner, else: :make_owner

      {:noreply, assign(socket, :confirm_user, %{user: user, action: action})}
    else
      _ -> {:noreply, denied(socket)}
    end
  end

  def handle_event("confirm_deactivate", %{"id" => id}, socket) do
    scope = socket.assigns.current_scope

    with %User{} = user <- Accounts.get_system_user(scope, id),
         true <- Policy.can?(scope, :deactivate, user) do
      {:noreply, assign(socket, :confirm_user, %{user: user, action: :deactivate})}
    else
      _ -> {:noreply, denied(socket)}
    end
  end

  def handle_event("cancel_user", _params, socket),
    do: {:noreply, assign(socket, :confirm_user, nil)}

  def handle_event("apply_user_action", _params, socket) do
    with %{user: user, action: action} <- socket.assigns.confirm_user,
         {:ok, {_user, tokens}} <- apply_user_action(socket.assigns.current_scope, user, action) do
      UserAuth.disconnect_sessions(tokens)

      {:noreply,
       socket
       |> assign(:confirm_user, nil)
       |> put_flash(:info, gettext("User updated."))
       |> load()}
    else
      {:error, :last_membership} -> {:noreply, membership_needed(socket)}
      _ -> {:noreply, denied(socket)}
    end
  end

  def handle_event("reactivate", %{"id" => id}, socket) do
    scope = socket.assigns.current_scope

    with %User{} = user <- Accounts.get_system_user(scope, id),
         {:ok, _} <- Accounts.reactivate_user(scope, user) do
      {:noreply, socket |> put_flash(:info, gettext("User updated.")) |> load()}
    else
      _ -> {:noreply, denied(socket)}
    end
  end

  defp apply_user_action(scope, user, :deactivate), do: Accounts.deactivate_user(scope, user)
  defp apply_user_action(scope, user, :make_owner), do: Accounts.set_owner(scope, user, true)
  defp apply_user_action(scope, user, :remove_owner), do: Accounts.set_owner(scope, user, false)

  defp change_membership(socket, change) do
    with %User{} = user <- socket.assigns.membership_user,
         {:ok, {user, tokens}} <- change.(socket.assigns.current_scope, user) do
      UserAuth.disconnect_sessions(tokens)

      {:noreply,
       socket
       |> put_flash(:info, gettext("Membership updated."))
       |> show_memberships(user)
       |> load()}
    else
      {:error, :last_membership} -> {:noreply, membership_needed(socket)}
      _ -> {:noreply, denied(socket)}
    end
  end

  defp show_memberships(socket, user) do
    scope = socket.assigns.current_scope
    user = Accounts.get_system_user(scope, user.id)
    options = for workspace <- Workspace.list_available(scope), do: {workspace.name, workspace.id}

    socket
    |> assign(membership_user: user, workspace_options: options)
    |> assign(:membership_form, to_form(%{"role" => "member"}, as: :membership))
    |> stream(:memberships, user.memberships, reset: true)
  end

  defp load(%{assigns: %{live_action: :index, current_scope: scope}} = socket),
    do: stream(socket, :workspaces, Workspace.list_workspaces(scope), reset: true)

  defp load(%{assigns: %{live_action: :users, current_scope: scope, search_form: form}} = socket),
    do: stream(socket, :users, Accounts.list_users(scope, query: form[:query].value), reset: true)

  defp workspace_form(workspace, attrs \\ %{}, action \\ nil) do
    changeset =
      if workspace,
        do: Workspace.change_settings(workspace, attrs),
        else: Workspace.change_new(attrs)

    to_form(changeset, as: :workspace, action: action)
  end

  defp section_title(:index), do: gettext("Workspaces")
  defp section_title(:users), do: gettext("Users")

  defp user_action_label(:make_owner), do: gettext("Make owner")
  defp user_action_label(:remove_owner), do: gettext("Remove owner role")
  defp user_action_label(:deactivate), do: gettext("Deactivate")

  defp user_action_description(%{user: user, action: :make_owner}),
    do:
      gettext("%{name} will be able to manage all workspaces and users.",
        name: User.display_name(user)
      )

  defp user_action_description(%{user: user, action: :remove_owner}),
    do:
      gettext("%{name} will keep access through their workspace memberships.",
        name: User.display_name(user)
      )

  defp user_action_description(%{user: user, action: :deactivate}),
    do:
      gettext("%{name} will be signed out and lose access to all workspaces.",
        name: User.display_name(user)
      )

  defp membership_needed(socket),
    do: put_flash(socket, :error, gettext("This person needs at least one workspace membership."))

  defp denied(socket), do: put_flash(socket, :error, gettext("You can't do that."))
end
