defmodule ReadoutWeb.WorkspaceSessionControllerTest do
  use ReadoutWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Readout.AccountsFixtures

  alias Readout.{Accounts, Workspace}
  alias Readout.Accounts.Scope

  setup do
    owner = Scope.for_user(owner_fixture())

    {:ok, workspace} =
      Workspace.create_workspace(owner, %{name: "Other workspace", slug: "other"})

    %{owner: owner, workspace: workspace}
  end

  test "switches the session and keeps an equivalent page", %{
    conn: conn,
    owner: owner,
    workspace: workspace
  } do
    user = user_fixture(role: :admin)
    {:ok, _} = Accounts.put_membership(owner, workspace.id, user.id, :observer)
    conn = log_in_user(conn, user)
    assert {:ok, view, _} = live(conn, ~p"/rooms")
    assert has_element?(view, "#switch-workspace-#{workspace.id}[data-method='post']")
    assert has_element?(view, "#palette-switch-workspace")

    switched =
      conn
      |> put_req_header("referer", "http://www.example.com/rooms?query=first")
      |> post(~p"/workspaces/#{workspace.id}/switch")

    assert redirected_to(switched, 303) == ~p"/rooms"
    assert get_session(switched, :workspace_id) == workspace.id
    assert Accounts.get_user!(user.id).last_workspace_id == workspace.id

    # The old cookie and any connected tab using this session resolve the pinned workspace.
    assert_redirect(view, ~p"/documents")
    response = get(conn, ~p"/documents")
    assert response.assigns.current_scope.workspace.id == workspace.id
    assert response.assigns.current_scope.role == :observer

    signed_in =
      post(build_conn(), ~p"/users/log-in", %{
        user: %{email: user.email, password: valid_user_password()}
      })

    assert get_session(signed_in, :workspace_id) == workspace.id
  end

  test "falls back to Documents for scoped details and unavailable settings", %{
    conn: conn,
    owner: owner,
    workspace: workspace
  } do
    user = admin_fixture()
    {:ok, _} = Accounts.put_membership(owner, workspace.id, user.id, :observer)

    for path <- ["/rooms/#{Ecto.UUID.generate()}", "/settings/audit", "//other.example"] do
      response =
        conn
        |> log_in_user(user)
        |> put_req_header("referer", "http://www.example.com#{path}")
        |> post(~p"/workspaces/#{workspace.id}/switch")

      assert redirected_to(response, 303) == ~p"/documents"
    end
  end

  test "cannot switch to a workspace outside the user's memberships", %{
    conn: conn,
    workspace: workspace
  } do
    user = user_fixture()
    conn = log_in_user(conn, user)
    assert {:ok, view, _} = live(conn, ~p"/documents")
    refute has_element?(view, "#switch-workspace-#{workspace.id}")
    assert response(post(conn, ~p"/workspaces/#{workspace.id}/switch"), 404)
    assert Accounts.get_user!(user.id).last_workspace_id == nil
  end
end
