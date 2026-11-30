defmodule ReadoutWeb.Presence do
  @moduledoc """
  Tracks visit ids and page numbers for active viewers. The dashboards read
  visit details through their current scope.
  """
  use Phoenix.Presence, otp_app: :readout, pubsub_server: Readout.PubSub

  alias Readout.Accounts.Scope
  alias Readout.{Analytics, Workspace}

  def workspace_topic(workspace_id), do: Workspace.topic(workspace_id, "reading")

  def document_topic(workspace_id, document_id),
    do: workspace_topic(workspace_id) <> ":" <> document_id

  def readers(%Scope{} = scope, document_id) do
    scope
    |> Scope.workspace_id()
    |> document_topic(document_id)
    |> visible_readers(scope)
  end

  def all_readers(%Scope{} = scope) do
    scope
    |> Scope.workspace_id()
    |> workspace_topic()
    |> visible_readers(scope)
  end

  defp visible_readers(topic, scope) do
    pages = Map.new(list(topic), fn {visit_id, %{metas: [meta | _]}} -> {visit_id, meta.page} end)

    for visit <- Analytics.live_visits(scope, Map.keys(pages)) do
      %{
        visit_id: visit.id,
        document_id: visit.document_id,
        link_name: visit.link.name,
        email: visit.email,
        verified: visit.email_verified,
        country: visit.country,
        city: visit.city,
        page: pages[visit.id],
        page_count: visit.page_count,
        started_at: visit.started_at
      }
    end
  end
end
