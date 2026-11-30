defmodule ReadoutWeb.Help do
  @moduledoc """
  The in-app help articles: short, task-oriented how-tos shown in the help
  panel (`?`). They live here as Gettext strings so they ship with the app,
  stay in sync with it and are translated like the rest of the UI.

  Each article has an `:id`, a `:title`, numbered `:steps` and an optional
  `:tip`. Articles about things the reader can't do are left out.

  Pages pick the article the panel opens on with `<Layouts.app help={...}>`;
  otherwise it follows the sidebar section (see `topic/2`).
  """
  use Gettext, backend: ReadoutWeb.Gettext

  alias Readout.Policy

  @doc "The articles this person can use, in reading order."
  def articles(scope) do
    can_upload = Policy.can?(scope, :upload_document, :workspace)

    [
      can_upload &&
        %{
          id: :upload,
          title: gettext("Upload a document"),
          steps: [
            gettext("On Documents, press Upload, or drop files anywhere on the page."),
            gettext(
              "PDF, Word, PowerPoint, Excel, CSV and OpenDocument files work. Readout turns each one into pages that open in any browser."
            ),
            gettext(
              "To update a document, open it and upload a new version: existing links show the new version, and the old ones stay in the history."
            )
          ],
          tip: gettext("Press U anywhere to upload.")
        },
      can_upload &&
        %{
          id: :share,
          title: gettext("Share a document"),
          steps: [
            gettext("Open the document and press Share."),
            gettext(
              "Give the link a name (like the person or company it's for) so you can tell visits apart."
            ),
            gettext(
              "Choose what viewers need: an email, a password, an expiry date, permission to download, or a watermark."
            ),
            gettext(
              "Copy the link and send it. You can change it or turn it off at any time, and it stops working right away."
            )
          ],
          tip:
            gettext(
              "Create one link per recipient: analytics then tell you exactly who read what."
            )
        },
      %{
        id: :read,
        title: gettext("See who read it"),
        steps: [
          gettext(
            "Open Analytics in the sidebar for all your documents, or open a document and choose its Analytics tab."
          ),
          gettext(
            "Each visit shows who it was (when the link asks for an email), when they read, and how long they spent on each page."
          ),
          gettext(
            "The bell in the sidebar tells you when someone opens your link or finishes reading."
          )
        ],
        tip: nil
      },
      %{
        id: :room,
        title: gettext("Manage a room"),
        steps: [
          gettext(
            "Go to Rooms and press New room. Give it a name, like the deal or the meeting."
          ),
          gettext("Add documents and put them in the order you want people to read them."),
          gettext(
            "Share the room with one link, with the same options as a document link. Its Analytics tab shows visits across all its documents."
          )
        ],
        tip:
          gettext(
            "A restricted room is visible only to you and the admins; a workspace room to everyone on the team."
          )
      },
      Policy.can?(scope, :access_workspace, :workspace) &&
        %{
          id: :workspaces,
          title: gettext("Switch workspaces"),
          steps: [
            gettext("Open the workspace menu at the top of the sidebar."),
            gettext("Choose a workspace to see its documents, rooms and analytics."),
            gettext(
              "Your role can differ between workspaces. Readout remembers the last workspace you entered."
            )
          ],
          tip: gettext("Press G then W, or choose Switch workspace… in the command palette.")
        },
      Policy.can?(scope, :invite, :workspace) &&
        %{
          id: :invite,
          title: gettext("Invite someone"),
          steps: [
            gettext("Go to Settings, then Members, and press Invite people."),
            gettext(
              "Enter their email and choose a role: members upload and share, observers only read, admins also manage people."
            ),
            gettext(
              "Send them the invitation link. They can sign in with an existing account or create one to join."
            )
          ],
          tip: gettext("Pending invitations can be renewed or revoked from the same page.")
        }
    ]
    |> Enum.filter(& &1)
  end

  @doc """
  The article to open on: the page's own choice, else one for its sidebar
  section, if there is one.
  """
  def topic(nil, active), do: section_topic(active)
  def topic(help, _active) when is_atom(help), do: help

  defp section_topic(:documents), do: :upload
  defp section_topic(:rooms), do: :room
  defp section_topic(:analytics), do: :read
  defp section_topic(_), do: nil
end
