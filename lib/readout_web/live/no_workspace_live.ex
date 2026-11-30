defmodule ReadoutWeb.NoWorkspaceLive do
  use ReadoutWeb, :live_view

  @impl true
  def mount(_params, _session, socket) do
    if socket.assigns.current_scope.workspace ||
         Readout.Policy.can?(socket.assigns.current_scope, :manage_workspaces, :system) do
      {:ok, redirect(socket, to: ReadoutWeb.UserAuth.signed_in_path(socket))}
    else
      {:ok, assign(socket, :page_title, gettext("No workspace"))}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.auth flash={@flash}>
      <div id="no-workspace" class="space-y-4">
        <h1 class="text-xl font-semibold text-fg">{gettext("No workspace")}</h1>
        <p class="text-sm text-fg-muted">
          {gettext(
            "You don't belong to any active workspace yet. Ask a workspace admin for an invitation."
          )}
        </p>
        <.button href={~p"/users/log-out"} method="delete">{gettext("Sign out")}</.button>
      </div>
    </Layouts.auth>
    """
  end
end
