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

  # The pages without a group, above the groups, each with its icon for the
  # collapsed sidebar.
  attr :active, :atom, required: true

  def settings_tabs(assigns) do
    ~H"""
    <nav id="settings-tabs" aria-label="Settings">
      <.pill_group>
        <.link
          :for={
            {key, label, path} <- [
              {:general, "Instance", ~p"/settings/instance"},
              {:settings, "Budgets and retention", ~p"/settings"},
              {:integrations, "Integrations", ~p"/settings/integrations"},
              {:system, "System health", ~p"/settings/system"},
              {:audit, "Audit log", ~p"/settings/audit"}
            ]
          }
          :if={key != :system or is_nil(Geared.Tenant.id())}
          navigate={path}
          aria-current={@active == key && "page"}
          class={pill_class()}
        >{label}</.link>
      </.pill_group>
    </nav>
    """
  end

  @nav_top [{"Home", "/", "hero-home"}, {"Delivery", "/delivery", "hero-rocket-launch"}]

  # The icon of each group in the collapsed sidebar. A group without an
  # entry gets the last icon.
  @group_icons %{
    "people" => "hero-user-group",
    "cost" => "hero-banknotes",
    "improve" => "hero-wrench-screwdriver",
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

  attr :query, :map,
    default: nil,
    doc:
      "the URL query of a page with no range row, whose page filters the menu keeps (`GearedWeb.Filters.nav_path/2`)"

  attr :ignored_teams, :list,
    default: nil,
    doc: "the teams of the URL that a page with no range does not apply (`GearedWeb.Access`)"

  slot :inner_block, required: true

  def app(assigns) do
    current = assigns.current_path || (assigns.range && assigns.range.path)
    groups = nav_groups(assigns.current_scope)
    leaves = nav_paths(assigns.current_scope)

    {leaf, drill} = nav_place(current, leaves)

    groups =
      for group <- groups do
        Map.merge(group, %{
          icon: Map.get(@group_icons, group.id, "hero-squares-2x2"),
          current?: List.keymember?(group.pages, leaf, 1)
        })
      end

    assigns =
      assign(assigns,
        current: current,
        leaf: leaf,
        drill: drill,
        top: @nav_top,
        groups: groups,
        query: (assigns.range && assigns.range.query) || assigns.query || %{},
        ignored_teams: assigns.ignored_teams || (assigns.range && assigns.range.ignored_teams)
      )

    ~H"""
    <div class="lg:flex">
      <aside
        :if={@current_scope}
        id="sidebar"
        aria-label="Sidebar"
        phx-hook=".Sidebar"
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
            href={Filters.nav_path("/", @query)}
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
              class="pointer-events-none absolute right-2 top-1/2 -translate-y-1/2 rounded border border-border px-1.5 font-mono text-xs leading-4 text-muted-foreground max-lg:hidden"
            >
              /
            </kbd>
          </div>
        </div>
        <button
          id="nav-search-button"
          type="button"
          data-sidebar-expand="#nav-search"
          aria-label="Find a page"
          class="group/toggle relative mx-auto mb-3 hidden size-10 place-items-center rounded-lg text-muted-foreground transition hover:bg-muted hover:text-foreground collapsed:grid"
        >
          <.icon name="hero-magnifying-glass" class="size-5" />
          <.rail_tip>Find a page (/)</.rail_tip>
        </button>

        <nav
          id="nav"
          aria-label="Pages"
          class="min-h-0 flex-1 overflow-y-auto px-3 pb-4 collapsed:overflow-visible collapsed:px-0"
        >
          <p id="nav-empty" class="hidden px-3 text-sm text-muted-foreground">
            No page has this name.
          </p>
          <style id="nav-closed-rules">
            <%= raw(closed_rules(@groups)) %>
          </style>
          <ul id="nav-top" class="mb-1 space-y-1">
            <li :for={{label, path, icon} <- @top} data-nav-label={String.downcase(label)}>
              <.link
                id={"nav-link-#{slug(label)}"}
                navigate={Filters.nav_path(path, @query)}
                aria-current={path == @current && "page"}
                phx-click={close_drawer()}
                class={[
                  branch_row(),
                  "group/toggle relative rounded-lg text-muted-foreground transition hover:bg-muted hover:text-foreground aria-[current=page]:bg-accent-ink/10 aria-[current=page]:text-accent-ink",
                  "collapsed:mx-auto collapsed:size-10 collapsed:justify-center collapsed:p-0 collapsed:aria-[current=page]:shadow-[inset_2px_0_0_var(--primary)]"
                ]}
              >
                <.icon name={icon} class="size-4 shrink-0 collapsed:size-5" />
                <span class="min-w-0 flex-1 truncate collapsed:sr-only">{label}</span>
                <.rail_tip>{label}</.rail_tip>
              </.link>
            </li>
          </ul>
          <ul id="nav-tree" class="space-y-1">
            <li
              :for={group <- @groups}
              id={"nav-#{group.id}"}
              data-nav-branch
              data-current={group.current?}
            >
              <button
                id={"nav-#{group.id}-toggle"}
                type="button"
                data-nav-toggle={group.id}
                aria-expanded="true"
                aria-controls={"nav-#{group.id}-pages"}
                aria-current={group.current? && "true"}
                phx-mounted={JS.ignore_attributes(["aria-expanded"])}
                class={[
                  branch_row(),
                  "group/toggle relative w-full rounded-lg text-muted-foreground transition hover:bg-muted hover:text-foreground aria-[current=true]:text-foreground",
                  "collapsed:mx-auto collapsed:size-10 collapsed:justify-center collapsed:p-0 collapsed:aria-[current=true]:bg-accent-ink/10 collapsed:aria-[current=true]:text-accent-ink",
                  group.current? && "cursor-default hover:bg-transparent collapsed:cursor-pointer"
                ]}
              >
                <.icon name={group.icon} class="size-4 shrink-0 collapsed:size-5" />
                <span class="min-w-0 flex-1 truncate text-left collapsed:sr-only">{group.label}</span>
                <span
                  data-nav-chevron
                  aria-hidden="true"
                  class={["grid place-items-center collapsed:hidden", group.current? && "opacity-40"]}
                >
                  <.icon name="hero-chevron-down-micro" class="size-4" />
                </span>
                <.rail_tip>{group.label}</.rail_tip>
              </button>
              <ul id={"nav-#{group.id}-pages"} data-nav-pages class={[leaves(), "collapsed:hidden"]}>
                <li
                  :for={{label, path, key} <- group.pages}
                  data-nav-label={String.downcase(label)}
                  class="group/leaf"
                >
                  <.link
                    id={"nav-link-#{slug(key)}"}
                    navigate={Filters.nav_path(path, @query)}
                    aria-current={path == @current && "page"}
                    phx-click={close_drawer()}
                    class={nav_link()}
                  >
                    <span class="block truncate">{label}</span>
                  </.link>
                  <ul :if={@drill && path == @leaf} id="nav-drill-pages" class={leaves()}>
                    <li>
                      <.link
                        id="nav-drill"
                        navigate={Filters.nav_path(@current, @query)}
                        aria-current="page"
                        title={@drill}
                        phx-click={close_drawer()}
                        class={nav_link()}
                      >
                        <span class="block truncate">{@drill}</span>
                      </.link>
                    </li>
                  </ul>
                </li>
              </ul>
            </li>
          </ul>
        </nav>

        <div class="flex items-center gap-1 border-t border-border p-3 collapsed:flex-col collapsed:px-0">
          <div id="sidebar-account" class="min-w-0 flex-1 space-y-2 collapsed:hidden">
            <div
              :if={name = Map.get(@current_scope, :organization_name) || Geared.Instance.name()}
              class="truncate px-1 text-xs font-semibold"
            >
              {name}
            </div>
            <.link
              :if={@current_scope.user}
              id="current-user"
              navigate={~p"/account"}
              title="Your account and tokens"
              class="block truncate rounded-lg px-1 py-0.5 text-xs text-muted-foreground transition hover:bg-muted hover:text-foreground"
            >
              {@current_scope.user.email}
            </.link>
            <div class="flex items-center gap-1">
              <.theme_toggle id="theme-toggle" />
              <.link
                :if={@current_scope.user}
                id="log-out"
                href={~p"/users/log-out"}
                method="delete"
                class="ml-auto rounded-lg px-2 py-1.5 text-xs font-medium text-muted-foreground transition hover:bg-muted hover:text-foreground"
              >
                Log out
              </.link>
            </div>
          </div>
          <.link
            :if={Geared.Tenant.id() != :demo}
            id="nav-account-button"
            navigate={~p"/account"}
            aria-label="Account"
            class="group/toggle relative hidden size-10 place-items-center rounded-lg text-muted-foreground transition hover:bg-muted hover:text-foreground collapsed:grid"
          >
            <.icon name="hero-user-circle" class="size-5" />
            <.rail_tip>Account</.rail_tip>
          </.link>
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
            class="group/toggle relative hidden size-10 place-items-center rounded-lg text-muted-foreground transition hover:bg-muted hover:text-foreground collapsed:grid"
          >
            <.icon name="hero-chevron-double-right-micro" class="size-4" />
            <.rail_tip>Expand the sidebar</.rail_tip>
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
          <div class="mobile-nav flex items-center gap-2 border-b border-border px-4 py-2 lg:hidden">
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
            <a href={Filters.nav_path("/", @query)} aria-label="Geared" class="flex items-center">
              <.logo id="top-logo" class="h-6" />
            </a>
          </div>
          <.range_row :if={@range} range={@range} />
        </header>

        <main
          data-chart-events={
            @current_scope && @current_scope.user &&
              Application.get_env(:geared, :posthog_token) != nil
          }
          class="px-4 py-5 sm:px-6 lg:px-8 lg:py-6"
        >
          <div class="mx-auto max-w-7xl space-y-5">
            <div
              :if={Geared.Tenant.id() == :demo}
              id="demo-banner"
              class="flex items-center justify-between gap-3 rounded-lg bg-muted px-4 py-2 text-sm font-medium text-accent-ink"
            >
              <span>Viewing sample data</span>
              <.link
                id="exit-demo"
                href="/setup/demo"
                method="delete"
                class="rounded-md px-2 py-1 underline underline-offset-4"
              >Exit demo</.link>
            </div>
            <p
              :if={@ignored_teams}
              id="teams-off"
              class="flex items-center gap-1.5 text-sm text-muted-foreground"
            >
              <.icon name="hero-information-circle-micro" class="size-4 shrink-0" />
              <span>
                Teams are off. This page shows the whole org.
                <.link
                  :if={admin?(@current_scope)}
                  id="teams-off-admin"
                  navigate="/admin#data-teams"
                  class="font-medium text-accent-ink hover:underline"
                >
                  Create teams on the Admin page.
                </.link>
              </span>
            </p>
            <.login_email_notice :if={
              @current in ["/", "/setup", "/admin"] && @current_scope && @current_scope.user &&
                admin?(@current_scope)
            } />
            {render_slot(@inner_block)}
          </div>
        </main>
      </div>
    </div>

    <.flash_group flash={@flash} />
    <script :type={Phoenix.LiveView.ColocatedHook} name=".Sidebar">
      // The sidebar of GearedWeb.Layouts: the collapsed state and the closed
      // branches of this browser, the page search, and the keys of the drawer.
      const STATE = "geared:sidebar"
      const TREE = "geared:tree"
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
            const branch = e.target.closest("[data-nav-toggle]")
            const expand = e.target.closest("[data-sidebar-expand]")
            if (branch) this.branch(branch)
            if (e.target.closest("[data-sidebar-toggle]")) this.collapse(!this.collapsed())
            if (expand) { this.peek(); this.el.querySelector(expand.dataset.sidebarExpand)?.focus() }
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
              this.peek()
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
          // Without a choice, the sidebar collapses below this width.
          this.xl = matchMedia("(width >= 80rem)")
          this.onXl = () => this.sync()
          this.xl.addEventListener("change", this.onXl)
          this.sync()
        },
        updated() { this.sync() },
        destroyed() {
          window.removeEventListener("keydown", this.onKey)
          this.wide.removeEventListener("change", this.onWide)
          this.xl.removeEventListener("change", this.onXl)
          this.filter("")
          if (this.peeked) this.unpeek()
        },
        // The expand button shows only in the collapsed sidebar (app.css).
        collapsed() { return this.el.querySelector("#nav-expand").offsetParent !== null },
        // Only the collapse and expand buttons keep the choice.
        collapse(collapsed, remember = true) {
          if (remember) this.peeked = null
          if (collapsed === this.collapsed()) return
          const moveFocus = document.activeElement?.closest("[data-sidebar-toggle]")
          const state = collapsed ? "collapsed" : "expanded"
          root.setAttribute("data-sidebar", state)
          if (remember) store.set(STATE, state)
          if (moveFocus) this.el.querySelector(collapsed ? "#nav-expand" : "#nav-collapse").focus()
          this.sync()
        },
        // An icon of the collapsed sidebar opens it until the viewer opens
        // another page. Then the sidebar is as it was before.
        peek() {
          if (!this.collapsed()) return
          this.peeked = { before: root.getAttribute("data-sidebar") }
          this.collapse(false, false)
        },
        unpeek() {
          const { before } = this.peeked
          this.peeked = null
          before == null ? root.removeAttribute("data-sidebar") : root.setAttribute("data-sidebar", before)
        },
        // A branch opens or closes in place, and the browser keeps the
        // choice. The branch of the current page is always open. In the
        // collapsed sidebar, a group icon opens the sidebar and the branch.
        branch(button) {
          const id = button.dataset.navToggle
          if (this.collapsed()) {
            this.peek()
            this.open(id, true)
          } else if (!button.closest("[data-nav-branch]").hasAttribute("data-current")) {
            this.open(id, this.closed().has(id))
          }
        },
        // The closed branches are in an attribute of the root, which the head
        // script of root.html.heex sets before the first paint. A style of
        // the layout hides the list of each closed branch.
        closed() {
          return new Set((root.getAttribute("data-nav-closed") || "").split(" ").filter(Boolean))
        },
        open(id, open) {
          const closed = this.closed()
          open ? closed.delete(id) : closed.add(id)
          const value = [...closed].join(" ")
          value ? root.setAttribute("data-nav-closed", value) : root.removeAttribute("data-nav-closed")
          store.set(TREE, value || null)
          this.sync()
        },
        // aria-expanded says if the pages of a branch show. The closed
        // branches, the search and the collapsed sidebar hide them with styles.
        sync() {
          for (const button of this.el.querySelectorAll("[data-nav-toggle]")) {
            const list = document.getElementById(button.getAttribute("aria-controls"))
            button.setAttribute("aria-expanded", String(!!list && getComputedStyle(list).display !== "none"))
          }
        },
        matches() {
          return [...this.el.querySelectorAll("li[data-nav-label] > a")].filter((a) => a.offsetParent !== null)
        },
        // The search hides the pages whose name does not have the text, and
        // the branches without such a page. It opens the other branches. It
        // uses a style sheet, so the server can render the list again at any
        // time, and the remembered branches show again when the text clears.
        filter(text) {
          const q = text.trim().toLowerCase().replace(/["\\]/g, "")
          if (!sheet) {
            sheet = new CSSStyleSheet()
            document.adoptedStyleSheets = [...document.adoptedStyleSheets, sheet]
          }
          const has = `li[data-nav-label*="${q}"]`
          sheet.replaceSync(q === "" ? "" : `
            #sidebar li[data-nav-label]:not([data-nav-label*="${q}"]) { display: none }
            #sidebar [data-nav-branch]:not(:has(${has})) { display: none }
            #sidebar [data-nav-branch] { --nav-pages: block !important; --nav-chevron: 0deg !important }
            #sidebar:not(:has(${has})) #nav-empty { display: block }
          `)
          this.sync()
        },
      }
    </script>
    """
  end

  slot :inner_block, required: true

  # The name of an icon of the collapsed sidebar, beside the icon, on hover
  # and on keyboard focus. The button around it has the group/toggle class.
  defp rail_tip(assigns) do
    ~H"""
    <span
      aria-hidden="true"
      class="pointer-events-none absolute left-full top-1/2 z-50 ml-3 hidden -translate-y-1/2 whitespace-nowrap rounded-md bg-foreground px-2 py-1 text-xs font-medium text-background opacity-0 shadow-lg transition-opacity collapsed:block collapsed:group-hover/toggle:opacity-100 collapsed:group-focus-visible/toggle:opacity-100"
    >
      {render_slot(@inner_block)}
    </span>
    """
  end

  attr :id, :string, required: true
  attr :class, :string, default: "h-7"

  defp logo(assigns) do
    ~H"""
    <svg class={[@class, "w-auto"]} aria-hidden="true" viewBox="0 0 64 64">
      <defs>
        <clipPath id={"#{@id}-c"}>
          <circle cx="32" cy="32" r="30" />
        </clipPath>
        <mask id={"#{@id}-m"} maskUnits="userSpaceOnUse" x="0" y="0" width="64" height="64">
          <rect width="64" height="64" fill="#fff" />
          <path
            d="M-2 44H16V28H32V36H48V20H66"
            fill="none"
            stroke="#000"
            stroke-width="5"
          />
        </mask>
      </defs>
      <g clip-path={"url(##{@id}-c)"} mask={"url(##{@id}-m)"}>
        <path
          d="M-2 44H16V28H32V36H48V20H66V-2H-2Z"
          class="fill-mark-lime"
        />
        <path
          d="M-2 44H16V28H32V36H48V20H66V66H-2Z"
          class="fill-mark-ink"
        />
      </g>
    </svg>
    <span id={"#{@id}-wordmark"} class="geared-wordmark collapsed:hidden" aria-hidden="true">GEARED</span>
    """
  end

  # The time window of the page, above the page content: the presets, the
  # calendar and the days of the window. It stays in view on scroll.
  attr :range, :map, required: true

  defp range_row(assigns) do
    events = GearedWeb.DateRange.events(assigns.range)
    summaries = assigns.range.summaries

    assigns =
      assign(assigns,
        events: events,
        late: events && events.late,
        pending: summaries && summaries.pending?
      )

    ~H"""
    <div id="range-row" class="border-b border-border">
      <div class="mx-auto flex max-w-7xl flex-wrap items-center justify-between gap-x-4 px-4 pt-1.5 sm:gap-y-1 sm:px-6 sm:py-2 lg:px-8">
        <.date_range range={@range} />
        <button
          id="range-status-toggle"
          type="button"
          aria-expanded="false"
          aria-controls="range-status"
          phx-click={JS.toggle_attribute({"aria-expanded", "true", "false"})}
          class={[
            "peer group flex min-h-8 w-full items-center justify-center gap-1 rounded-md text-xs font-medium hover:bg-muted sm:hidden",
            if(@late || @pending, do: "text-warning", else: "text-muted-foreground")
          ]}
        >
          <span role="status">
            <%= if @late || @pending do %>
              <.icon name="hero-exclamation-triangle-micro" class="size-3.5 align-text-bottom" />
              <span :if={@late}>Data is late</span>
              <span :if={@pending}>Updates pending</span>
            <% else %>
              Data status
            <% end %>
          </span>
          <.icon
            name="hero-chevron-down-micro"
            class="size-4 shrink-0 transition-transform group-aria-expanded:rotate-180 motion-reduce:transition-none"
          />
        </button>
        <div
          id="range-status"
          class="hidden flex-wrap items-center gap-x-3 gap-y-1 text-xs text-muted-foreground peer-aria-expanded:flex max-sm:w-full max-sm:pb-2 sm:flex"
        >
          <span>{Geared.Analytics.timezone()}</span>
          <GearedWeb.Freshness.events_line :if={@events} data={@events} />
          <span :if={@range.summaries} id="summary-status" role="status">
            <%= if @range.summaries.refreshed_at do %>
              Summaries updated
              <time datetime={DateTime.to_iso8601(@range.summaries.refreshed_at)}>
                {Calendar.strftime(@range.summaries.refreshed_at, "%b %-d, %H:%M UTC")}
              </time>
            <% else %>
              No summary refresh yet
            <% end %>
            <span
              :if={@pending}
              id="summary-pending"
              class="font-medium text-warning"
            >
              Updates pending
            </span>
          </span>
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

  # The pages, grouped by the step of the loop in `docs/archive/vision.md`. Each
  # group is a branch of the tree and each page is a leaf. Home and
  # Delivery are above the groups (`@nav_top`). The practices page is for
  # admins and leads (`GearedWeb.UserAuth`).
  # The Workspace group is last.
  defp nav_groups(scope) do
    practices = if lead?(scope), do: [{"Practices", "/practices"}], else: []

    [
      {"people", "People",
       [{"Adoption", "/adoption"}, {"Attention", "/attention"}, {"Sessions", "/sessions"}]},
      {"cost", "Cost", [{"Token cost", "/spend"}, {"Context", "/context"}]},
      {"improve", "Improve",
       practices ++
         [{"Toolset", "/toolset"}, {"Permissions", "/permissions"}, {"Changes", "/changes"}]},
      {"workspace", "Workspace", nav_tail(scope)}
    ]
    |> Enum.map(fn {id, label, pages} ->
      pages =
        for {name, path} <- pages do
          key =
            if id == "workspace", do: String.downcase(name), else: String.trim_leading(path, "/")

          {name, path, key}
        end

      %{id: id, label: label, pages: pages}
    end)
  end

  @doc "The paths of every page in the navigation of `scope`, in the order of the tree."
  def nav_paths(scope) do
    for({_, path, _} <- @nav_top, do: path) ++
      for(g <- nav_groups(scope), {_, path, _} <- g.pages, do: path)
  end

  # The Workspace pages that are forms, not answers to a question. They do
  # not follow the page anatomy of `docs/archive/vision.md`.
  @forms ~w(/setup /settings /admin /o /operator/requests /operator/organizations /operator/operators)

  @doc """
  The paths of the navigation of `scope` that follow the page anatomy:
  every page except the forms of Workspace. A test checks that each one
  has an answer line and a freshness line.
  """
  def answer_paths(scope), do: nav_paths(scope) -- @forms

  # The settings and admin pages are for admins (`GearedWeb.UserAuth`).
  defp nav_tail(%{demo?: true}), do: [{"Data health", "/data-health"}]

  defp nav_tail(scope) do
    admin = if admin?(scope), do: [{"Settings", "/settings"}, {"Admin", "/admin"}], else: []
    [{"Setup", "/setup"}, {"Data health", "/data-health"} | admin] ++ operator_pages(scope)
  end

  if Application.compile_env(:geared, :cloud) do
    defp operator_pages(scope) do
      [
        {"Organizations", "/o"}
        | case is_nil(Geared.Tenant.id()) && GearedCloud.Operator.permission(scope) do
            "manager" ->
              [
                {"Cloud requests", "/operator/requests"},
                {"Cloud organizations", "/operator/organizations"},
                {"Operators", "/operator/operators"}
              ]

            "reviewer" ->
              [{"Cloud requests", "/operator/requests"}]

            _ ->
              []
          end
      ]
    end
  else
    defp operator_pages(_scope), do: []
  end

  # Drill pages have no entry of their own. The tree shows a drill page as
  # a child of the page above it, with a short label. A path below a page,
  # such as `/people/ana@acme.dev`, is a child of that page and its label
  # is the name before the @ or the first 8 characters of the id. These
  # pages have their own path, so they name the page above them.
  @drill_parents %{
    "/tool-failures" => {"/toolset", "Tool failures"},
    "/spend/outcomes" => {"/spend", "Token cost by outcome"},
    "/waste" => {"/spend", "Waste"},
    "/labels" => {"/attention", "Labels"}
  }

  # A path below a page whose leaf has another path: a person page is
  # under Adoption.
  @prefix_parents %{"/people" => "/adoption"}

  # The leaf of the current page and the label of its drill child, or nil.
  defp nav_place(nil, _leaves), do: {nil, nil}

  defp nav_place(path, leaves) do
    case {path in leaves, Map.fetch(@drill_parents, path), String.split(path, "/", trim: true)} do
      {true, _, _} ->
        {path, nil}

      {_, {:ok, {parent, label}}, _} ->
        {parent, label}

      {_, _, [first, id]} ->
        {Map.get(@prefix_parents, "/" <> first, "/" <> first), short_label(id)}

      _ ->
        {nil, nil}
    end
  end

  defp short_label(id) do
    case id |> URI.decode() |> String.split("@", parts: 2) do
      [name, _domain] -> name
      [id] -> String.slice(id, 0, 8)
    end
  end

  # One rule for each branch that the viewer can close: the head script of
  # root.html.heex and the .Sidebar hook keep the closed branches in the
  # `data-nav-closed` attribute of the root. The branch of the current page
  # has no rule, so it is always open. A saved id of a group that does not
  # exist now, such as "outcomes" or "tooling", matches no rule, so an old
  # saved state does not close or hide a group.
  defp closed_rules(groups) do
    for %{current?: false, id: id} <- groups, into: "" do
      ~s(:root[data-nav-closed~="#{id}"] [id="nav-#{id}"] { --nav-pages: none; --nav-chevron: -90deg }\n)
    end
  end

  defp slug(label), do: label |> String.downcase() |> String.replace(" ", "-")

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

  # A row of a branch: the group icon, its name and the chevron.
  defp branch_row,
    do: "flex items-center gap-2.5 px-3 py-1.5 text-sm font-semibold"

  # The pages under a branch, or under a leaf, with a thin guide line below
  # the icon of the row above.
  defp leaves, do: "ml-5 mt-0.5 space-y-0.5 border-l border-border pl-2"

  # A leaf. The current leaf, and the leaf above the current drill page,
  # have the text color.
  defp nav_link,
    do: [
      "relative block rounded-lg px-2.5 py-1.5 text-sm text-muted-foreground transition hover:bg-muted hover:text-foreground",
      "font-medium group-has-[[aria-current=page]]/leaf:text-foreground",
      "aria-[current=page]:bg-accent-ink/10 aria-[current=page]:text-accent-ink"
    ]

  defp lead?(%{role: role}), do: role in ["admin", "lead"]
  defp lead?(_scope), do: false

  if Application.compile_env(:geared, :cloud) do
    defp login_email_notice(assigns), do: ~H""
  else
    defp login_email_notice(assigns) do
      assigns = assign(assigns, :smtp, Geared.Integrations.status(:smtp))

      ~H"""
      <p
        :if={@smtp in [:unset, :unreadable]}
        id="login-email-notice"
        class="mb-4 text-sm text-muted-foreground"
      >
        <%= if @smtp == :unreadable do %>
          Geared cannot read the saved email settings.
          <.link navigate={~p"/settings/integrations?setup=1"} class="font-medium underline">Review email settings</.link>
        <% else %>
          Admins can sign in from the server.
          <.link navigate={~p"/settings/integrations?setup=1"} class="font-medium underline">Set up email or see the command</.link>
        <% end %>
      </p>
      """
    end
  end

  defp admin?(%{role: role}), do: role == "admin"
  defp admin?(_scope), do: false
end
