defmodule ReadoutWeb.ViewerLive do
  @moduledoc """
  The public viewer at `/v/:slug`: the gate (password, email, verification
  code), then the document, or for a data room, the room's index and each
  document at `/v/:slug/d/:document_id`.

  States: `:unavailable` (missing, disabled, expired or not ready), `:gate`,
  `:code` (waiting for the emailed code), `:room` (a room's index) and
  `:reading`. A visit starts when the reader is connected, through the gate
  and reading a document; in a room, each document read is its own visit.

  Access is re-checked against the current state (`Links.check_access/4`)
  on every navigation and sheet event, every tick while reading, and when
  the link, its document or its room changes (PubSub). When it's gone, or
  the link's rules changed, the page reloads and mount decides again.
  """
  use ReadoutWeb, :live_view

  import ReadoutWeb.ViewerComponents
  import ReadoutWeb.SheetComponents

  alias Readout.Documents
  alias Readout.Documents.{Pdf, Version}
  alias Readout.Links
  alias Readout.Links.Link
  alias Readout.Analytics
  alias Readout.Analytics.Tracker
  alias ReadoutWeb.{ClientIP, Presence, ViewerAccess}

  @tick_ms 10_000

  @impl true
  def render(assigns) do
    ~H"""
    <div class="min-h-dvh bg-canvas" data-viewer-standalone>
      <%= case @state do %>
        <% :unavailable -> %>
          <.public_card workspace={@workspace}>
            <div id="link-unavailable" class="text-center">
              <div class="mx-auto mb-4 flex size-11 items-center justify-center rounded-xl border border-border bg-inset text-fg-subtle">
                <.icon name={unavailable_icon(@reason)} class="size-5" />
              </div>
              <h1 class="text-lg font-semibold text-fg">{unavailable_title(@reason)}</h1>
              <p class="mt-1 text-sm text-fg-muted">{unavailable_text(@reason)}</p>
            </div>
          </.public_card>
        <% :gate -> %>
          <.public_card workspace={@workspace}>
            <.doc_heading link={@link} workspace={@workspace} />
            <.form
              for={@gate_form}
              id="gate-form"
              phx-submit="gate"
              class="space-y-4"
            >
              <.input
                :if={@link.require_email}
                field={@gate_form[:email]}
                type="email"
                label={gettext("Your email")}
                autocomplete="email"
                required
                readonly={!!@known_email}
                phx-mounted={!@known_email && JS.focus()}
              />
              <.input
                :if={Link.password?(@link)}
                field={@gate_form[:password]}
                type="password"
                label={gettext("Password")}
                autocomplete="off"
                required
                phx-mounted={(@known_email || !@link.require_email) && JS.focus()}
              />
              <p :if={@gate_error} id="gate-error" class="text-sm text-danger-fg">{@gate_error}</p>
              <.button type="submit" variant="primary" size="lg" class="w-full" id="gate-submit">
                {if @link.require_verification and !@known_email,
                  do: gettext("Continue"),
                  else: gettext("View document")}
              </.button>
              <p :if={@link.require_email} class="text-center text-xs text-fg-subtle">
                {gettext("%{workspace} will see your email and how you read this document.",
                  workspace: @workspace.name
                )}
              </p>
            </.form>
            <.access_form :if={@grant_token} slug={@link.slug} token={@grant_token} />
          </.public_card>
        <% :code -> %>
          <.public_card workspace={@workspace}>
            <.doc_heading link={@link} workspace={@workspace} />
            <.form for={@code_form} id="code-form" phx-submit="verify" class="space-y-4">
              <p class="text-sm text-fg-muted">
                {gettext("We sent a 6-digit code to %{email}. It expires in 10 minutes.",
                  email: @email
                )}
              </p>
              <input
                id="code-input"
                name="code"
                type="text"
                inputmode="numeric"
                autocomplete="one-time-code"
                pattern="[0-9 ]*"
                maxlength="7"
                required
                aria-label={gettext("Verification code")}
                phx-mounted={JS.focus()}
                class="h-14 w-full rounded-lg border border-border-strong bg-surface text-center font-mono text-2xl tracking-[0.5em] text-fg shadow-xs focus:border-accent focus:ring-3 focus:ring-accent/20 focus:outline-none"
              />
              <p :if={@gate_error} id="gate-error" class="text-sm text-danger-fg">{@gate_error}</p>
              <.button type="submit" variant="primary" size="lg" class="w-full" id="verify-submit">
                {gettext("Verify and view")}
              </.button>
              <div class="flex justify-between text-sm">
                <button
                  type="button"
                  id="resend-code"
                  phx-click="resend"
                  class="cursor-pointer text-fg-muted hover:text-fg"
                >
                  {gettext("Send a new code")}
                </button>
                <button
                  type="button"
                  phx-click="change_email"
                  class="cursor-pointer text-fg-muted hover:text-fg"
                >
                  {gettext("Use another email")}
                </button>
              </div>
            </.form>
            <.access_form :if={@grant_token} slug={@link.slug} token={@grant_token} />
          </.public_card>
        <% :room -> %>
          <header class="sticky top-0 z-20 flex h-(--topbar-height) items-center gap-3 border-b border-border bg-canvas/85 px-4 backdrop-blur-md">
            <span class="flex min-w-0 items-center gap-2">
              <Layouts.logo class="size-5 shrink-0" />
              <span class="text-sm font-medium text-fg-muted">{@workspace.name}</span>
            </span>
            <div class="ml-auto"><Layouts.theme_toggle id="viewer-theme" /></div>
          </header>
          <main id="room-index" class="mx-auto max-w-3xl px-4 py-10">
            <p class="text-xs font-medium text-fg-subtle">
              {gettext("%{workspace} shared these documents with you", workspace: @workspace.name)}
            </p>
            <h1 class="mt-1 text-2xl font-semibold text-fg">{@link.room.name}</h1>
            <p
              :if={@link.room.description != ""}
              class="mt-2 text-md text-fg-muted whitespace-pre-line"
            >
              {@link.room.description}
            </p>
            <ol class="mt-8 space-y-2">
              <li
                :for={{doc, i} <- Enum.with_index(@link.room.documents, 1)}
                id={"room-doc-#{doc.id}"}
              >
                <.link
                  patch={~p"/v/#{@link.slug}/d/#{doc.id}"}
                  class="group flex items-center gap-4 rounded-xl border border-border bg-surface px-4 py-3.5 shadow-xs transition-[border-color,box-shadow,transform] duration-(--duration-base) hover:-translate-y-px hover:border-border-strong hover:shadow-md"
                >
                  <span class="w-5 text-right text-sm text-fg-subtle tabular-nums">{i}</span>
                  <span class="flex size-9 shrink-0 items-center justify-center rounded-lg bg-accent-soft text-accent-fg">
                    <.icon name="hero-document-text" class="size-5" />
                  </span>
                  <span class="min-w-0 flex-1">
                    <span class="block truncate font-medium text-fg">{doc.title}</span>
                    <span class="block text-xs text-fg-subtle tabular-nums">
                      {ngettext("%{count} page", "%{count} pages", doc.current_version.page_count)}
                    </span>
                  </span>
                  <.icon
                    name="hero-chevron-right-mini"
                    class="size-4 text-fg-faint transition-transform group-hover:translate-x-0.5"
                  />
                </.link>
              </li>
            </ol>
          </main>
        <% :reading -> %>
          <header class="sticky top-0 z-20 flex h-(--topbar-height) items-center gap-3 border-b border-border bg-canvas/85 px-4 backdrop-blur-md">
            <span class="flex min-w-0 items-center gap-2">
              <Layouts.logo class="size-5 shrink-0" />
              <span class="hidden text-sm font-medium text-fg-muted sm:inline">{@workspace.name}</span>
              <.icon name="hero-chevron-right-micro" class="hidden size-3.5 text-fg-faint sm:inline" />
              <.link
                :if={@link.room}
                id="back-to-room"
                patch={~p"/v/#{@link.slug}"}
                class="truncate rounded-md px-1 text-sm text-fg-muted transition-colors hover:bg-hover hover:text-fg"
              >
                {@link.room.name}
              </.link>
              <.icon :if={@link.room} name="hero-chevron-right-micro" class="size-3.5 text-fg-faint" />
              <span class="truncate text-sm font-medium text-fg">{@document.title}</span>
            </span>
            <div class="ml-auto flex items-center gap-1.5">
              <.button
                :if={@link.allow_download && @visit_token && @version.pdf_key}
                id="download-pdf"
                size="sm"
                icon="hero-arrow-down-tray-mini"
                href={~p"/v/#{@link.slug}/download/#{@visit_token}/pdf"}
              >
                {gettext("Download")}
              </.button>
              <.button
                :if={
                  @visit_token && !@link.watermark &&
                    ((@link.allow_original_download and Version.office?(@version)) or
                       (@link.allow_download and Version.kind(@version) == :sheets))
                }
                id="download-original"
                size="sm"
                variant="ghost"
                href={~p"/v/#{@link.slug}/download/#{@visit_token}/original"}
              >
                {gettext("Original")}
              </.button>
              <Layouts.theme_toggle id="viewer-theme" />
            </div>
          </header>
          <main class="px-3 py-6 sm:px-6">
            <%= cond do %>
              <% @visit_token && Version.kind(@version) == :sheets -> %>
                <.sheet_viewer
                  id="sheets"
                  sheet={@sheet}
                  rows={@streams.sheet_rows}
                  track
                  watermark={@watermark}
                />
              <% @visit_token -> %>
                <.viewer
                  id="viewer"
                  pages={@streams.pages}
                  thumbs={@streams.thumbs}
                  page_count={@version.page_count}
                  src={&~p"/v/#{@link.slug}/p/#{@visit_token}/#{&1.number}/#{Pdf.view_width()}"}
                  thumb_src={
                    &~p"/v/#{@link.slug}/p/#{@visit_token}/#{&1.number}/#{Pdf.thumb_width()}"
                  }
                  track
                />
              <% true -> %>
                <%!-- Dead render: pages load once the live connection starts the visit. --%>
                <div id="viewer-loading" class="mx-auto max-w-3xl space-y-4">
                  <.skeleton :for={_ <- 1..2} class="aspect-[1/1.414] w-full rounded-md" />
                </div>
            <% end %>
          </main>
      <% end %>
      <Layouts.flash_group flash={@flash} />
    </div>
    """
  end

  attr :workspace, :any, required: true
  slot :inner_block, required: true

  defp public_card(assigns) do
    ~H"""
    <div class="relative flex min-h-dvh flex-col items-center justify-center px-4 py-12">
      <div
        class="pointer-events-none absolute inset-x-0 top-0 h-72 bg-[radial-gradient(60%_100%_at_50%_0%,var(--color-accent-soft),transparent)] opacity-70"
        aria-hidden="true"
      />
      <div class="relative w-full max-w-sm animate-fade-in">
        <div class="mb-8 flex items-center justify-center gap-2.5">
          <Layouts.logo class="size-7" />
          <span class="text-lg font-semibold tracking-tight text-fg">{@workspace.name}</span>
        </div>
        <div class="rounded-xl border border-border bg-surface p-6 shadow-md sm:p-8">
          {render_slot(@inner_block)}
        </div>
        <p class="mt-6 text-center text-xs text-fg-subtle">
          {gettext("Shared securely with Readout")}
        </p>
      </div>
    </div>
    """
  end

  attr :link, :any, required: true
  attr :workspace, :any, required: true

  defp doc_heading(assigns) do
    ~H"""
    <div class="mb-6">
      <p class="text-xs font-medium text-fg-subtle">
        <%= if @link.room do %>
          {gettext("%{workspace} shared these documents with you", workspace: @workspace.name)}
        <% else %>
          {gettext("%{workspace} shared a document with you", workspace: @workspace.name)}
        <% end %>
      </p>
      <h1 class="mt-1 text-xl font-semibold text-fg">{Link.title(@link)}</h1>
    </div>
    """
  end

  attr :slug, :string, required: true
  attr :token, :string, required: true

  # Posts the signed grant to the session controller as soon as it renders.
  defp access_form(assigns) do
    ~H"""
    <.form
      for={%{}}
      id="access-form"
      action={~p"/v/#{@slug}/access"}
      phx-trigger-action
      class="hidden"
    >
      <input type="hidden" name="grant" value={@token} />
    </.form>
    """
  end

  ## Mount

  @impl true
  def mount(%{"slug" => slug}, session, socket) do
    socket =
      socket
      |> assign(:workspace, %Readout.Workspace.Settings{name: gettext("Readout")})
      |> assign(:page_title, gettext("Shared document"))
      |> assign(gate_error: nil, grant_token: nil, visit: nil, visit_token: nil, tracker: nil)
      |> assign(document: nil, version: nil, access: nil, current_path: "/v/" <> slug)
      |> stream_configure(:pages, dom_id: &"page-#{&1.number}")
      |> stream_configure(:thumbs, dom_id: &"thumb-#{&1.number}")
      |> assign(:client_key, client_key(socket))
      # connect_info is only readable during mount: keep what visits need.
      |> assign(:client_ip, connected?(socket) && ClientIP.from_socket(socket))
      |> assign(:user_agent, connected?(socket) && get_connect_info(socket, :user_agent))

    with {:ok, link} <- Links.fetch_public_link(slug),
         grant = ViewerAccess.grant(session, link),
         device_id = session["device:" <> link.slug],
         known = known_email(session, link),
         # A one-time or limited link that this device hasn't opened yet. With
         # an email gate and no email yet, the gate decides (a known reader may
         # be on a new device).
         email = (grant && grant["email"]) || known,
         true <-
           (link.require_email and is_nil(email)) ||
             Links.admits?(link, %{device_id: device_id, email: email}) ||
             {:error, :used_up} do
      if connected?(socket), do: Links.subscribe_viewer(link)

      {:ok,
       socket
       |> assign(:link, link)
       |> assign(:workspace, link.workspace)
       |> assign(:page_title, Link.title(link))
       |> assign(:known_email, known)
       |> assign(:device_id, device_id)
       |> enter(grant)}
    else
      {:error, reason} -> {:ok, assign(socket, state: :unavailable, reason: reason)}
    end
  end

  # A verified email remembered on this device (only meaningful for links
  # that verify emails, and only if it is still allowed).
  defp known_email(session, %Link{require_verification: true} = link) do
    case session["verified:" <> link.slug] do
      email when is_binary(email) -> if Link.allows_email?(link, email), do: email
      _ -> nil
    end
  end

  defp known_email(_session, _link), do: nil

  # Already granted, or nothing to ask: in (handle_params decides what to
  # show). Otherwise: the gate.
  defp enter(socket, %{"email" => email, "verified" => verified?}),
    do: assign(socket, state: :entering, access: {email, verified?})

  defp enter(%{assigns: %{link: link}} = socket, nil) do
    if not link.require_email and not Link.password?(link) do
      assign(socket, state: :entering, access: {nil, false})
    else
      socket
      |> assign(:state, :gate)
      |> assign(
        :gate_form,
        to_form(%{"email" => socket.assigns.known_email || "", "password" => ""}, as: "gate")
      )
    end
  end

  @impl true
  def handle_params(params, uri, socket) do
    socket = assign(socket, :current_path, URI.parse(uri).path)

    case socket.assigns.state do
      # Just mounted: the link was checked a moment ago.
      :entering ->
        navigate(params, socket)

      state when state in [:room, :reading] ->
        case refresh_link(socket) do
          {:ok, socket} -> navigate(params, socket)
          :revoked -> {:noreply, reload(socket)}
        end

      _ ->
        {:noreply, socket}
    end
  end

  defp navigate(params, %{assigns: %{state: state, link: link}} = socket) do
    cond do
      # A single document's link.
      not Link.room?(link) ->
        if state == :reading,
          do: {:noreply, socket},
          else: {:noreply, start_reading(socket, link.document)}

      # A room's index.
      socket.assigns.live_action == :show ->
        {:noreply,
         socket
         |> finish_visit()
         |> assign(state: :room, document: nil, page_title: link.room.name)}

      # A document inside the room.
      doc = Enum.find(link.room.documents, &(&1.id == params["document_id"])) ->
        if state == :reading and match?(%{id: id} when id == doc.id, socket.assigns.document) do
          {:noreply, socket}
        else
          {:noreply, socket |> finish_visit() |> start_reading(doc)}
        end

      true ->
        {:noreply, push_patch(socket, to: ~p"/v/#{link.slug}")}
    end
  end

  ## Re-checking access

  # The link as it is now, if its rules haven't changed since this page got in.
  defp refresh_link(%{assigns: %{link: link}} = socket) do
    case Links.fetch_public_link(link.slug) do
      {:ok, %Link{access_revision: rev} = fresh} when rev == link.access_revision ->
        {:ok, assign(socket, link: fresh, workspace: fresh.workspace)}

      _ ->
        :revoked
    end
  end

  # While reading: the document must still be shared, at this version.
  defp recheck(%{assigns: %{state: :reading, link: link} = assigns} = socket) do
    case Links.check_access(
           link.slug,
           link.access_revision,
           assigns.document.id,
           assigns.version.id
         ) do
      {:ok, fresh_link, _document} -> {:ok, assign(socket, :workspace, fresh_link.workspace)}
      {:error, _} -> {:revoked, reload(socket)}
    end
  end

  defp recheck(socket), do: {:revoked, socket}

  # Start over: mount decides again (gate, unavailable, or the new version).
  defp reload(socket) do
    socket
    |> finish_visit()
    |> push_navigate(to: socket.assigns.current_path)
  end

  defp revalidate(%{assigns: %{state: :reading}} = socket), do: socket |> recheck() |> elem(1)

  defp revalidate(%{assigns: %{state: state}} = socket)
       when state in [:room, :gate, :code] do
    case refresh_link(socket) do
      {:ok, socket} -> socket
      :revoked -> reload(socket)
    end
  end

  defp revalidate(socket), do: socket

  # Whether a document or room event concerns this link.
  defp affects?(%{assigns: %{link: %Link{} = link}}, event, id) do
    case event do
      :room_updated -> link.room_id == id
      :workspace_updated -> link.workspace_id == id
      _ when link.document_id == id -> true
      _ when is_nil(link.room) -> false
      _ -> Enum.any?(link.room.documents, &(&1.id == id))
    end
  end

  defp affects?(_socket, _event, _id), do: false

  defp start_reading(socket, document) do
    {email, verified?} = socket.assigns.access
    version = document.current_version

    socket =
      socket
      |> assign(
        state: :reading,
        email: email,
        verified: verified?,
        document: document,
        version: version
      )
      |> assign(:page_title, document.title)
      |> assign(:watermark, watermark(socket.assigns.link, email))

    if connected?(socket) do
      case new_visit(socket, document) do
        {:ok, visit} ->
          if is_nil(socket.assigns.tracker), do: Process.send_after(self(), :tick, @tick_ms)

          socket
          |> assign(:visit, visit)
          |> assign(:visit_token, ViewerAccess.sign_visit(visit.id, link_revision(socket)))
          |> assign(:tracker, Tracker.new(version.page_count, now()))
          |> track_presence()
          |> show_content(version)

        {:error, :used_up} ->
          assign(socket, state: :unavailable, reason: :used_up)
      end
    else
      socket |> stream(:pages, [], reset: true) |> stream(:thumbs, [], reset: true)
    end
  end

  defp new_visit(socket, document) do
    %{link: link, email: email, verified: verified?} = socket.assigns

    Links.start_visit(link, %{
      document: document,
      email: email,
      email_verified: verified?,
      device_id: socket.assigns.device_id,
      ip: socket.assigns.client_ip || nil,
      user_agent: socket.assigns.user_agent || nil
    })
  end

  defp link_revision(socket), do: socket.assigns.link.access_revision

  defp watermark(%Link{watermark: true}, email) do
    stamp = Calendar.strftime(DateTime.utc_now(), "%Y-%m-%d %H:%M UTC")
    Enum.join(Enum.reject([email, stamp], &is_nil/1), " · ")
  end

  defp watermark(_link, _email), do: nil

  defp client_key(socket) do
    if connected?(socket), do: ClientIP.from_socket(socket) || "unknown", else: "dead"
  end

  ## Gate

  @impl true
  # The gate, the code and resending it decide with the link as it is now; if
  # its rules changed since the page loaded, the page reloads instead.
  def handle_event(event, params, %{assigns: %{state: state}} = socket)
      when event in ["gate", "verify", "resend"] and state in [:gate, :code] do
    case refresh_link(socket) do
      {:ok, socket} -> gate_event(event, params, socket)
      :revoked -> {:noreply, reload(socket)}
    end
  end

  def handle_event("change_email", _params, socket) do
    {:noreply,
     socket
     |> assign(state: :gate, gate_error: nil, known_email: nil)
     |> assign(:gate_form, to_form(%{"email" => "", "password" => ""}, as: "gate"))}
  end

  ## Reading: the client says which page and whether it's visible; the
  ## server measures the time (Readout.Analytics.Tracker).

  def handle_event("page", %{"page" => page}, socket) when is_integer(page) do
    socket = ensure_visit(socket)

    case socket.assigns.tracker do
      nil ->
        {:noreply, socket}

      tracker ->
        socket = assign(socket, :tracker, Tracker.page(tracker, page, now()))
        {:noreply, update_presence(socket, %{page: socket.assigns.tracker.page})}
    end
  end

  def handle_event("visibility", %{"visible" => visible}, socket) when is_boolean(visible) do
    socket = if visible, do: ensure_visit(socket), else: socket

    case socket.assigns.tracker do
      nil -> {:noreply, socket}
      tracker -> {:noreply, assign(socket, :tracker, Tracker.visibility(tracker, visible, now()))}
    end
  end

  def handle_event("activity", _params, socket) do
    socket = ensure_visit(socket)

    case socket.assigns.tracker do
      nil -> {:noreply, socket}
      tracker -> {:noreply, assign(socket, :tracker, Tracker.activity(tracker, now()))}
    end
  end

  # Spreadsheets: rows are served from the LiveView, so every sheet event
  # re-checks access first. Switching sheets moves the reader to that "page".
  def handle_event("sheet:" <> _ = event, params, socket) do
    case recheck(socket) do
      {:ok, socket} ->
        socket = ReadoutWeb.SheetView.handle_event(event, params, socket)

        if event == "sheet:select",
          do: handle_event("page", %{"page" => socket.assigns.sheet.index}, socket),
          else: {:noreply, socket}

      {:revoked, socket} ->
        {:noreply, socket}
    end
  end

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  defp gate_event("gate", %{"gate" => params}, %{assigns: %{state: :gate, link: link}} = socket) do
    params =
      if socket.assigns.known_email,
        do: Map.put(params, "email", socket.assigns.known_email),
        else: params

    case Links.check_gate(link, params, socket.assigns.client_key) do
      {:ok, email} ->
        cond do
          not Links.admits?(link, %{device_id: socket.assigns.device_id, email: email}) ->
            {:noreply, assign(socket, :gate_error, gate_error(:used_up))}

          not link.require_verification ->
            {:noreply, grant(socket, email, false)}

          socket.assigns.known_email == email ->
            {:noreply, grant(socket, email, true)}

          not Readout.Mailer.enabled?() ->
            {:noreply,
             assign(
               socket,
               :gate_error,
               gettext("Email verification isn't available right now. Please contact the sender.")
             )}

          true ->
            send_code(socket, email)
        end

      {:error, reason} ->
        {:noreply,
         socket
         |> assign(:gate_error, gate_error(reason))
         |> assign(:gate_form, to_form(Map.put(params, "password", ""), as: "gate"))}
    end
  end

  defp gate_event("verify", %{"code" => code}, %{assigns: %{state: :code}} = socket) do
    %{link: link, email: email} = socket.assigns

    with :ok <-
           Readout.RateLimit.hit(
             {:verify, link.id, socket.assigns.client_key},
             20,
             :timer.minutes(10)
           ),
         :ok <- Links.verify_code(link, email, code) do
      {:noreply, grant(socket, email, true)}
    else
      {:error, reason} -> {:noreply, assign(socket, :gate_error, gate_error(reason))}
    end
  end

  defp gate_event("resend", _params, %{assigns: %{state: :code}} = socket) do
    send_code(socket, socket.assigns.email)
  end

  defp gate_event(_event, _params, socket), do: {:noreply, socket}

  # Page images (the viewer hook reports pages), or sheets (the server starts
  # the reader on sheet 1).
  defp show_content(socket, version) do
    case Version.kind(version) do
      :sheets ->
        socket = ReadoutWeb.SheetView.init(socket, version)

        socket
        |> assign(:tracker, Tracker.page(socket.assigns.tracker, 1, now()))
        |> update_presence(%{page: 1})

      :pages ->
        pages = Documents.list_pages(version)
        socket |> stream(:pages, pages, reset: true) |> stream(:thumbs, pages, reset: true)
    end
  end

  @impl true
  def handle_info(:tick, %{assigns: %{tracker: %Tracker{} = tracker}} = socket) do
    socket = flush(socket)

    case recheck(socket) do
      {:revoked, socket} ->
        {:noreply, socket}

      {:ok, socket} ->
        Process.send_after(self(), :tick, @tick_ms)

        # Gone for a while: end this visit. Coming back starts a new one.
        if Tracker.ended?(tracker, now()),
          do: {:noreply, finish_visit(socket)},
          else: {:noreply, socket}
    end
  end

  def handle_info(:tick, socket), do: {:noreply, socket}

  # The link, its document or its room changed (ids only): re-check.
  def handle_info({event, id}, socket) when is_atom(event) and is_binary(id) do
    if affects?(socket, event, id),
      do: {:noreply, revalidate(socket)},
      else: {:noreply, socket}
  end

  def handle_info(_message, socket), do: {:noreply, socket}

  defp flush(%{assigns: %{tracker: %Tracker{} = tracker, visit: visit}} = socket) do
    {tracker, ms, views} = Tracker.flush(tracker, now())
    visit = Analytics.record(visit, ms, views, tracker.page)
    assign(socket, tracker: tracker, visit: visit)
  end

  defp flush(socket), do: socket

  # Only a visit still being tracked can finish (once).
  defp finish_visit(%{assigns: %{visit: %{} = visit, tracker: %Tracker{}}} = socket) do
    socket = flush(socket)
    Links.end_visit(visit)
    untrack_presence(socket)
    assign(socket, tracker: nil, visit: %{visit | ended_at: DateTime.utc_now()})
  end

  defp finish_visit(socket), do: socket

  # A reader returning after their visit ended for inactivity gets a new one
  # (the page images keep working: their token outlives the visit).
  defp ensure_visit(
         %{assigns: %{state: :reading, tracker: nil, visit: %{ended_at: %DateTime{}}}} = socket
       ) do
    with {:ok, socket} <- recheck(socket),
         {:ok, visit} <- new_visit(socket, socket.assigns.document) do
      Process.send_after(self(), :tick, @tick_ms)

      socket
      |> assign(:visit, visit)
      |> assign(:tracker, Tracker.new(socket.assigns.version.page_count, now()))
      |> track_presence()
    else
      {:revoked, socket} -> socket
      {:error, :used_up} -> reload(socket)
    end
  end

  defp ensure_visit(socket), do: socket

  defp track_presence(%{assigns: %{visit: visit, link: link}} = socket) do
    meta = %{visit_id: visit.id, document_id: visit.document_id, page: nil}

    {:ok, _} =
      Presence.track(
        self(),
        Presence.document_topic(link.workspace_id, meta.document_id),
        visit.id,
        meta
      )

    {:ok, _} = Presence.track(self(), Presence.workspace_topic(link.workspace_id), visit.id, meta)
    assign(socket, :presence_meta, meta)
  end

  defp update_presence(
         %{assigns: %{presence_meta: meta, visit: visit, link: link}} = socket,
         changes
       ) do
    meta = Map.merge(meta, changes)

    if meta != socket.assigns.presence_meta do
      Presence.update(
        self(),
        Presence.document_topic(link.workspace_id, meta.document_id),
        visit.id,
        meta
      )

      Presence.update(self(), Presence.workspace_topic(link.workspace_id), visit.id, meta)
    end

    assign(socket, :presence_meta, meta)
  end

  defp update_presence(socket, _changes), do: socket

  defp untrack_presence(%{assigns: %{visit: visit, document: document, link: link}}) do
    Presence.untrack(
      self(),
      Presence.document_topic(document.workspace_id, document.id),
      visit.id
    )

    Presence.untrack(self(), Presence.workspace_topic(link.workspace_id), visit.id)
  end

  defp now, do: System.monotonic_time(:millisecond)

  defp send_code(socket, email) do
    case Links.send_verification(
           socket.assigns.link,
           email,
           socket.assigns.locale,
           socket.assigns.client_key
         ) do
      :ok ->
        {:noreply,
         socket
         |> assign(state: :code, email: email, gate_error: nil)
         |> assign(:code_form, to_form(%{}, as: "code"))}

      {:error, :rate_limited} ->
        {:noreply, assign(socket, :gate_error, gate_error(:rate_limited))}
    end
  end

  # Hand the signed grant to the session controller (it sets the session and,
  # for verified emails, the device cookie), which redirects back here.
  defp grant(socket, email, verified?) do
    assign(socket,
      grant_token: ViewerAccess.sign_grant(socket.assigns.link, email, verified?),
      gate_error: nil
    )
  end

  @impl true
  def terminate(_reason, %{assigns: %{visit: %{} = visit, tracker: %Tracker{}}} = socket) do
    flush(socket)
    Links.end_visit(visit)
  end

  def terminate(_reason, _socket), do: :ok

  ## Copy

  defp gate_error(:wrong_password), do: gettext("That password isn't right.")
  defp gate_error(:invalid_email), do: gettext("Please enter a valid email address.")
  defp gate_error(:email_not_allowed), do: gettext("This email can't open this document.")

  defp gate_error(:rate_limited),
    do: gettext("Too many attempts. Please wait a few minutes and try again.")

  defp gate_error(:wrong_code), do: gettext("That code isn't right.")
  defp gate_error(:expired), do: gettext("That code has expired. Send a new one.")
  defp gate_error(:too_many_attempts), do: gettext("Too many wrong codes. Send a new one.")

  defp gate_error(:used_up),
    do: gettext("This link has already been opened by the people it was meant for.")

  defp unavailable_icon(:expired), do: "hero-clock"
  defp unavailable_icon(:used_up), do: "hero-lock-closed"
  defp unavailable_icon(:not_ready), do: "hero-arrow-path"
  defp unavailable_icon(_), do: "hero-link-slash"

  defp unavailable_title(:expired), do: gettext("This link has expired")
  defp unavailable_title(:used_up), do: gettext("This link has already been used")
  defp unavailable_title(:not_ready), do: gettext("This document is almost ready")
  defp unavailable_title(_), do: gettext("This link isn't available")

  defp unavailable_text(:not_ready),
    do: gettext("It's being prepared. Please try again in a minute.")

  defp unavailable_text(_), do: gettext("Ask the person who shared it for a new link.")
end
