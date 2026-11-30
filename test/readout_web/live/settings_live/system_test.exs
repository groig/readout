defmodule ReadoutWeb.SettingsLive.SystemTest do
  use ReadoutWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Readout.AccountsFixtures
  import Readout.DocumentsFixtures

  alias Readout.{Accounts, Links, Workspace}
  alias Readout.Accounts.Scope

  test "only system owners can reach the system area", %{conn: conn} do
    for user <- [admin_fixture(), user_fixture(), observer_fixture()] do
      assert {:error, {:redirect, %{to: "/documents"}}} =
               conn |> log_in_user(user) |> live(~p"/settings/workspace/system")
    end
  end

  test "an owner creates, renames, and archives a workspace", %{conn: conn} do
    %{conn: conn, scope: scope} = register_and_log_in_owner(%{conn: conn})
    {:ok, view, _} = live(conn, ~p"/settings/workspace/system")
    view |> element("#new-workspace-button") |> render_click()

    view
    |> form("#system-workspace-form", workspace: %{name: "Example workspace", slug: "example"})
    |> render_submit()

    workspace = Enum.find(Workspace.list_workspaces(scope), &(&1.slug == "example"))
    row = "#workspaces-#{workspace.id}"
    assert has_element?(view, row)
    assert has_element?(view, "#switch-workspace-#{workspace.id}")
    assert has_element?(view, "#{row}-actions-menu[role=menu][popover=auto]")

    view |> element("#{row}-actions-menu button", "Rename") |> render_click()

    view
    |> form("#system-workspace-form", workspace: %{name: "Renamed workspace"})
    |> render_submit()

    assert element(view, row) |> render() =~ "Renamed workspace"

    {:ok, selected} = Workspace.select(scope, workspace.id)
    {_doc, link} = shared_fixture(selected)
    assert {:ok, _} = Links.fetch_public_link(link.slug)

    view |> element("#{row}-actions-menu button", "Archive workspace") |> render_click()
    assert has_element?(view, "#archive-workspace-dialog")
    view |> element("#confirm-archive-workspace") |> render_click()
    assert element(view, row) |> render() =~ "Archived"
    refute has_element?(view, "#switch-workspace-#{workspace.id}")
    assert {:error, :not_found} = Links.fetch_public_link(link.slug)
  end

  test "owners can add, edit, and remove memberships for any user", %{conn: conn} do
    %{conn: conn, scope: scope} = register_and_log_in_owner(%{conn: conn})
    user = user_fixture()

    {:ok, workspace} =
      Workspace.create_workspace(scope, %{name: "Example workspace", slug: "example"})

    {:ok, view, _} = live(conn, ~p"/settings/workspace/system/users")

    view
    |> element("#users-#{user.id}-actions-menu button", "Manage memberships")
    |> render_click()

    assert has_element?(view, "#system-memberships")

    for role <- [:observer, :admin] do
      view
      |> form("#system-membership-form",
        membership: %{workspace_id: workspace.id, role: to_string(role)}
      )
      |> render_submit()

      assert Scope.for_user(user, workspace.id).role == role
    end

    target = Accounts.get_system_user(scope, user.id)
    membership = Enum.find(target.memberships, &(&1.workspace_id == workspace.id))
    view |> element("#memberships-#{membership.id} button") |> render_click()
    refute has_element?(view, "#memberships-#{membership.id}")
    assert {:error, :unauthorized} = Workspace.select(Scope.for_user(user), workspace.id)

    assert {:error, :last_membership} =
             Accounts.remove_membership(scope, scope.workspace.id, user.id)
  end

  test "owners can reach system administration after archiving all workspaces", %{conn: conn} do
    %{conn: conn, scope: scope} = register_and_log_in_owner(%{conn: conn})
    assert {:ok, _} = Workspace.archive_workspace(scope, scope.workspace.id)
    assert redirected_to(get(conn, ~p"/")) == ~p"/settings/workspace/system"
    assert {:ok, view, _} = live(conn, ~p"/settings/workspace/system")
    assert has_element?(view, "#new-workspace-button")
    refute has_element?(view, "#nav-documents")
  end
end
