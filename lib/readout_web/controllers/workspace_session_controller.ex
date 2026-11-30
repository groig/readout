defmodule ReadoutWeb.WorkspaceSessionController do
  use ReadoutWeb, :controller

  alias Readout.Accounts
  alias Readout.Accounts.Scope
  alias Readout.Policy
  alias ReadoutWeb.UserAuth

  def update(conn, %{"id" => id} = params) do
    scope = conn.assigns.current_scope

    with token when is_binary(token) <- get_session(conn, :user_token),
         {:ok, selected} <- Accounts.switch_workspace(scope, id, token) do
      if Scope.workspace_id(scope) != id, do: UserAuth.notify_workspace_switch(token, id)

      conn
      |> put_session(:workspace_id, id)
      |> put_status(:see_other)
      |> redirect(to: destination(conn, selected, params))
    else
      _ -> send_resp(conn, :not_found, gettext("Not found"))
    end
  end

  defp destination(_conn, _scope, %{"open" => "documents"}), do: ~p"/documents"

  defp destination(_conn, scope, %{"open" => "invite"}) do
    if Policy.can?(scope, :invite, :workspace),
      do: ~p"/settings/members?invite=1",
      else: ~p"/documents"
  end

  defp destination(conn, scope, _params) do
    path =
      case get_req_header(conn, "referer") do
        [referer | _] -> URI.parse(referer).path
        _ -> nil
      end

    case path do
      path
      when path in [
             "/documents",
             "/rooms",
             "/analytics",
             "/settings/profile",
             "/settings/account",
             "/settings/members"
           ] ->
        path

      "/settings/audit" ->
        if Policy.can?(scope, :view_all_audit_log, :system) or
             Policy.can?(scope, :view_audit_log, :workspace), do: path, else: ~p"/documents"

      path when path in ["/settings/workspace/system", "/settings/workspace/system/users"] ->
        if Policy.can?(scope, :manage_workspaces, :system), do: path, else: ~p"/documents"

      "/settings/workspace" ->
        if Policy.can?(scope, :manage_workspace, :workspace), do: path, else: ~p"/documents"

      _ ->
        ~p"/documents"
    end
  end
end
