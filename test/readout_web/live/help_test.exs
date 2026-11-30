defmodule ReadoutWeb.HelpTest do
  @moduledoc "The help panel: opening it, contextual articles, the ? shortcut."
  use ReadoutWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Readout.AccountsFixtures

  alias Readout.Accounts.Scope

  setup :register_and_log_in_user

  test "the ? button opens the panel, with its shortcut", %{conn: conn} do
    {:ok, lv, _html} = live(conn, ~p"/documents")

    assert has_element?(lv, "#help-button[data-shortcut='?']")
    assert lv |> element("#help-button") |> render() =~ "readout:dialog-open"
    assert has_element?(lv, "#help #help-tour")
    assert has_element?(lv, "#help #help-shortcuts")
    # Exactly one element answers to "?": the help button.
    assert lv
           |> render()
           |> LazyHTML.from_document()
           |> LazyHTML.query("[data-shortcut='?']")
           |> Enum.count() == 1
  end

  describe "contextual article" do
    test "the documents list opens on uploading", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/documents")
      assert has_element?(lv, "#help-article-upload[open]")
      refute has_element?(lv, "#help-article-share[open]")
    end

    test "a document opens on sharing", %{conn: conn, scope: scope} do
      doc = Readout.DocumentsFixtures.document_fixture(scope)
      {:ok, lv, _html} = live(conn, ~p"/documents/#{doc.id}")
      assert has_element?(lv, "#help-article-share[open]")
    end

    test "analytics pages open on seeing who read it", %{conn: conn, scope: scope} do
      {:ok, lv, _html} = live(conn, ~p"/analytics")
      assert has_element?(lv, "#help-article-read[open]")

      doc = Readout.DocumentsFixtures.document_fixture(scope)
      {:ok, lv, _html} = live(conn, ~p"/documents/#{doc.id}/analytics")
      assert has_element?(lv, "#help-article-read[open]")
    end

    test "rooms open on managing a room", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/rooms")
      assert has_element?(lv, "#help-article-room[open]")
    end

    test "pages without an article open none", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/settings/profile")
      assert has_element?(lv, "#help-article-upload")
      refute has_element?(lv, "#help-articles details[open]")
    end

    test "members (admins) open on inviting someone" do
      conn = log_in_user(build_conn(), admin_fixture())
      {:ok, lv, _html} = live(conn, ~p"/settings/members")
      assert has_element?(lv, "#help-article-invite[open]")
    end
  end

  test "articles follow the reader's role" do
    ids = fn user ->
      user |> Scope.for_user() |> ReadoutWeb.Help.articles() |> Enum.map(& &1.id)
    end

    assert ids.(admin_fixture()) == [:upload, :share, :read, :room, :workspaces, :invite]
    assert ids.(user_fixture()) == [:upload, :share, :read, :room, :workspaces]
    assert ids.(observer_fixture()) == [:read, :room, :workspaces]
  end

  test "help links to the switcher and lists its keyboard shortcut", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/documents")
    assert has_element?(view, "#help-article-workspaces #help-switch-workspace")
    assert has_element?(view, "#help-shortcuts", "Switch workspace")
    assert has_element?(view, "#workspace-switcher-shortcut[data-shortcut='g w']")
  end

  test "the palette offers help and the tour", %{conn: conn} do
    {:ok, lv, _html} = live(conn, ~p"/documents")
    assert has_element?(lv, "#palette-help")
    assert has_element?(lv, "#palette-tour")
  end
end
