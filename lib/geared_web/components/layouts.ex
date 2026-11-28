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

    assigns =
      assign(assigns,
        current: current,
        groups: nav_groups(assigns.current_scope, current),
        tail: nav_tail(assigns.current_scope)
      )

    ~H"""
    <header class="sticky top-0 z-40 border-b border-border bg-background/80 backdrop-blur">
      <div class="mx-auto flex max-w-7xl items-center justify-between gap-4 px-4 py-3 sm:px-6 lg:px-8">
        <a href="/" id="home-logo" aria-label="Geared" class="flex shrink-0 items-center">
          <svg class="h-7 w-auto" aria-hidden="true" viewBox="0 0 256.0 64">
            <defs>
              <clipPath id="hlc">
                <circle cx="32" cy="32" r="30" />
              </clipPath>
              <mask id="hlm" maskUnits="userSpaceOnUse" x="0" y="0" width="64" height="64">
                <rect width="64" height="64" fill="#fff" />
                <path
                  d="M65.00 39.00L48.00 39.00L48.00 25.00L32.00 25.00L32.00 39.00L16.00 39.00L16.00 25.00L-1.00 25.00"
                  fill="none"
                  stroke="#000"
                  stroke-width="2.2"
                />
              </mask>
            </defs>
            <g clip-path="url(#hlc)" mask="url(#hlm)">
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
        </a>
        <nav id="nav" aria-label="Pages" class="hidden items-center gap-1 lg:flex">
          <div
            :for={group <- @groups}
            id={"nav-#{group.id}"}
            class="relative"
            phx-click-away={close_menu(group.id)}
            phx-window-keydown={close_menu(group.id)}
            phx-key="Escape"
          >
            <button
              id={"nav-#{group.id}-button"}
              type="button"
              aria-expanded="false"
              aria-controls={"nav-#{group.id}-menu"}
              aria-current={group.current? && "true"}
              phx-click={toggle_menu(group.id)}
              class={[
                nav_item(),
                "inline-flex items-center gap-1 aria-expanded:bg-muted aria-expanded:text-foreground",
                group.current? &&
                  "text-foreground underline decoration-primary decoration-2 underline-offset-[6px]"
              ]}
            >
              {group.label}
              <.icon name="hero-chevron-down-micro" class="size-3.5 opacity-60" />
            </button>
            <ul
              id={"nav-#{group.id}-menu"}
              class="absolute left-0 top-[calc(100%+0.5rem)] z-50 hidden min-w-44 space-y-0.5 rounded-xl border border-border bg-card p-1 shadow-[0_24px_60px_-24px_rgb(27_16_48/0.35)] dark:shadow-[0_24px_60px_-20px_rgb(0_0_0/0.7)]"
            >
              <li :for={{label, path} <- group.pages}>
                <.link
                  id={"nav-link-#{slug(label)}"}
                  navigate={path}
                  aria-current={path == @current && "page"}
                  phx-click={close_menu(group.id)}
                  class={[menu_item(), path == @current && "bg-muted text-foreground"]}
                >
                  {label}
                </.link>
              </li>
            </ul>
          </div>
        </nav>
        <div class="flex items-center gap-2">
          <.link
            :for={{label, path} <- @tail}
            id={"nav-link-#{slug(label)}"}
            navigate={path}
            class={[nav_item(), "max-lg:hidden"]}
          >
            {label}
          </.link>
          <span
            :if={@current_scope && @current_scope.user}
            id="current-user"
            class="hidden max-w-40 truncate text-[11px] text-muted-foreground xl:inline"
          >
            {@current_scope.user.email}
          </span>
          <.link
            :if={@current_scope && @current_scope.user}
            id="log-out"
            href={~p"/users/log-out"}
            method="delete"
            class={[nav_item(), "max-lg:hidden"]}
          >
            Log out
          </.link>
          <.theme_toggle class="max-lg:hidden" />
          <button
            id="nav-phone-button"
            type="button"
            aria-expanded="false"
            aria-controls="nav-phone"
            phx-click={toggle_phone()}
            phx-window-keydown={close_phone()}
            phx-key="Escape"
            class={[
              nav_item(),
              "inline-flex items-center gap-1.5 aria-expanded:bg-muted aria-expanded:text-foreground lg:hidden"
            ]}
          >
            <.icon name="hero-bars-3-micro" class="size-4" /> Menu
          </button>
        </div>
      </div>
      <div class="lg:hidden">
        <nav
          id="nav-phone"
          aria-label="Pages"
          class="hidden max-h-[calc(100dvh-4rem)] overflow-y-auto border-t border-border/70 px-4 py-3"
        >
          <div class="grid grid-cols-2 gap-x-4 gap-y-4 md:grid-cols-4">
            <section :for={group <- @groups} id={"nav-phone-#{group.id}"}>
              <h2 class={[
                "px-3 pb-1 text-[11px] font-semibold uppercase tracking-[0.1em]",
                if(group.current?, do: "text-foreground", else: "text-muted-foreground/70")
              ]}>
                {group.label}
              </h2>
              <ul class="space-y-0.5">
                <li :for={{label, path} <- group.pages}>
                  <.link
                    id={"nav-phone-link-#{slug(label)}"}
                    navigate={path}
                    aria-current={path == @current && "page"}
                    phx-click={close_phone()}
                    class={[menu_item(), path == @current && "bg-muted text-foreground"]}
                  >
                    {label}
                  </.link>
                </li>
              </ul>
            </section>
          </div>
          <div class="mt-3 flex flex-wrap items-center gap-1 border-t border-border/70 pt-3">
            <.link
              :for={{label, path} <- @tail}
              id={"nav-phone-link-#{slug(label)}"}
              navigate={path}
              phx-click={close_phone()}
              class={nav_item()}
            >
              {label}
            </.link>
            <div class="ml-auto flex flex-wrap items-center gap-2">
              <span
                :if={@current_scope && @current_scope.user}
                id="nav-phone-user"
                class="max-w-56 truncate px-3 text-[11px] text-muted-foreground"
              >
                {@current_scope.user.email}
              </span>
              <.link
                :if={@current_scope && @current_scope.user}
                id="nav-phone-log-out"
                href={~p"/users/log-out"}
                method="delete"
                class={nav_item()}
              >
                Log out
              </.link>
              <.theme_toggle id="nav-phone-theme" />
            </div>
          </div>
        </nav>
      </div>
      <.range_row :if={@range} range={@range} />
    </header>

    <main class="px-4 py-8 sm:px-6 lg:px-8">
      <div class="mx-auto max-w-7xl space-y-6">
        {render_slot(@inner_block)}
      </div>
    </main>

    <.flash_group flash={@flash} />
    """
  end

  # The time window of the page, under the navigation: the presets, the
  # calendar and the days of the window. It stays in view on scroll.
  attr :range, :map, required: true

  defp range_row(assigns) do
    ~H"""
    <div id="range-row" class="border-t border-border/70">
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
          <p id="range-dates" class="hidden lg:block">
            <span class="font-medium text-foreground">{GearedWeb.DateRange.label(@range)}</span>
            <span class="hidden xl:inline">· {Geared.Analytics.timezone()}</span>
            <span :if={@range.data_until && @range.data_until.at}>·</span>
          </p>
          <p
            :if={@range.data_until && @range.data_until.at}
            class={[!@range.data_until.late && "max-md:hidden"]}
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
         {"Changes", "/changes"}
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

  defp toggle_menu(id) do
    JS.toggle(to: "#nav-#{id}-menu")
    |> JS.toggle_attribute({"aria-expanded", "true", "false"}, to: "#nav-#{id}-button")
  end

  defp close_menu(id) do
    JS.hide(to: "#nav-#{id}-menu")
    |> JS.set_attribute({"aria-expanded", "false"}, to: "#nav-#{id}-button")
  end

  defp toggle_phone do
    JS.toggle(to: "#nav-phone")
    |> JS.toggle_attribute({"aria-expanded", "true", "false"}, to: "#nav-phone-button")
  end

  defp close_phone do
    JS.hide(to: "#nav-phone")
    |> JS.set_attribute({"aria-expanded", "false"}, to: "#nav-phone-button")
  end

  defp nav_item,
    do:
      "rounded-lg px-3 py-1.5 text-[11px] font-semibold uppercase tracking-[0.08em] text-muted-foreground transition hover:bg-muted hover:text-foreground"

  defp menu_item,
    do:
      "block rounded-lg px-3 py-1.5 text-sm text-muted-foreground transition hover:bg-muted hover:text-foreground"

  defp lead?(%{role: role}), do: role in ["admin", "lead"]
  defp lead?(_scope), do: false

  defp admin?(%{role: role}), do: role == "admin"
  defp admin?(_scope), do: false
end
