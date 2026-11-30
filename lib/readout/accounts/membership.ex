defmodule Readout.Accounts.Membership do
  @moduledoc "A person's role in one workspace."
  use Ecto.Schema
  import Ecto.Changeset

  @roles [:admin, :member, :observer]

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "memberships" do
    belongs_to :user, Readout.Accounts.User
    belongs_to :workspace, Readout.Workspace.Settings
    field :role, Ecto.Enum, values: @roles
    timestamps(type: :utc_datetime)
  end

  def roles, do: @roles

  def changeset(membership, role) when role in @roles do
    membership
    |> change(role: role)
    |> unique_constraint([:user_id, :workspace_id])
  end
end
