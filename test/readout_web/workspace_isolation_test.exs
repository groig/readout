defmodule ReadoutWeb.WorkspaceIsolationTest do
  use ReadoutWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Readout.AccountsFixtures
  import Readout.DocumentsFixtures

  alias Readout.Accounts.{Membership, Scope}

  alias Readout.{
    Accounts,
    Analytics,
    Audit,
    Documents,
    Links,
    Notifications,
    Policy,
    Repo,
    Rooms,
    Workspace
  }

  alias Readout.Documents.Version
  alias Readout.Storage
  alias ReadoutWeb.{CommandPalette, Presence}

  setup do
    owner = Scope.for_user(owner_fixture())
    admin_a = Scope.for_user(admin_fixture())

    {:ok, workspace_b} =
      Workspace.create_workspace(owner, %{name: "Second workspace", slug: "second"})

    user_b = user_fixture()
    {:ok, _} = Accounts.put_membership(owner, workspace_b.id, user_b.id, :admin)
    {:ok, _} = Accounts.remove_membership(owner, admin_a.workspace.id, user_b.id)
    admin_b = Scope.for_user(user_b, workspace_b.id)
    %{owner: owner, admin_a: admin_a, admin_b: admin_b}
  end

  test "lists, full-text search, command palette and direct records stay in the current workspace",
       %{
         owner: owner,
         admin_a: admin_a,
         admin_b: admin_b
       } do
    doc_a = document_fixture(admin_a, "sample.csv")
    doc_b = document_fixture(admin_b)
    {:ok, _} = Documents.rename_document(admin_b, doc_b, %{title: "Private planning"})

    {:ok, _} =
      Documents.complete_version(
        doc_b.latest_version,
        %{pdf_key: doc_b.latest_version.original_key, page_count: 1},
        [%{width: 595.0, height: 842.0, text: "unique quarterly forecast"}]
      )

    assert Enum.map(Documents.list_documents(admin_a), & &1.id) == [doc_a.id]
    assert Documents.list_documents(admin_a, query: "planning") == []
    assert Documents.list_documents(admin_a, query: "forecast") == []
    assert [%{id: id}] = Documents.list_documents(admin_b, query: "forecast")
    assert id == doc_b.id

    refute Enum.any?(CommandPalette.results(admin_a, "forecast"), fn {_, commands} ->
             Enum.any?(commands, &(&1.id == "doc-#{doc_b.id}"))
           end)

    refute Documents.get_document(admin_a, doc_b.id)
    refute Documents.get_document(owner, doc_b.id)
    assert Scope.for_user(admin_a.user, admin_b.workspace.id).workspace.id == admin_a.workspace.id
    assert {:error, :unauthorized} = Workspace.select(admin_a, admin_b.workspace.id)
    assert {:ok, owner_b} = Workspace.select(owner, admin_b.workspace.id)
    assert Documents.get_document(owner_b, doc_b.id)
    refute Policy.can?(admin_a, :view_document, doc_b)

    assert {:error, :unauthorized} =
             Documents.rename_document(admin_a, doc_b, %{title: "Changed"})
  end

  test "rooms, links, visits, and exports require the same workspace", %{
    admin_a: admin_a,
    admin_b: admin_b,
    conn: conn
  } do
    doc_a = document_fixture(admin_a, "sample.csv")
    {doc_b, link} = shared_fixture(admin_b)
    {:ok, public_link} = Links.fetch_public_link(link.slug)
    visit = Links.start_visit!(public_link, %{email: "reader@example.com"})
    {:ok, room_a} = Rooms.create_room(admin_a, %{name: "First room"})
    {:ok, room_b} = Rooms.create_room(admin_b, %{name: "Second room"})
    {:ok, _} = Rooms.add_document(admin_b, room_b, doc_b)

    assert Enum.map(Rooms.list_rooms(admin_a), & &1.id) == [room_a.id]
    refute Rooms.get_room(admin_a, room_b.id)
    assert {:error, :unauthorized} = Rooms.add_document(admin_a, room_a, doc_b)
    assert {:error, :unauthorized} = Rooms.add_document(admin_a, room_b, doc_a)
    assert Links.list_links(admin_a, doc_b) == []
    refute Links.get_link(admin_a, doc_b, link.id)
    assert {:error, :unauthorized} = Links.create_link(admin_a, doc_b, %{name: "Forged"})
    assert {:error, :unauthorized} = Links.set_enabled(admin_a, doc_b, link, false)
    refute Analytics.get_visit(admin_a, visit.id)
    refute Analytics.feed_visit(admin_a, MapSet.new([doc_b.id]), visit.id)
    assert Analytics.recent_activity(admin_a, MapSet.new([doc_b.id])) == []
    assert Analytics.workspace_overview(admin_a).totals.visits == 0
    assert Analytics.workspace_overview(admin_b).totals.visits == 1
    assert_raise ArgumentError, "unauthorized", fn -> Analytics.export_visits(admin_a, doc_b) end

    version = doc_b.current_version
    :ok = Storage.put_file(Version.page_key(version, 1, 480), file_path("sample.pdf"))
    page = ~p"/documents/#{doc_b.id}/v/#{version.id}/pages/1/480"

    assert response(get(log_in_user(build_conn(), admin_b.user), page), 200)
    conn = log_in_user(conn, admin_a.user)
    assert response(get(conn, page), 404)
    assert response(get(conn, ~p"/documents/#{doc_b.id}/v/#{version.id}/download/original"), 404)
    assert response(get(conn, ~p"/documents/#{doc_b.id}/analytics/export/visits"), 404)

    assert {:error, {:live_redirect, %{to: "/documents"}}} =
             live(conn, ~p"/documents/#{doc_b.id}")

    # Public share access still follows the link, independently of the app session.
    assert {:ok, _viewer, _} = live(build_conn(), ~p"/v/#{link.slug}")
    assert [%{document_id: id}] = Presence.all_readers(admin_b)
    assert id == doc_b.id
    assert Presence.all_readers(admin_a) == []
  end

  test "subscriptions, notifications and live events are isolated even for the same account", %{
    owner: owner,
    admin_a: admin_a,
    admin_b: admin_b
  } do
    {:ok, _} = Accounts.put_membership(owner, admin_b.workspace.id, admin_a.user.id, :observer)
    same_user_b = Scope.for_user(admin_a.user, admin_b.workspace.id)
    assert same_user_b.role == :observer
    assert admin_a.role == :admin
    assert {:error, :unauthorized} = Documents.create_document(same_user_b, upload("sample.pdf"))

    :ok = Documents.subscribe(admin_a)
    :ok = Rooms.subscribe(admin_a)
    :ok = Analytics.subscribe(admin_a)
    :ok = Notifications.subscribe(admin_a)
    {doc_b, link} = shared_fixture(admin_b)
    {:ok, room} = Rooms.create_room(admin_b, %{name: "Another room"})
    {:ok, public_link} = Links.fetch_public_link(link.slug)
    visit = Links.start_visit!(public_link, %{})

    assert {:error, :unauthorized} = Notifications.set_subscription(admin_a, doc_b, true)
    {:ok, _} = Notifications.set_subscription(same_user_b, doc_b, true)
    assert admin_a.user.id in Enum.map(Notifications.followers(doc_b), & &1.id)
    notification = Notifications.create(admin_a.user, doc_b, visit.id, "visit_opened", %{})
    assert Notifications.get(same_user_b, notification.id)
    refute Notifications.get(admin_a, notification.id)
    assert Notifications.list(admin_a) == []
    assert Notifications.unread_count(admin_a) == 0
    assert :ok = Notifications.mark_read(admin_a, notification.id)
    assert :ok = Notifications.mark_all_read(admin_a)
    refute Notifications.get(same_user_b, notification.id).read_at

    doc_id = doc_b.id
    visit_id = visit.id
    room_id = room.id
    notification_id = notification.id
    refute_received {:document_created, ^doc_id}
    refute_received {:document_updated, ^doc_id}
    refute_received {:room_updated, ^room_id}
    refute_received {:analytics, _, %{visit_id: ^visit_id}}
    refute_received {:notification, ^notification_id}
  end

  test "members, invitations, audit queries and audit broadcasts follow workspace scope", %{
    owner: owner,
    admin_a: admin_a,
    admin_b: admin_b
  } do
    :ok = Audit.subscribe(admin_a)
    :ok = Accounts.subscribe_members(admin_a)
    {invitation, _token} = invitation_fixture(admin_b)
    event_b = Audit.log(admin_b, "workspace.updated")
    event_a = Audit.log(admin_a, "workspace.updated")

    assert Enum.map(Accounts.list_members(admin_a), & &1.id) == [admin_a.user.id]
    refute Accounts.get_member(admin_a, admin_b.user.id)
    assert {:error, :unauthorized} = Accounts.change_role(admin_a, admin_b.user, :observer)
    assert {:error, :unauthorized} = Accounts.deactivate_user(admin_a, admin_b.user)
    assert Accounts.list_pending_invitations(admin_a) == []
    refute Accounts.get_pending_invitation(admin_a, invitation.id)
    assert {:error, :not_pending} = Accounts.revoke_invitation(admin_a, invitation)
    assert {:ok, events} = Audit.list_events(admin_a)
    assert Enum.all?(events, &(&1.workspace_id == admin_a.workspace.id))
    id = event_a.id
    assert Enum.any?(events, &(&1.id == id))
    refute Audit.get_event(admin_a, event_b.id)
    assert Audit.get_event(owner, event_b.id)
    assert_receive {:audit_event, ^id}
    other_id = event_b.id
    invitation_id = invitation.id
    refute_received {:audit_event, ^other_id}
    refute_received {:invitation_updated, ^invitation_id}
  end

  test "a legacy account with no membership sees only the recovery page", %{conn: conn} do
    user = user_fixture()
    Repo.delete!(Repo.get_by!(Membership, user_id: user.id))
    conn = log_in_user(conn, user)

    assert redirected_to(get(conn, ~p"/")) == ~p"/workspaces/unassigned"
    assert {:error, {:redirect, %{to: "/workspaces/unassigned"}}} = live(conn, ~p"/documents")
    assert {:ok, view, _} = live(conn, ~p"/workspaces/unassigned")
    assert has_element?(view, "#no-workspace")
    refute has_element?(view, "#app-shell")
  end
end
