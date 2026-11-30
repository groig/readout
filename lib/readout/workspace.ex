defmodule Readout.Workspace do
  @moduledoc "Workspace selection and settings."

  import Ecto.Query

  alias Readout.Accounts.{Membership, Scope, User}
  alias Readout.{Audit, Policy, Repo}
  alias Readout.Workspace.Settings

  @default_id "00000000-0000-4000-8000-000000000001"

  def default_id, do: @default_id

  def list_available(%Scope{} = scope) do
    for {workspace, _role} <- available(scope), do: workspace
  end

  def resolve(%Scope{user: %User{} = user} = scope, preferred_id) do
    choices = available(scope)

    selection =
      Enum.find(choices, fn {workspace, _} -> workspace.id == preferred_id end) ||
        Enum.find(choices, fn {workspace, _} -> workspace.id == user.last_workspace_id end) ||
        Enum.find(choices, fn {workspace, _} -> workspace.id == @default_id end) ||
        List.first(choices)

    put_workspace(scope, selection)
  end

  def select(%Scope{} = scope, id) do
    case Ecto.UUID.cast(id) do
      {:ok, id} -> select_available(scope, id)
      :error -> {:error, :unauthorized}
    end
  end

  defp select_available(scope, id) do
    case scope |> available_query() |> where([w], w.id == ^id) |> Repo.one() do
      nil -> {:error, :unauthorized}
      choice -> {:ok, put_workspace(scope, choice)}
    end
  end

  defp available(scope), do: scope |> available_query() |> Repo.all()

  defp available_query(%Scope{user: %User{deactivated_at: nil} = user} = scope) do
    query =
      from w in Settings,
        where: is_nil(w.archived_at),
        order_by: [asc: fragment("lower(?)", w.name), asc: w.id]

    if Policy.can?(scope, :manage_workspaces, :system) do
      from w in query, select: {w, :admin}
    else
      from w in query,
        join: m in Membership,
        on: m.workspace_id == w.id and m.user_id == ^user.id,
        select: {w, m.role}
    end
  end

  defp available_query(_scope), do: from(w in Settings, where: false, select: {w, nil})

  defp put_workspace(scope, {workspace, role}), do: %{scope | workspace: workspace, role: role}
  defp put_workspace(scope, nil), do: %{scope | workspace: nil, role: nil}

  def list_workspaces(%Scope{} = scope) do
    with :ok <- Policy.authorize(scope, :manage_workspaces, :system) do
      Repo.all(
        from w in Settings,
          order_by: [asc_nulls_first: w.archived_at, asc: fragment("lower(?)", w.name), asc: w.id]
      )
    else
      _ -> []
    end
  end

  def get_workspace(%Scope{} = scope, id) do
    with :ok <- Policy.authorize(scope, :manage_workspaces, :system),
         {:ok, _} <- Ecto.UUID.cast(id),
         do: Repo.get(Settings, id),
         else: (_ -> nil)
  end

  def change_new(attrs \\ %{}), do: Settings.create_changeset(%Settings{name: nil}, attrs)

  def create_workspace(%Scope{} = scope, attrs) do
    with :ok <- Policy.authorize(scope, :manage_workspaces, :system) do
      Audit.transact(fn ->
        with {:ok, workspace} <- attrs |> change_new() |> Repo.insert() do
          Audit.log(scope, "workspace.created", workspace)
          {:ok, workspace}
        end
      end)
    end
  end

  def rename_workspace(%Scope{} = scope, id, attrs) do
    with :ok <- Policy.authorize(scope, :manage_workspaces, :system),
         %Settings{} = workspace <- get_workspace(scope, id) || {:error, :not_found} do
      write_settings(scope, workspace, attrs)
    end
  end

  def archive_workspace(%Scope{} = scope, id) do
    with :ok <- Policy.authorize(scope, :manage_workspaces, :system),
         {:ok, _} <- Ecto.UUID.cast(id) do
      Audit.transact(fn ->
        case Repo.one(from w in Settings, where: w.id == ^id, lock: "FOR UPDATE") do
          %Settings{archived_at: nil} = workspace ->
            archived_at = DateTime.utc_now(:second)

            with {:ok, workspace} <-
                   workspace |> Ecto.Changeset.change(archived_at: archived_at) |> Repo.update() do
              Audit.log(scope, "workspace.archived", workspace)
              {:ok, workspace}
            end

          %Settings{} = workspace ->
            {:ok, workspace}

          nil ->
            {:error, :not_found}
        end
      end)
      |> notify_updated()
    else
      :error -> {:error, :not_found}
      error -> error
    end
  end

  def change_settings(%Settings{} = settings, attrs \\ %{}) do
    Settings.changeset(settings, attrs)
  end

  def update_settings(%Scope{} = scope, attrs) do
    with :ok <- Policy.authorize(scope, :manage_workspace, :workspace) do
      write_settings(scope, scope.workspace, attrs)
    end
  end

  defp write_settings(scope, workspace, attrs) do
    Audit.transact(fn ->
      with {:ok, settings} <- workspace |> Settings.changeset(attrs) |> Repo.update() do
        Audit.log(scope, "workspace.updated", settings, %{name: settings.name})
        {:ok, settings}
      end
    end)
    |> notify_updated()
  end

  defp notify_updated(result) do
    with {:ok, settings} <- result, do: notify(settings)
    result
  end

  def subscribe(workspace_id),
    do: Phoenix.PubSub.subscribe(Readout.PubSub, topic(workspace_id, "settings"))

  def notify(%Settings{id: id}) do
    Phoenix.PubSub.broadcast(Readout.PubSub, topic(id, "settings"), {:workspace_updated, id})
  end

  def in_scope(query, %Scope{} = scope) do
    if Policy.can?(scope, :access_workspace, :workspace) do
      where(query, [row], row.workspace_id == ^Scope.workspace_id(scope))
    else
      where(query, [row], false)
    end
  end

  def topic(workspace_id, suffix), do: "workspace:#{workspace_id}:#{suffix}"
end
