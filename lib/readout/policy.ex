defmodule Readout.Policy do
  @moduledoc "Authorization for system, workspace and document operations."

  alias Readout.Accounts.{Invitation, Membership, Scope, User}
  alias Readout.Documents.{Document, Member}
  alias Readout.Rooms.Room
  alias Readout.Workspace.Settings

  @doc "Returns true when the scope may perform the action on the resource."
  def can?(%Scope{user: %User{deactivated_at: nil}} = scope, action, resource) do
    allowed?(scope, action, resource)
  end

  def can?(_scope, _action, _resource), do: false

  @doc "Returns :ok or {:error, :unauthorized} for use in with chains."
  def authorize(scope, action, resource) do
    if can?(scope, action, resource), do: :ok, else: {:error, :unauthorized}
  end

  @doc "Whether an account holds the global owner role."
  def system_owner?(%User{role: :owner}), do: true
  def system_owner?(_user), do: false

  @membership_roles [:admin, :member, :observer]

  defp allowed?(%Scope{user: %User{role: :owner}}, action, :system)
       when action in [
              :manage_workspaces,
              :manage_users,
              :view_all_audit_log,
              :view_system_dashboard
            ],
       do: true

  defp allowed?(%Scope{user: %User{email: email}}, :accept_invitation, %Invitation{email: invited})
       when is_binary(email) and is_binary(invited),
       do: String.downcase(email) == String.downcase(invited)

  defp allowed?(%Scope{user: %User{id: id}}, action, %User{id: id})
       when action in [:change_role, :deactivate, :reactivate],
       do: false

  defp allowed?(%Scope{user: %User{role: :owner}}, action, %User{})
       when action in [:change_role, :deactivate, :reactivate],
       do: true

  defp allowed?(
         %Scope{workspace: %Settings{archived_at: nil}, role: role} = scope,
         action,
         resource
       )
       when role in @membership_roles,
       do: workspace_allowed?(scope, action, resource)

  defp allowed?(_scope, _action, _resource), do: false

  defp workspace_allowed?(_scope, action, :workspace)
       when action in [:view_members, :view_analytics, :access_workspace, :manage_notifications],
       do: true

  defp workspace_allowed?(%Scope{role: :admin}, action, :workspace)
       when action in [:manage_members, :invite, :view_audit_log, :view_restricted],
       do: true

  defp workspace_allowed?(%Scope{user: %User{role: :owner}}, action, :workspace)
       when action in [:manage_workspace, :transfer_ownership],
       do: true

  defp workspace_allowed?(%Scope{role: role}, action, :workspace)
       when action in [:upload_document, :create_room],
       do: role in [:admin, :member]

  defp workspace_allowed?(%Scope{user: %User{role: :owner}}, :assign_role, :owner), do: true

  defp workspace_allowed?(%Scope{role: :admin}, :assign_role, role)
       when role in @membership_roles,
       do: true

  defp workspace_allowed?(
         %Scope{role: :admin, user: %User{id: actor}, workspace: %Settings{id: workspace_id}},
         :manage_membership,
         {%Membership{workspace_id: workspace_id, user_id: target}, %User{id: target, role: role}}
       ),
       do: actor != target and role != :owner

  defp workspace_allowed?(
         %Scope{workspace: %Settings{id: workspace_id}} = scope,
         :manage_invitation,
         %Invitation{workspace_id: workspace_id, role: role}
       ),
       do: workspace_allowed?(scope, :assign_role, role)

  defp workspace_allowed?(
         %Scope{workspace: %Settings{id: workspace_id}} = scope,
         action,
         %Document{workspace_id: workspace_id} = doc
       ),
       do: document_allowed?(scope, action, doc)

  defp workspace_allowed?(
         %Scope{workspace: %Settings{id: workspace_id}} = scope,
         action,
         %Room{workspace_id: workspace_id} = room
       ),
       do: room_allowed?(scope, action, room)

  defp workspace_allowed?(_scope, _action, _resource), do: false

  defp document_allowed?(%Scope{role: :admin}, action, %Document{})
       when action in [:view_document, :edit_document, :manage_document, :export_analytics],
       do: true

  defp document_allowed?(%Scope{user: user}, :view_document, %Document{} = doc),
    do: doc.visibility == :workspace or doc.owner_id == user.id or member_role(doc, user) != nil

  defp document_allowed?(%Scope{role: :observer}, action, %Document{})
       when action in [:edit_document, :manage_document, :export_analytics],
       do: false

  defp document_allowed?(%Scope{user: %User{id: id}}, action, %Document{owner_id: id})
       when action in [:edit_document, :manage_document],
       do: true

  defp document_allowed?(%Scope{user: user}, :edit_document, %Document{} = doc),
    do: member_role(doc, user) == :editor

  defp document_allowed?(scope, :export_analytics, doc),
    do: document_allowed?(scope, :view_document, doc)

  defp document_allowed?(_scope, _action, _doc), do: false

  defp room_allowed?(%Scope{role: :admin}, action, %Room{})
       when action in [:view_room, :edit_room, :manage_room],
       do: true

  defp room_allowed?(%Scope{user: %User{id: id}}, :view_room, %Room{} = room),
    do: room.visibility == :workspace or room.owner_id == id

  defp room_allowed?(%Scope{role: :member, user: %User{id: id}}, action, %Room{owner_id: id})
       when action in [:edit_room, :manage_room],
       do: true

  defp room_allowed?(_scope, _action, _room), do: false

  defp member_role(%Document{members: members}, %User{id: user_id}) when is_list(members) do
    Enum.find_value(members, fn
      %Member{user_id: ^user_id, role: role} -> role
      _ -> nil
    end)
  end

  defp member_role(%Document{members: %Ecto.Association.NotLoaded{}}, _user) do
    raise ArgumentError, "Readout.Policy needs document members preloaded"
  end
end
