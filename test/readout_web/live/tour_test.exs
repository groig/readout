defmodule ReadoutWeb.TourTest do
  @moduledoc "The first-time walkthrough: when it starts, how it ends, and redoing it."
  use ReadoutWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Readout.AccountsFixtures

  alias Readout.Accounts
  alias Readout.Accounts.Scope
  alias ReadoutWeb.Tour

  defp log_in(conn, user), do: log_in_user(conn, user)
  defp new_user(attrs \\ %{}), do: user_fixture(Map.put(Map.new(attrs), :tour_completed_at, nil))
  defp step_ids(user), do: user |> Scope.for_user() |> Tour.steps() |> Enum.map(& &1.id)

  describe "first sign-in" do
    test "people who join start with the tour pending" do
      owner = owner_fixture()
      {_invitation, token} = invitation_fixture(Scope.for_user(owner))

      {:ok, user} =
        Accounts.accept_invitation(token, %{
          "name" => "New Person",
          "password" => valid_user_password()
        })

      assert Accounts.tour_pending?(user)
    end

    test "starts on the first app page", %{conn: conn} do
      user = new_user()
      {:ok, lv, _html} = live(log_in(conn, user), ~p"/documents")

      assert has_element?(lv, "#tour-dialog[data-step=documents]")
      assert has_element?(lv, "#tour-counter", "1 of #{length(step_ids(user))}")
      refute has_element?(lv, "#tour-back")
    end

    test "doesn't start for people who already finished it", %{conn: conn} do
      {:ok, lv, _html} = live(log_in(conn, user_fixture()), ~p"/documents")
      assert has_element?(lv, "#tour")
      refute has_element?(lv, "#tour-dialog")
    end
  end

  describe "moving through it" do
    test "Next and Back move between steps, and the place is kept across pages", %{conn: conn} do
      user = new_user()
      conn = log_in(conn, user)
      {:ok, lv, _html} = live(conn, ~p"/documents")

      lv |> element("#tour-next") |> render_click()
      assert has_element?(lv, "#tour-dialog[data-step=upload][data-path='/documents']")
      lv |> element("#tour-next") |> render_click()
      lv |> element("#tour-back") |> render_click()
      assert has_element?(lv, "#tour-dialog[data-step=upload]")

      # Another page picks up where they were.
      {:ok, lv, _html} = live(conn, ~p"/rooms")
      assert has_element?(lv, "#tour-dialog[data-step=upload]")
      assert has_element?(lv, "#tour-counter", "2 of")
    end

    test "skipping ends it for good", %{conn: conn} do
      user = new_user()
      conn = log_in(conn, user)
      {:ok, lv, _html} = live(conn, ~p"/documents")

      lv |> element("#tour-skip") |> render_click()
      refute has_element?(lv, "#tour-dialog")
      refute Accounts.tour_pending?(Accounts.get_user!(user.id))

      {:ok, lv, _html} = live(conn, ~p"/documents")
      refute has_element?(lv, "#tour-dialog")
    end

    test "Esc (the hook's skip) ends it too", %{conn: conn} do
      user = new_user()
      {:ok, lv, _html} = live(log_in(conn, user), ~p"/documents")

      lv |> element("#tour-dialog") |> render_hook("skip", %{})
      refute has_element?(lv, "#tour-dialog")
      refute Accounts.tour_pending?(Accounts.get_user!(user.id))
    end

    test "finishing on the last step ends it for good", %{conn: conn} do
      user = new_user()
      conn = log_in(conn, user)
      {:ok, lv, _html} = live(conn, ~p"/documents")
      total = length(step_ids(user))

      for _ <- 1..(total - 1), do: lv |> element("#tour-next") |> render_click()
      assert has_element?(lv, "#tour-dialog[data-step=help]")
      assert has_element?(lv, "#tour-next", "Done")

      lv |> element("#tour-next") |> render_click()
      refute has_element?(lv, "#tour-dialog")

      user = Accounts.get_user!(user.id)
      refute Accounts.tour_pending?(user)
      assert user.tour_step == 0

      {:ok, lv, _html} = live(conn, ~p"/analytics")
      refute has_element?(lv, "#tour-dialog")
    end
  end

  describe "taking it again" do
    setup %{conn: conn} do
      user = user_fixture()
      %{conn: log_in(conn, user), user: user}
    end

    test "from the help panel", %{conn: conn, user: user} do
      {:ok, lv, _html} = live(conn, ~p"/documents")
      lv |> element("#help-tour") |> render_click()

      assert has_element?(lv, "#tour-dialog[data-step=documents]")
      assert Accounts.tour_pending?(Accounts.get_user!(user.id))
    end

    test "from the command palette", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/analytics")
      lv |> element("#palette-tour") |> render_click()
      assert has_element?(lv, "#tour-dialog[data-step=documents]")
    end

    test "from the user menu", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/settings/profile")
      lv |> element("#workspace-menu [role=menuitem]", "Take the tour again") |> render_click()
      assert has_element?(lv, "#tour-dialog[data-step=documents]")
    end

    test "it starts from the beginning and survives navigation", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/documents")
      lv |> element("#help-tour") |> render_click()
      lv |> element("#tour-next") |> render_click()

      {:ok, lv, _html} = live(conn, ~p"/documents")
      assert has_element?(lv, "#tour-dialog[data-step=upload]")
    end
  end

  describe "role-aware steps" do
    test "admin-only steps are shown only to people who can invite" do
      assert "invite" in step_ids(admin_fixture())
      assert "invite" in step_ids(owner_fixture())
      refute "invite" in step_ids(user_fixture())
      refute "invite" in step_ids(observer_fixture())
    end

    test "observers don't get the upload and share steps" do
      ids = step_ids(observer_fixture())
      refute "upload" in ids
      refute "share" in ids
      assert ids == ~w(documents analytics notifications palette help)
    end

    test "members get the core flow" do
      assert step_ids(user_fixture()) ==
               ~w(documents upload share analytics notifications palette help)
    end

    test "the counter reflects the person's own steps", %{conn: conn} do
      {:ok, lv, _html} = live(log_in(conn, new_user(role: :admin)), ~p"/documents")
      assert has_element?(lv, "#tour-counter", "1 of 8")

      {:ok, lv, _html} = live(log_in(build_conn(), new_user(role: :observer)), ~p"/documents")
      assert has_element?(lv, "#tour-counter", "1 of 5")
    end

    test "the workspace step is available only with more than one workspace", %{conn: conn} do
      owner = owner_fixture()
      user = new_user()
      scope = Scope.for_user(owner)

      {:ok, workspace} =
        Readout.Workspace.create_workspace(scope, %{name: "Another workspace", slug: "another"})

      refute "workspaces" in step_ids(user)
      assert "workspaces" in step_ids(owner)
      {:ok, _} = Accounts.put_membership(scope, workspace.id, user.id, :observer)
      assert "workspaces" in step_ids(user)

      {:ok, view, _} = live(log_in(conn, user), ~p"/documents")
      step = Enum.find_index(step_ids(user), &(&1 == "workspaces"))

      for _ <- 1..step, do: view |> element("#tour-next") |> render_click()

      assert has_element?(
               view,
               "#tour-dialog[data-step=workspaces][data-target='#workspace-switcher-trigger']"
             )
    end

    test "every step's target exists in the app", %{conn: conn} do
      admin = admin_fixture()
      doc = Readout.DocumentsFixtures.document_fixture(Scope.for_user(admin))
      conn = log_in(conn, admin)

      pages =
        for path <- [~p"/documents", ~p"/documents/#{doc.id}", ~p"/settings/members"] do
          {:ok, lv, _html} = live(conn, path)
          lv
        end

      for step <- Tour.steps(Scope.for_user(admin)) do
        assert Enum.any?(pages, &has_element?(&1, step.target)),
               "no element matches #{step.target} (step #{step.id})"
      end
    end
  end
end
