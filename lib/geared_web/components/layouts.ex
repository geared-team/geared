defmodule GearedWeb.Layouts do
  @moduledoc """
  This module holds layouts and related functionality
  used by your application.
  """
  use GearedWeb, :html

  # Embed all files in layouts/* within this module.
  # The default root.html.heex file contains the HTML
  # skeleton of your application, namely HTML headers
  # and other static content.
  embed_templates "layouts/*"

  # The icon of each group in the collapsed sidebar. A group without an
  # entry gets the last icon.
  @group_icons %{
    "outcomes" => "hero-chart-bar-square",
    "people" => "hero-user-group",
    "cost" => "hero-banknotes",
    "tooling" => "hero-wrench-screwdriver",
    "workspace" => "hero-cog-6-tooth"
  }

  @doc """
  Renders your app layout.

  This function is typically invoked from every template,
  and it often contains your application menu, sidebar,
  or similar.

  ## Examples

      <Layouts.app flash={@flash}>
        <h1>Content</h1>
      </Layouts.app>

  """
  attr :flash, :map, required: true, doc: "the map of flash messages"

  attr :current_scope, :map,
    default: nil,
    doc: "the current [scope](https://phoenix.hexdocs.pm/scopes.html)"

  attr :range, :map,
    default: nil,
    doc: "the `GearedWeb.DateRange` of a page with a time window, for the range row"

  attr :current_path, :string,
    default: nil,
    doc: "the path of a page with no range, to mark its group in the navigation"

  slot :inner_block, required: true

  def app(assigns) do
    current = assigns.current_path || (assigns.range && assigns.range.path)
    tail = nav_tail(assigns.current_scope)

    workspace = %{
      id: "workspace",
      label: "Workspace",
      pages: tail,
      current?: List.keymember?(tail, section(current), 1)
    }

    groups =
      for group <- nav_groups(assigns.current_scope, current) ++ [workspace],
          do: Map.put(group, :icon, Map.get(@group_icons, group.id, "hero-squares-2x2"))

    assigns = assign(assigns, current: current, groups: groups)

    ~H"""
    <div class="lg:flex">
      <aside
        :if={@current_scope}
        id="sidebar"
        aria-label="Sidebar"
        phx-hook=".Sidebar"
        data-current={@current}
        data-close={close_drawer()}
        class={[
          "peer fixed inset-y-0 left-0 z-50 flex w-72 max-w-[85vw] flex-col border-r border-border bg-card",
          "max-lg:invisible max-lg:-translate-x-full max-lg:shadow-[24px_0_60px_-24px_rgb(27_16_48/0.35)] max-lg:transition-[translate,visibility] max-lg:duration-200 motion-reduce:transition-none",
          "data-open:visible data-open:translate-x-0 data-open:transition-[translate]",
          "lg:sticky lg:top-0 lg:z-40 lg:h-dvh lg:w-56 lg:shrink-0 lg:bg-card/70 lg:backdrop-blur lg:transition-[width] lg:duration-200 collapsed:w-16"
        ]}
      >
        <div class="flex items-center justify-between gap-2 px-4 pb-3 pt-4 collapsed:justify-center collapsed:px-0">
          <a
            href="/"
            id="home-logo"
            aria-label="Geared"
            class="flex shrink-0 items-center overflow-hidden rounded-md collapsed:w-7"
          >
            <.logo id="sidebar-logo" class="h-7 shrink-0" />
          </a>
          <button
            id="nav-close-button"
            type="button"
            aria-label="Close the menu"
            phx-click={close_drawer()}
            class="grid size-9 place-items-center rounded-lg text-muted-foreground transition hover:bg-muted hover:text-foreground lg:hidden"
          >
            <.icon name="hero-x-mark" class="size-5" />
          </button>
        </div>

        <div id="nav-search-box" phx-update="ignore" class="px-3 pb-3 collapsed:hidden">
          <label for="nav-search" class="sr-only">Find a page</label>
          <div class="relative">
            <.icon
              name="hero-magnifying-glass-micro"
              class="pointer-events-none absolute left-2.5 top-1/2 size-4 -translate-y-1/2 text-muted-foreground"
            />
            <input
              id="nav-search"
              type="search"
              autocomplete="off"
              spellcheck="false"
              placeholder="Find a page"
              aria-controls="nav"
              class="w-full rounded-lg border border-input bg-background py-1.5 pl-8 pr-8 text-sm text-foreground placeholder:text-muted-foreground [&::-webkit-search-cancel-button]:hidden"
            />
            <kbd
              aria-hidden="true"
              class="pointer-events-none absolute right-2 top-1/2 -translate-y-1/2 rounded border border-border px-1.5 font-mono text-[10px] leading-4 text-muted-foreground max-lg:hidden"
            >
              /
            </kbd>
          </div>
        </div>
        <button
          id="nav-search-button"
          type="button"
          data-sidebar-search
          aria-label="Find a page"
          title="Find a page (/)"
          class="mx-auto mb-3 hidden size-10 place-items-center rounded-lg text-muted-foreground transition hover:bg-muted hover:text-foreground collapsed:grid"
        >
          <.icon name="hero-magnifying-glass" class="size-5" />
        </button>

        <nav
          id="nav"
          aria-label="Pages"
          class="min-h-0 flex-1 space-y-4 overflow-y-auto px-3 pb-4 collapsed:space-y-1 collapsed:overflow-visible collapsed:px-0"
        >
          <div id="nav-recent-box" phx-update="ignore" class="collapsed:hidden">
            <div data-recent hidden>
              <h2 class={[heading(), "flex"]}>
                <.icon name="hero-clock-micro" class="size-3.5 shrink-0" /> Recent
              </h2>
              <ul id="nav-recent" class="space-y-0.5"></ul>
            </div>
          </div>
          <p id="nav-empty" class="hidden px-3 text-sm text-muted-foreground">
            No page has this name.
          </p>
          <.nav_section
            :for={group <- @groups}
            id={group.id}
            label={group.label}
            icon={group.icon}
            current={group.current?}
          >
            <ul class="space-y-0.5">
              <li :for={{label, path} <- group.pages} data-nav-label={String.downcase(label)}>
                <.link
                  id={"nav-link-#{slug(label)}"}
                  navigate={path}
                  data-nav-path={path}
                  aria-current={path == @current && "page"}
                  phx-click={close_drawer()}
                  class={nav_link()}
                >
                  {label}
                </.link>
              </li>
            </ul>
          </.nav_section>
        </nav>

        <div class="flex items-center gap-1 border-t border-border p-3 collapsed:flex-col collapsed:px-0">
          <.nav_section
            id="account"
            label="Account"
            icon="hero-user-circle"
            up
            heading={false}
            class="min-w-0 flex-1 collapsed:flex-none"
          >
            <div class="space-y-2 collapsed:p-2">
              <p
                :if={@current_scope && @current_scope.user}
                id="current-user"
                class="truncate px-1 text-xs text-muted-foreground"
              >
                {@current_scope.user.email}
              </p>
              <div class="flex items-center gap-1">
                <.theme_toggle id="theme-toggle" />
                <.link
                  :if={@current_scope && @current_scope.user}
                  id="log-out"
                  href={~p"/users/log-out"}
                  method="delete"
                  class="ml-auto rounded-lg px-2 py-1.5 text-xs font-medium text-muted-foreground transition hover:bg-muted hover:text-foreground"
                >
                  Log out
                </.link>
              </div>
            </div>
          </.nav_section>
          <button
            id="nav-collapse"
            type="button"
            data-sidebar-toggle
            aria-label="Collapse the sidebar"
            title="Collapse the sidebar"
            class="grid size-8 shrink-0 place-items-center self-end rounded-lg text-muted-foreground transition hover:bg-muted hover:text-foreground max-lg:hidden collapsed:hidden"
          >
            <.icon name="hero-chevron-double-left-micro" class="size-4" />
          </button>
          <button
            id="nav-expand"
            type="button"
            data-sidebar-toggle
            aria-label="Expand the sidebar"
            title="Expand the sidebar"
            class="hidden size-10 place-items-center rounded-lg text-muted-foreground transition hover:bg-muted hover:text-foreground collapsed:grid"
          >
            <.icon name="hero-chevron-double-right-micro" class="size-4" />
          </button>
        </div>
      </aside>
      <div
        id="sidebar-backdrop"
        aria-hidden="true"
        phx-click={close_drawer()}
        class="fixed inset-0 z-40 hidden bg-foreground/30 backdrop-blur-[2px] max-lg:peer-data-open:block"
      >
      </div>

      <div id="page" class="min-w-0 flex-1">
        <header id="top" class="sticky top-0 z-30 bg-background/80 backdrop-blur">
          <div class="flex items-center gap-2 border-b border-border px-4 py-2 lg:hidden">
            <button
              :if={@current_scope}
              id="nav-menu-button"
              type="button"
              aria-label="Open the menu"
              aria-controls="sidebar"
              aria-expanded="false"
              phx-click={open_drawer()}
              class="-ml-2 grid size-10 place-items-center rounded-lg text-muted-foreground transition hover:bg-muted hover:text-foreground"
            >
              <.icon name="hero-bars-3" class="size-5" />
            </button>
            <a href="/" aria-label="Geared" class="flex items-center">
              <.logo id="top-logo" class="h-6" />
            </a>
          </div>
          <.range_row :if={@range} range={@range} />
        </header>

        <main class="px-4 py-8 sm:px-6 lg:px-8">
          <div class="mx-auto max-w-7xl space-y-6">
            {render_slot(@inner_block)}
          </div>
        </main>
      </div>
    </div>

    <.flash_group flash={@flash} />
    <script :type={Phoenix.LiveView.ColocatedHook} name=".Sidebar">
      // The sidebar of GearedWeb.Layouts: the collapsed state and the recent
      // pages of this browser, the page search, and the keys of the drawer.
      const STATE = "geared:sidebar"
      const RECENT = "geared:recent"
      const KEEP = 6
      const SHOW = 3
      const root = document.documentElement
      const store = {
        get(key) { try { return localStorage.getItem(key) } catch (_) { return null } },
        set(key, value) {
          try { value == null ? localStorage.removeItem(key) : localStorage.setItem(key, value) } catch (_) {}
        },
      }
      const typing = (el) => el.closest?.("input, textarea, select, [contenteditable]")
      let sheet = null

      export default {
        mounted() {
          this.search = this.el.querySelector("#nav-search")
          this.onClick = (e) => {
            if (e.target.closest("[data-sidebar-toggle]")) this.collapse(!this.collapsed())
            if (e.target.closest("[data-sidebar-search]")) { this.collapse(false, false); this.search.focus() }
          }
          this.onInput = (e) => e.target === this.search && this.filter(this.search.value)
          this.onSearchKey = (e) => {
            if (e.target !== this.search) return
            if (e.key === "Escape" && this.search.value) {
              e.stopPropagation()
              this.search.value = ""
              this.filter("")
            } else if (e.key === "Enter" || e.key === "ArrowDown") {
              const first = this.matches()[0]
              if (!first) return
              e.preventDefault()
              e.key === "Enter" ? first.click() : first.focus()
            }
          }
          this.onKey = (e) => {
            if (e.defaultPrevented) return
            if (e.key === "Escape" && this.el.hasAttribute("data-open")) {
              this.js().exec(this.el.dataset.close)
            } else if (e.key === "/" && !e.metaKey && !e.ctrlKey && !e.altKey && !typing(e.target)) {
              if (getComputedStyle(this.el).visibility === "hidden") return
              e.preventDefault()
              this.collapse(false, false)
              this.search.focus()
            }
          }
          this.el.addEventListener("click", this.onClick)
          this.el.addEventListener("input", this.onInput)
          this.el.addEventListener("keydown", this.onSearchKey)
          window.addEventListener("keydown", this.onKey)
          // A drawer that is open when the screen gets wide closes, so the
          // page does not stay inert.
          this.wide = matchMedia("(width >= 64rem)")
          this.onWide = (e) => e.matches && this.el.hasAttribute("data-open") && this.js().exec(this.el.dataset.close)
          this.wide.addEventListener("change", this.onWide)
          this.recent()
        },
        updated() { this.recent() },
        destroyed() {
          window.removeEventListener("keydown", this.onKey)
          this.wide.removeEventListener("change", this.onWide)
          this.filter("")
        },
        // The expand button shows only in the collapsed sidebar (app.css).
        collapsed() { return this.el.querySelector("#nav-expand").offsetParent !== null },
        // Only the collapse and expand buttons keep the choice. The search
        // opens the sidebar for this page.
        collapse(collapsed, remember = true) {
          if (collapsed === this.collapsed()) return
          const moveFocus = document.activeElement?.closest("[data-sidebar-toggle]")
          const state = collapsed ? "collapsed" : "expanded"
          root.setAttribute("data-sidebar", state)
          if (remember) store.set(STATE, state)
          if (moveFocus) this.el.querySelector(collapsed ? "#nav-expand" : "#nav-collapse").focus()
        },
        link(path) {
          return this.el.querySelector(`#nav section a[data-nav-path="${CSS.escape(path)}"]`)
        },
        // Each page of the navigation that the viewer opens goes first in the
        // list. A page that is not in the navigation of this viewer, such as
        // a drill page or a page of another role, does not show.
        recent() {
          const current = this.el.dataset.current
          let paths
          try { paths = JSON.parse(store.get(RECENT) || "[]") } catch (_) { paths = [] }
          if (!Array.isArray(paths)) paths = []
          if (current && this.link(current)) {
            paths = [current, ...paths.filter((p) => p !== current)].slice(0, KEEP)
            store.set(RECENT, JSON.stringify(paths))
          }
          const links = paths.filter((p) => p !== current).map((p) => this.link(p)).filter(Boolean).slice(0, SHOW)
          const list = this.el.querySelector("#nav-recent")
          list.replaceChildren(...links.map((a) => {
            const copy = a.cloneNode(true)
            copy.id = a.id.replace("nav-link-", "nav-recent-link-")
            copy.removeAttribute("aria-current")
            const li = document.createElement("li")
            li.append(copy)
            return li
          }))
          this.el.querySelector("[data-recent]").hidden = links.length === 0
        },
        matches() {
          return [...this.el.querySelectorAll("li[data-nav-label] a")].filter((a) => a.offsetParent !== null)
        },
        // The search hides the pages whose name does not have the text, with
        // a style sheet. The server can render the list again at any time,
        // and the sheet still applies to the new elements.
        filter(text) {
          const q = text.trim().toLowerCase().replace(/["\\]/g, "")
          if (!sheet) {
            sheet = new CSSStyleSheet()
            document.adoptedStyleSheets = [...document.adoptedStyleSheets, sheet]
          }
          const has = `li[data-nav-label*="${q}"]`
          sheet.replaceSync(q === "" ? "" : `
            #sidebar li[data-nav-label]:not([data-nav-label*="${q}"]) { display: none }
            #sidebar section[data-nav-group]:has(li[data-nav-label]):not(:has(${has})) { display: none }
            #nav-recent-box { display: none }
            #sidebar:not(:has(${has})) #nav-empty { display: block }
          `)
        },
      }
    </script>
    """
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :icon, :string, required: true
  attr :current, :boolean, default: false
  attr :up, :boolean, default: false, doc: "opens the flyout of the collapsed sidebar upward"
  attr :heading, :boolean, default: true, doc: "shows the heading in the open sidebar"
  attr :class, :any, default: nil
  slot :inner_block, required: true

  # A group of the sidebar. In the collapsed sidebar, only the icon shows,
  # and the group opens beside it on hover or when a link has the focus.
  defp nav_section(assigns) do
    ~H"""
    <section id={"nav-#{@id}"} data-nav-group class={["group/nav relative", @class]}>
      <h2
        id={"nav-#{@id}-heading"}
        tabindex="-1"
        aria-current={@current && "true"}
        class={[
          heading(),
          if(@heading, do: "flex", else: "hidden collapsed:flex"),
          "collapsed:mx-auto collapsed:size-10 collapsed:justify-center collapsed:rounded-lg collapsed:p-0 collapsed:text-muted-foreground collapsed:group-hover/nav:bg-muted collapsed:group-hover/nav:text-foreground collapsed:group-focus-within/nav:bg-muted",
          @current &&
            "text-foreground collapsed:bg-muted collapsed:text-foreground collapsed:shadow-[inset_2px_0_0_var(--primary)]"
        ]}
      >
        <.icon name={@icon} class="size-3.5 shrink-0 collapsed:size-5" />
        <span class="collapsed:sr-only">{@label}</span>
      </h2>
      <div class={[
        "collapsed:pointer-events-none collapsed:absolute collapsed:left-full collapsed:z-50 collapsed:pl-2 collapsed:opacity-0 collapsed:transition-opacity",
        "collapsed:group-hover/nav:pointer-events-auto collapsed:group-hover/nav:opacity-100 collapsed:group-focus-within/nav:pointer-events-auto collapsed:group-focus-within/nav:opacity-100",
        if(@up, do: "collapsed:bottom-0", else: "collapsed:top-0")
      ]}>
        <div class="collapsed:w-56 collapsed:rounded-xl collapsed:border collapsed:border-border collapsed:bg-card collapsed:p-1 collapsed:shadow-[0_24px_60px_-24px_rgb(27_16_48/0.35)] dark:collapsed:shadow-[0_24px_60px_-20px_rgb(0_0_0/0.7)]">
          <p aria-hidden="true" class={[heading(), "hidden pt-1.5 collapsed:flex"]}>{@label}</p>
          {render_slot(@inner_block)}
        </div>
      </div>
    </section>
    """
  end

  attr :id, :string, required: true
  attr :class, :string, default: "h-7"

  defp logo(assigns) do
    ~H"""
    <svg class={[@class, "w-auto"]} aria-hidden="true" viewBox="0 0 256.0 64">
      <defs>
        <clipPath id={"#{@id}-c"}>
          <circle cx="32" cy="32" r="30" />
        </clipPath>
        <mask id={"#{@id}-m"} maskUnits="userSpaceOnUse" x="0" y="0" width="64" height="64">
          <rect width="64" height="64" fill="#fff" />
          <path
            d="M65.00 39.00L48.00 39.00L48.00 25.00L32.00 25.00L32.00 39.00L16.00 39.00L16.00 25.00L-1.00 25.00"
            fill="none"
            stroke="#000"
            stroke-width="2.2"
          />
        </mask>
      </defs>
      <g clip-path={"url(##{@id}-c)"} mask={"url(##{@id}-m)"}>
        <path
          d="M65.00 39.00L48.00 39.00L48.00 25.00L32.00 25.00L32.00 39.00L16.00 39.00L16.00 25.00L-1.00 25.00L-1.00 -1.00L65.00 -1.00Z"
          class="fill-mark-lime"
        />
        <path
          d="M65.00 39.00L48.00 39.00L48.00 25.00L32.00 25.00L32.00 39.00L16.00 39.00L16.00 25.00L-1.00 25.00L-1.00 65.00L65.00 65.00Z"
          class="fill-mark-ink"
        />
      </g>
      <path
        transform="translate(79.04 47) scale(0.04348)"
        d="M68 -176V-514Q68 -690 244 -690H526L604 -630V-533H253Q242 -533 242 -522V-168Q242 -157 253 -157H450V-273H337V-430H624V0H244Q68 0 68 -176ZM790.0 0V-690H1273.0V-533H964.0V-430H1243.0V-273H964.0V-157H1273.0V0ZM1370.0 -32 1565.0 -690H1825.0L2020.0 -32L1999.0 0H1853.0L1819.0 -123H1571.0L1537.0 0H1391.0ZM1617.0 -280H1773.0L1701.0 -533H1689.0ZM2145.0 0V-690H2485.0Q2661.0 -690 2661.0 -514V-398Q2661.0 -276 2577.0 -238L2681.0 -35L2661.0 0H2511.0L2397.0 -223H2319.0V0ZM2319.0 -380H2476.0Q2487.0 -380 2487.0 -391V-522Q2487.0 -533 2476.0 -533H2319.0ZM2827.0 0V-690H3310.0V-533H3001.0V-430H3280.0V-273H3001.0V-157H3310.0V0ZM3468.0 0V-690H3726.0Q4024.0 -690 4024.0 -392V-298Q4024.0 0 3726.0 0ZM3642.0 -157H3736.0Q3850.0 -157 3850.0 -272V-418Q3850.0 -533 3736.0 -533H3642.0Z"
        class="fill-foreground"
      />
    </svg>
    """
  end

  # The time window of the page, above the page content: the presets, the
  # calendar and the days of the window. It stays in view on scroll.
  attr :range, :map, required: true

  defp range_row(assigns) do
    ~H"""
    <div id="range-row" class="@container border-b border-border/70">
      <div class="mx-auto flex max-w-7xl items-center justify-between gap-4 px-4 py-2 sm:px-6 lg:px-8">
        <div class="flex min-w-0 items-center gap-1 max-md:overflow-x-auto max-md:[scrollbar-width:none]">
          <.pill
            :for={{key, label, _} <- GearedWeb.DateRange.presets()}
            id={"range-#{key}"}
            active={key == @range.key}
            patch={GearedWeb.DateRange.preset_path(@range, key)}
          >
            <span class="whitespace-nowrap">{label}</span>
          </.pill>
          <span class="mx-1 h-5 w-px shrink-0 bg-border max-md:hidden" aria-hidden="true"></span>
          <.date_range range={@range} />
        </div>
        <div class="flex shrink-0 items-center gap-1 text-xs text-muted-foreground">
          <p id="range-dates" class="hidden @5xl:block">
            <span class="font-medium text-foreground">{GearedWeb.DateRange.label(@range)}</span>
            <span class="hidden @6xl:inline">· {Geared.Analytics.timezone()}</span>
            <span :if={@range.data_until && @range.data_until.at}>·</span>
          </p>
          <p
            :if={@range.data_until && @range.data_until.at}
            class={[!@range.data_until.late && "@max-4xl:hidden"]}
          >
            <GearedWeb.Freshness.events_line data={@range.data_until} />
          </p>
        </div>
      </div>
    </div>
    """
  end

  @doc """
  The page before the socket connects and the page loads its data. When
  the URL names a team without data (`unknown_teams` of `GearedWeb.Access`),
  the page says so and links to the teams with data.
  """
  attr :flash, :map, required: true
  attr :current_scope, :map, default: nil

  def loading(assigns) do
    assigns =
      assign(assigns,
        range: assigns[:range],
        unknown: assigns[:unknown_teams] || [],
        known: assigns[:known_teams] || []
      )

    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} range={@range}>
      <div
        :if={@unknown != []}
        id="unknown-team"
        class="mx-auto max-w-xl rounded-2xl border border-warning/40 bg-warning/10 p-5 text-sm"
      >
        <p class="font-medium">
          <.icon name="hero-exclamation-triangle" class="mr-1 size-4 text-warning" />
          Geared has no data for the {if length(@unknown) == 1, do: "team", else: "teams"} {Enum.map_join(
            @unknown,
            ", ",
            &"\"#{&1}\""
          )}.
        </p>
        <p class="mt-2 text-muted-foreground">
          Make sure that the name is correct. A team shows here after its first session.
        </p>
        <p :if={@range} class="mt-3 flex flex-wrap items-center gap-2">
          <.link
            id="unknown-team-all"
            patch={GearedWeb.Table.with_query(@range, team: nil, page: nil)}
            class="font-medium text-accent-ink hover:underline"
          >
            Show all teams
          </.link>
          <span :if={@known != []} class="text-muted-foreground">or select a team:</span>
          <.link
            :for={team <- @known}
            patch={GearedWeb.Table.with_query(@range, team: team, page: nil)}
            class="rounded-lg border border-input bg-card px-2 py-0.5 hover:bg-muted"
          >
            {team}
          </.link>
        </p>
      </div>
      <div :if={@unknown == []} id="loading" class="py-24 text-center text-sm text-muted-foreground">
        Loading the data...
      </div>
    </Layouts.app>
    """
  end

  @doc """
  Shows the flash group with standard titles and content.

  ## Examples

      <.flash_group flash={@flash} />
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :id, :string, default: "flash-group", doc: "the optional id of flash container"

  def flash_group(assigns) do
    ~H"""
    <div id={@id} aria-live="polite">
      <.flash kind={:info} flash={@flash} />
      <.flash kind={:error} flash={@flash} />

      <.flash
        id="client-error"
        kind={:error}
        title="We can't find the internet"
        phx-disconnected={
          show(".phx-client-error #client-error")
          |> JS.remove_attribute("hidden", to: ".phx-client-error #client-error")
        }
        phx-connected={hide("#client-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        Attempting to reconnect
        <.icon name="hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
      </.flash>

      <.flash
        id="server-error"
        kind={:error}
        title="Something went wrong!"
        phx-disconnected={
          show(".phx-server-error #server-error")
          |> JS.remove_attribute("hidden", to: ".phx-server-error #server-error")
        }
        phx-connected={hide("#server-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        Attempting to reconnect
        <.icon name="hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
      </.flash>
    </div>
    """
  end

  @doc """
  Provides dark vs light theme toggle based on themes defined in app.css.

  See <head> in root.html.heex which applies the theme before page load.
  """
  attr :id, :string, default: nil
  attr :class, :string, default: nil

  def theme_toggle(assigns) do
    ~H"""
    <div
      id={@id}
      class={[
        "relative flex flex-row items-center rounded-lg border border-input bg-card p-0.5",
        @class
      ]}
    >
      <div class="absolute left-0.5 h-[calc(100%-4px)] w-[calc(33.33%-1px)] rounded-md bg-muted transition-[left] [[data-theme=light]_&]:left-1/3 [[data-theme=dark]_&]:left-2/3 [[data-theme-source=system]_&]:!left-0.5" />
      <button
        :for={
          {theme, icon} <- [
            {"system", "hero-computer-desktop-micro"},
            {"light", "hero-sun-micro"},
            {"dark", "hero-moon-micro"}
          ]
        }
        class="relative flex w-1/3 cursor-pointer p-1.5 text-muted-foreground hover:text-foreground"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme={theme}
        aria-label={"#{theme} theme"}
      >
        <.icon name={icon} class="size-4" />
      </button>
    </div>
    """
  end

  # The pages, grouped by the question that they answer. The drivers page
  # is for admins and leads (`GearedWeb.UserAuth`). Drill pages, such as a
  # person, a session, the waste sessions and the labels, have no entry.
  defp nav_groups(scope, current) do
    drivers = if lead?(scope), do: [{"Drivers", "/drivers"}], else: []

    [
      {"outcomes", "Outcomes",
       [
         {"Overview", "/"},
         {"Delivery", "/delivery"},
         {"Outcomes", "/outcomes"},
         {"Changes", "/changes"},
         {"Review", "/review"}
       ]},
      {"people", "People",
       [{"People", "/people"}, {"Attention", "/attention"}, {"Skills", "/skills"}]},
      {"cost", "Cost", [{"Usage", "/usage"}, {"Context", "/context"}]},
      {"tooling", "Tooling",
       [
         {"Permissions", "/permissions"},
         {"Configs", "/configs"},
         {"MCP", "/mcp"},
         {"Health", "/health"}
       ] ++
         drivers}
    ]
    |> Enum.map(fn {id, label, pages} ->
      %{id: id, label: label, pages: pages, current?: List.keymember?(pages, section(current), 1)}
    end)
  end

  # The settings and admin pages are for admins (`GearedWeb.UserAuth`).
  defp nav_tail(scope) do
    admin = if admin?(scope), do: [{"Settings", "/settings"}, {"Admin", "/admin"}], else: []
    [{"Setup", "/setup"} | admin]
  end

  # The first segment of the path: a drill page, such as `/people/ana`,
  # marks the group of the page above it.
  defp section(nil), do: nil
  defp section(path), do: "/" <> (path |> String.split("/", trim: true) |> List.first(""))

  defp slug(label), do: String.downcase(label)

  # The drawer of the sidebar below the lg breakpoint. While it is open,
  # the page is inert, so the focus stays in the drawer. The focus goes
  # back to the menu button when it closes.
  defp open_drawer do
    JS.set_attribute({"data-open", ""}, to: "#sidebar")
    |> JS.set_attribute({"role", "dialog"}, to: "#sidebar")
    |> JS.set_attribute({"aria-modal", "true"}, to: "#sidebar")
    |> JS.set_attribute({"aria-expanded", "true"}, to: "#nav-menu-button")
    |> JS.set_attribute({"inert", ""}, to: "#page")
    |> JS.push_focus()
    |> JS.focus(to: "#nav-close-button")
  end

  defp close_drawer do
    JS.remove_attribute("data-open", to: "#sidebar")
    |> JS.remove_attribute("role", to: "#sidebar")
    |> JS.remove_attribute("aria-modal", to: "#sidebar")
    |> JS.set_attribute({"aria-expanded", "false"}, to: "#nav-menu-button")
    |> JS.remove_attribute("inert", to: "#page")
    |> JS.pop_focus()
  end

  defp heading,
    do:
      "items-center gap-2 px-3 pb-1 text-[11px] font-semibold uppercase tracking-[0.1em] text-muted-foreground outline-none"

  defp nav_link,
    do: [
      "relative block rounded-lg py-1.5 pl-8 pr-3 text-sm text-muted-foreground transition hover:bg-muted hover:text-foreground collapsed:pl-3",
      "aria-[current=page]:bg-muted aria-[current=page]:font-medium aria-[current=page]:text-foreground",
      "aria-[current=page]:before:absolute aria-[current=page]:before:inset-y-1.5 aria-[current=page]:before:left-0 aria-[current=page]:before:w-0.5 aria-[current=page]:before:rounded-full aria-[current=page]:before:bg-primary"
    ]

  defp lead?(%{role: role}), do: role in ["admin", "lead"]
  defp lead?(_scope), do: false

  defp admin?(%{role: role}), do: role == "admin"
  defp admin?(_scope), do: false
end
