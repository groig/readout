defmodule Readout.PolicyTest do
  @moduledoc "The authorization matrix: every role × every action."
  use ExUnit.Case, async: true

  alias Readout.Accounts.{Invitation, Membership, Scope, User}
  alias Readout.Workspace.Settings
  alias Readout.Policy

  @roles [:owner, :admin, :member, :observer]

  @workspace_id "00000000-0000-4000-8000-000000000002"

  defp scope(role, attrs \\ []) do
    %Scope{
      user: struct(%User{id: Ecto.UUID.generate(), role: account_role(role)}, attrs),
      role: if(role == :owner, do: :admin, else: role),
      workspace: %Settings{id: @workspace_id}
    }
  end

  defp account_role(:owner), do: :owner
  defp account_role(_), do: :member

  defp user(role), do: %User{id: Ecto.UUID.generate(), role: role}

  # action => roles allowed
  @workspace_matrix %{
    access_workspace: @roles,
    manage_notifications: @roles,
    view_restricted: [:owner, :admin],
    create_room: [:owner, :admin, :member],
    view_members: [:owner, :admin, :member, :observer],
    manage_members: [:owner, :admin],
    invite: [:owner, :admin],
    view_audit_log: [:owner, :admin],
    manage_workspace: [:owner],
    transfer_ownership: [:owner],
    upload_document: [:owner, :admin, :member],
    view_analytics: [:owner, :admin, :member, :observer]
  }

  describe "workspace actions" do
    for {action, allowed} <- @workspace_matrix, role <- @roles do
      expected = role in allowed

      test "#{role} #{if expected, do: "can", else: "cannot"} #{action}" do
        assert Policy.can?(scope(unquote(role)), unquote(action), :workspace) == unquote(expected)
      end
    end
  end

  # actor role => roles it may grant
  @assign_matrix %{
    owner: [:owner, :admin, :member, :observer],
    admin: [:admin, :member, :observer],
    member: [],
    observer: []
  }

  describe "assigning roles" do
    for {actor, grantable} <- @assign_matrix, role <- @roles do
      expected = role in grantable

      test "#{actor} #{if expected, do: "can", else: "cannot"} grant #{role}" do
        assert Policy.can?(scope(unquote(actor)), :assign_role, unquote(role)) ==
                 unquote(expected)
      end
    end
  end

  # actor role => target roles it may change, deactivate or reactivate
  @manage_matrix %{
    owner: [:owner, :admin, :member, :observer],
    admin: [],
    member: [],
    observer: []
  }

  describe "acting on other people" do
    for action <- [:change_role, :deactivate, :reactivate],
        {actor, targets} <- @manage_matrix,
        target <- @roles do
      expected = target in targets

      test "#{actor} #{if expected, do: "can", else: "cannot"} #{action} a #{target}" do
        assert Policy.can?(scope(unquote(actor)), unquote(action), user(unquote(target))) ==
                 unquote(expected)
      end
    end

    test "nobody acts on themselves" do
      for role <- @roles, action <- [:change_role, :deactivate, :reactivate] do
        %Scope{user: me} = actor = scope(role)
        refute Policy.can?(actor, action, me), "#{role} could #{action} themselves"
      end
    end
  end

  describe "system and membership actions" do
    for role <- @roles,
        action <- [:manage_workspaces, :manage_users, :view_all_audit_log, :view_system_dashboard] do
      test "#{role} system authorization for #{action}" do
        assert Policy.can?(scope(unquote(role)), unquote(action), :system) ==
                 (unquote(role) == :owner)
      end
    end

    for role <- @roles do
      test "#{role} can accept invitations to their account" do
        scope = scope(unquote(role), email: "account@example.com")
        invite = %Invitation{email: "Account@example.com"}
        assert Policy.can?(scope, :accept_invitation, invite)
        assert Policy.can?(%{scope | workspace: nil, role: nil}, :accept_invitation, invite)
        refute Policy.can?(scope, :accept_invitation, %{invite | email: "other@example.com"})
      end
    end

    for actor_role <- @roles, target_role <- @roles do
      test "#{actor_role} membership management for #{target_role}" do
        actor = scope(unquote(actor_role))
        target = user(unquote(target_role))
        membership = %Membership{workspace_id: @workspace_id, user_id: target.id, role: :member}
        allowed = unquote(actor_role) in [:owner, :admin] and unquote(target_role) != :owner

        assert Policy.can?(actor, :manage_membership, {membership, target}) == allowed

        refute Policy.can?(
                 actor,
                 :manage_membership,
                 {%{membership | workspace_id: Ecto.UUID.generate()}, target}
               )
      end

      test "#{actor_role} invitation management for #{target_role}" do
        actor = scope(unquote(actor_role))
        invitation = %Invitation{workspace_id: @workspace_id, role: unquote(target_role)}
        allowed = unquote(target_role) in Map.fetch!(@assign_matrix, unquote(actor_role))

        assert Policy.can?(actor, :manage_invitation, invitation) == allowed

        refute Policy.can?(actor, :manage_invitation, %{
                 invitation
                 | workspace_id: Ecto.UUID.generate()
               })
      end
    end
  end

  describe "documents" do
    alias Readout.Documents.{Document, Member}

    defp doc(owner_id, visibility, members \\ []) do
      %Document{
        id: Ecto.UUID.generate(),
        owner_id: owner_id,
        workspace_id: @workspace_id,
        visibility: visibility,
        members:
          Enum.map(members, fn {user_id, role} -> %Member{user_id: user_id, role: role} end)
      }
    end

    test "workspace documents: everyone views; only owner and admins change them" do
      for role <- @roles do
        actor = scope(role)
        d = doc(Ecto.UUID.generate(), :workspace)
        assert Policy.can?(actor, :view_document, d)
        assert Policy.can?(actor, :edit_document, d) == role in [:owner, :admin]
        assert Policy.can?(actor, :manage_document, d) == role in [:owner, :admin]
      end
    end

    test "analytics exports: whoever views the document, except observers" do
      for role <- @roles do
        actor = scope(role)
        open = doc(Ecto.UUID.generate(), :workspace)
        closed = doc(Ecto.UUID.generate(), :restricted)
        assert Policy.can?(actor, :export_analytics, open) == (role != :observer)
        assert Policy.can?(actor, :export_analytics, closed) == role in [:owner, :admin]
      end
    end

    test "restricted documents: only owner, people added and admins view them" do
      for role <- @roles do
        actor = scope(role)
        d = doc(Ecto.UUID.generate(), :restricted)
        assert Policy.can?(actor, :view_document, d) == role in [:owner, :admin]
      end
    end

    test "document owners manage their documents unless they're observers" do
      for role <- @roles do
        %Scope{user: me} = actor = scope(role)
        d = doc(me.id, :restricted)
        assert Policy.can?(actor, :view_document, d)
        assert Policy.can?(actor, :edit_document, d) == (role != :observer)
        assert Policy.can?(actor, :manage_document, d) == (role != :observer)
      end
    end

    test "editors edit, viewers view, neither manages" do
      %Scope{user: me} = actor = scope(:member)

      editor_doc = doc(Ecto.UUID.generate(), :restricted, [{me.id, :editor}])
      assert Policy.can?(actor, :view_document, editor_doc)
      assert Policy.can?(actor, :edit_document, editor_doc)
      refute Policy.can?(actor, :manage_document, editor_doc)

      viewer_doc = doc(Ecto.UUID.generate(), :restricted, [{me.id, :viewer}])
      assert Policy.can?(actor, :view_document, viewer_doc)
      refute Policy.can?(actor, :edit_document, viewer_doc)

      %Scope{user: obs} = observer = scope(:observer)
      observer_editor = doc(Ecto.UUID.generate(), :restricted, [{obs.id, :editor}])
      assert Policy.can?(observer, :view_document, observer_editor)
      refute Policy.can?(observer, :edit_document, observer_editor)
    end

    test "members must be preloaded" do
      assert_raise ArgumentError, fn ->
        Policy.can?(scope(:member), :view_document, %Document{
          visibility: :restricted,
          workspace_id: @workspace_id,
          owner_id: "x"
        })
      end
    end
  end

  describe "edge cases" do
    test "a deactivated user can do nothing" do
      actor = scope(:owner, deactivated_at: DateTime.utc_now())

      for {action, _} <- @workspace_matrix do
        refute Policy.can?(actor, action, :workspace)
      end

      refute Policy.can?(actor, :change_role, user(:member))
    end

    test "no scope can do nothing" do
      refute Policy.can?(nil, :view_members, :workspace)
      refute Policy.can?(%Scope{}, :view_members, :workspace)
    end

    test "unknown actions are denied" do
      refute Policy.can?(scope(:owner), :launch_rockets, :workspace)
      refute Policy.can?(scope(:owner), :assign_role, :superuser)
    end

    test "authorize/3 returns ok or an error tuple" do
      assert Policy.authorize(scope(:owner), :manage_workspace, :workspace) == :ok

      assert Policy.authorize(scope(:member), :manage_workspace, :workspace) ==
               {:error, :unauthorized}
    end
  end
end
