defmodule ReadoutWeb.InvitationLiveTest do
  use ReadoutWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Readout.AccountsFixtures

  alias Readout.Accounts.Scope

  setup do
    owner = owner_fixture(name: "Alex")
    {invitation, token} = invitation_fixture(Scope.for_user(owner), %{"role" => "admin"})
    %{invitation: invitation, token: token}
  end

  test "accepting creates the account and signs in", %{
    conn: conn,
    invitation: invitation,
    token: token
  } do
    {:ok, lv, html} = live(conn, ~p"/invitations/#{token}")
    assert html =~ "Alex invited you as Admin"
    assert has_element?(lv, "#invitation-email[readonly][value='#{invitation.email}']")

    # The browser posts the read-only email field along with the rest.
    form =
      form(lv, "#invitation-form",
        user: %{"email" => invitation.email, "name" => "Ana", "password" => valid_user_password()}
      )

    render_submit(form)
    conn = follow_trigger_action(form, conn)

    assert redirected_to(conn) == ~p"/documents"
    assert Scope.for_user(Readout.Accounts.get_user_by_email(invitation.email)).role == :admin
  end

  test "shows an explanation for unusable links", %{conn: conn} do
    {:ok, lv, _html} = live(conn, ~p"/invitations/not-a-real-token")
    assert has_element?(lv, "#invitation-invalid")
    refute has_element?(lv, "#invitation-form")
  end

  test "an invitation for an existing account requires that account and adds a workspace role", %{
    conn: conn
  } do
    owner = Scope.for_user(owner_fixture())
    user = user_fixture()

    {:ok, workspace} =
      Readout.Workspace.create_workspace(owner, %{name: "Another workspace", slug: "another"})

    {:ok, selected} = Readout.Workspace.select(owner, workspace.id)

    {invitation, token} =
      invitation_fixture(selected, %{"email" => user.email, "role" => "observer"})

    assert {:ok, view, _} = live(conn, ~p"/invitations/#{token}")
    assert has_element?(view, "#existing-invitation-form input[type='password']")
    refute has_element?(view, "#invitation-form")

    rejected =
      post(conn, ~p"/invitations/#{token}/accept", %{"user" => %{"password" => "incorrect"}})

    assert redirected_to(rejected) == ~p"/invitations/#{token}"
    assert Readout.Accounts.get_invitation_by_token(token)
    assert {:error, :unauthorized} = Readout.Workspace.select(Scope.for_user(user), workspace.id)

    accepted =
      post(conn, ~p"/invitations/#{token}/accept", %{
        "user" => %{"password" => valid_user_password()}
      })

    assert redirected_to(accepted) == ~p"/documents"
    assert get_session(accepted, :workspace_id) == workspace.id
    assert Scope.for_user(user, workspace.id).role == :observer
    assert Scope.for_user(user).role == :member
    assert Readout.Accounts.get_user_by_email(invitation.email).id == user.id
    refute Readout.Accounts.get_invitation_by_token(token)
  end

  test "the signed-in invitee can accept an owner invitation", %{conn: conn} do
    owner = Scope.for_user(owner_fixture())
    user = user_fixture()
    {_invitation, token} = invitation_fixture(owner, %{"email" => user.email, "role" => "owner"})
    conn = log_in_user(conn, user)

    assert {:ok, view, _} = live(conn, ~p"/invitations/#{token}")
    assert has_element?(view, "#existing-invitation-form")
    refute has_element?(view, "#existing-invitation-form input[type='password']")

    assert redirected_to(post(conn, ~p"/invitations/#{token}/accept")) == ~p"/documents"
    assert Readout.Accounts.get_user!(user.id).role == :owner
  end
end
