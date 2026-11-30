defmodule ReadoutWeb.Tour do
  @moduledoc """
  The first-time walkthrough: a few steps that each spotlight a real part of
  the app, with a popover (title, a sentence or two, Back / Next / Skip and
  "2 of 6").

  Rendered by the app shell on every page (`id="tour"`). It starts by itself
  while the user's tour is pending (`Readout.Accounts.tour_pending?/1`: new
  people after setup or accepting an invitation), and again after "Take the
  tour again" (`start/0`, from the help panel, the user menu and the command
  palette). Finishing or skipping is stored on the user; so is the current
  step, because a step may live on another page.

  The server owns the steps and the state. The colocated `.Tour` hook only
  places the spotlight and the card, and handles the keyboard: Esc skips,
  ←/→ and Enter move. When a step's target isn't on the page, the hook goes to
  the step's `path`; if the target still isn't visible there (or on phones,
  where the sidebar is hidden), the card is shown centred instead.
  """
  use ReadoutWeb, :live_component

  alias Phoenix.LiveView.ColocatedHook
  alias Readout.{Accounts, Policy, Workspace}

  @doc "A JS command that starts the walkthrough again from its first step."
  def start(js \\ %JS{}), do: JS.push(js, "start", target: "#tour")

  @doc """
  The steps for this person. Steps about things they can't do are left out.

  Each step has an `:id`, a `:target` (CSS selector of the element to
  spotlight), an optional `:path` (where the target lives, when it isn't in
  the shell), a `:title` and a `:body`.
  """
  def steps(scope), do: steps(scope, length(Workspace.list_available(scope)))

  defp steps(scope, workspace_count) do
    [
      %{
        id: "documents",
        target: "#nav-library",
        title: gettext("Welcome to Readout"),
        body:
          gettext(
            "Your documents and rooms live here. A room bundles several documents behind one link."
          )
      },
      Policy.can?(scope, :upload_document, :workspace) &&
        %{
          id: "upload",
          target: "#upload-button",
          path: ~p"/documents",
          title: gettext("Upload a document"),
          body:
            gettext(
              "Press Upload or drop files anywhere on the page: PDF, Word, PowerPoint, Excel or CSV. Readout turns them into pages that open in any browser."
            )
        },
      Policy.can?(scope, :upload_document, :workspace) &&
        %{
          id: "share",
          target: "#share-button",
          title: gettext("Share it with a link"),
          body:
            gettext(
              "Open a document and press Share. Each link can ask for an email or a password, expire, or allow downloads, and you can turn it off at any time."
            )
        },
      %{
        id: "analytics",
        target: "#nav-analytics",
        title: gettext("See who read what"),
        body:
          gettext(
            "Analytics shows who opened each link, how long they spent on every page, and when they came back."
          )
      },
      %{
        id: "notifications",
        target: "#notifications-button",
        title: gettext("Notifications"),
        body:
          gettext(
            "The bell tells you when someone opens your link or finishes reading, and when a new version is ready."
          )
      },
      %{
        id: "palette",
        target: "#search-button",
        title: gettext("Search and commands"),
        body:
          gettext(
            "Press Ctrl+K (⌘K on a Mac) to find a document, jump to any page or run an action without the mouse."
          )
      },
      Policy.can?(scope, :invite, :workspace) &&
        %{
          id: "invite",
          target: "#invite-button",
          path: ~p"/settings/members",
          title: gettext("Invite your team"),
          body:
            gettext(
              "Invite people by email and pick their role: members upload and share, observers only read, admins also manage people."
            )
        },
      workspace_count > 1 &&
        %{
          id: "workspaces",
          target: "#workspace-switcher-trigger",
          title: gettext("Switch workspaces"),
          body:
            gettext(
              "Choose a workspace at the top of the sidebar. Each workspace has its own documents, rooms and analytics."
            )
        },
      %{
        id: "help",
        target: "#help-button",
        title: gettext("Help is always here"),
        body:
          gettext(
            "Press ? or this button for short how-tos, the keyboard shortcuts and this tour again."
          )
      }
    ]
    |> Enum.filter(& &1)
  end

  @impl true
  def mount(socket), do: {:ok, assign(socket, index: nil, steps: [])}

  @impl true
  def update(assigns, socket) do
    socket = assign(socket, id: assigns.id, current_scope: assigns.current_scope)

    # The user's tour fields are read once per page; afterwards this component
    # owns the state (the scope's copy of the user isn't refreshed).
    if socket.assigns[:loaded] do
      {:ok, socket}
    else
      steps = steps(socket.assigns.current_scope, assigns.workspace_count)
      user = socket.assigns.current_scope.user

      index =
        if Accounts.tour_pending?(user), do: min(user.tour_step, length(steps) - 1)

      {:ok, assign(socket, loaded: true, steps: steps, index: index)}
    end
  end

  @impl true
  def handle_event("start", _params, socket) do
    {:ok, _user} = Accounts.restart_tour(socket.assigns.current_scope)
    {:noreply, assign(socket, index: 0)}
  end

  def handle_event("next", _params, %{assigns: %{index: index}} = socket)
      when is_integer(index) do
    if index + 1 >= length(socket.assigns.steps), do: finish(socket), else: go(socket, index + 1)
  end

  def handle_event("back", _params, %{assigns: %{index: index}} = socket)
      when is_integer(index) do
    go(socket, max(index - 1, 0))
  end

  def handle_event("skip", _params, socket), do: finish(socket)

  # A stale click after the tour ended (e.g. a double click on "Done").
  def handle_event(_event, _params, socket), do: {:noreply, socket}

  defp go(socket, index) do
    {:ok, _user} = Accounts.update_tour_step(socket.assigns.current_scope, index)
    {:noreply, assign(socket, index: index)}
  end

  defp finish(socket) do
    if socket.assigns.index,
      do: {:ok, _user} = Accounts.complete_tour(socket.assigns.current_scope)

    {:noreply, assign(socket, index: nil)}
  end

  @impl true
  def render(assigns) do
    assigns =
      assign(assigns,
        step: assigns.index && Enum.at(assigns.steps, assigns.index),
        total: length(assigns.steps)
      )

    ~H"""
    <div id={@id}>
      <dialog
        :if={@step}
        id="tour-dialog"
        class="ui-tour"
        data-tour
        data-step={@step.id}
        data-target={@step.target}
        data-path={@step[:path]}
        aria-labelledby="tour-title"
        aria-describedby="tour-body"
        phx-hook=".Tour"
        phx-target={@myself}
        phx-mounted={JS.ignore_attributes(["open", "data-ready", "data-placement"])}
      >
        <%!-- The hook sets their position; patches must keep it. --%>
        <div
          id="tour-spot"
          class="ui-tour-spot"
          data-tour-spot
          aria-hidden="true"
          phx-mounted={JS.ignore_attributes(["style"])}
        >
        </div>
        <div
          id="tour-card"
          data-tour-card
          phx-mounted={JS.ignore_attributes(["style"])}
          class="ui-tour-card rounded-xl border border-border bg-raised p-4 shadow-xl"
        >
          <div class="mb-2 flex items-center justify-between gap-3">
            <span id="tour-counter" class="text-2xs font-medium text-fg-subtle tabular-nums">
              {gettext("%{current} of %{total}", current: @index + 1, total: @total)}
            </span>
            <span class="flex gap-1" aria-hidden="true">
              <span
                :for={i <- 0..(@total - 1)}
                class={[
                  "h-1 rounded-full transition-[width,background-color] duration-(--duration-base) ease-(--ease-out)",
                  if(i == @index, do: "w-4 bg-accent", else: "w-1 bg-border-strong")
                ]}
              />
            </span>
          </div>
          <h2 id="tour-title" class="text-md font-semibold text-fg">{@step.title}</h2>
          <p id="tour-body" class="mt-1 text-sm text-fg-muted">{@step.body}</p>
          <div class="mt-4 flex items-center gap-2">
            <.button id="tour-skip" variant="ghost" size="sm" phx-click="skip" phx-target={@myself}>
              {gettext("Skip tour")}
            </.button>
            <span class="flex-1"></span>
            <.button
              :if={@index > 0}
              id="tour-back"
              size="sm"
              phx-click="back"
              phx-target={@myself}
            >
              {gettext("Back")}
            </.button>
            <.button
              id="tour-next"
              variant="primary"
              size="sm"
              phx-click="next"
              phx-target={@myself}
            >
              {if @index + 1 == @total, do: gettext("Done"), else: gettext("Next")}
            </.button>
          </div>
        </div>
      </dialog>
      <script :type={ColocatedHook} name=".Tour">
        // Places the spotlight and the card around the step's target, and
        // handles the keyboard. The <dialog> is modal: focus stays in the card
        // and the page behind is inert. Esc (the dialog's cancel) skips.
        const MARGIN = 12, GAP = 12, PAD = 6
        const clamp = (n, min, max) => Math.max(min, Math.min(n, max))

        export default {
          mounted() {
            this.spot = this.el.querySelector("[data-tour-spot]")
            this.card = this.el.querySelector("[data-tour-card]")
            this.el.addEventListener("cancel", e => { e.preventDefault(); this.pushEventTo(this.el, "skip", {}) })
            this.el.addEventListener("keydown", e => {
              if (e.key === "ArrowRight") { e.preventDefault(); this.click("#tour-next") }
              else if (e.key === "ArrowLeft") { e.preventDefault(); this.click("#tour-back") }
              else if (e.key === "Enter" && !e.target.closest("button, a")) { e.preventDefault(); this.click("#tour-next") }
            })
            this.onMove = () => this.place()
            window.addEventListener("resize", this.onMove)
            window.addEventListener("scroll", this.onMove, true)
            this.show()
          },
          updated() { this.show() },
          destroyed() {
            window.removeEventListener("resize", this.onMove)
            window.removeEventListener("scroll", this.onMove, true)
          },
          click(selector) { this.el.querySelector(selector)?.click() },
          target() {
            const el = this.el.dataset.target && document.querySelector(this.el.dataset.target)
            if (!el || this.el.contains(el)) return null
            if (el.checkVisibility && !el.checkVisibility({visibilityProperty: true})) return null
            const r = el.getBoundingClientRect()
            return r.width > 0 && r.height > 0 ? el : null
          },
          inView(el) {
            const r = el.getBoundingClientRect()
            return r.left >= 0 && r.top >= 0 && r.right <= innerWidth && r.bottom <= innerHeight
          },
          show() {
            const path = this.el.dataset.path
            let el = this.target()
            // The step lives on another page: go there (the step is saved, so
            // the tour picks up on arrival). Already there: show it centred.
            if (!el && path && location.pathname !== path) return this.js().navigate(path)
            if (!this.el.open) this.el.showModal()
            if (el && !this.inView(el)) {
              el.scrollIntoView({block: "center", inline: "nearest"})
              if (!this.inView(el)) el = null
            }
            this.current = el
            this.place()
            this.el.querySelector("#tour-next")?.focus({preventScroll: true})
            // Transitions only after the first placement, so the card doesn't
            // fly in from the corner.
            requestAnimationFrame(() => this.el.setAttribute("data-ready", ""))
          },
          place() {
            if (!this.card) return
            const vw = innerWidth, vh = innerHeight
            const cw = this.card.offsetWidth, ch = this.card.offsetHeight
            const el = this.current && this.current.isConnected ? this.current : null
            let spot, pos

            if (el) {
              const r = el.getBoundingClientRect()
              spot = {top: r.top - PAD, left: r.left - PAD, width: r.width + 2 * PAD, height: r.height + 2 * PAD}
              const midY = spot.top + spot.height / 2 - ch / 2
              const midX = spot.left + spot.width / 2 - cw / 2
              const options = [
                {top: midY, left: spot.left + spot.width + GAP, fits: spot.left + spot.width + GAP + cw <= vw - MARGIN},
                {top: spot.top + spot.height + GAP, left: midX, fits: spot.top + spot.height + GAP + ch <= vh - MARGIN},
                {top: spot.top - GAP - ch, left: midX, fits: spot.top - GAP - ch >= MARGIN},
                {top: midY, left: spot.left - GAP - cw, fits: spot.left - GAP - cw >= MARGIN}
              ]
              pos = options.find(o => o.fits) || options[1]
            } else {
              spot = {top: vh / 2, left: vw / 2, width: 0, height: 0}
              pos = {top: (vh - ch) / 2, left: (vw - cw) / 2}
            }

            this.el.setAttribute("data-placement", el ? "anchored" : "center")
            Object.assign(this.spot.style, {
              top: `${spot.top}px`, left: `${spot.left}px`,
              width: `${spot.width}px`, height: `${spot.height}px`
            })
            Object.assign(this.card.style, {
              top: `${clamp(pos.top, MARGIN, vh - ch - MARGIN)}px`,
              left: `${clamp(pos.left, MARGIN, vw - cw - MARGIN)}px`
            })
          }
        }
      </script>
    </div>
    """
  end
end
