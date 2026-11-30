defmodule Readout.Workspace.Settings do
  @moduledoc "A workspace and its settings."
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  schema "workspaces" do
    field :name, :string
    field :slug, :string
    field :archived_at, :utc_datetime

    timestamps(type: :utc_datetime)
  end

  def changeset(settings, attrs) do
    settings
    |> cast(attrs, [:name])
    |> update_change(:name, &String.trim/1)
    |> validate_required([:name])
    |> validate_length(:name, max: 60)
  end

  def create_changeset(settings, attrs) do
    settings
    |> changeset(attrs)
    |> cast(attrs, [:slug])
    |> validate_required([:slug])
    |> validate_length(:slug, max: 60)
    |> validate_format(:slug, ~r/\A[a-z0-9]+(?:-[a-z0-9]+)*\z/,
      message: "must use lowercase letters, numbers and single hyphens between words"
    )
    |> unique_constraint(:slug)
  end
end
