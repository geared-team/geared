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

  slot :inner_block, required: true

  def app(assigns) do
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
        <nav class="hidden items-center gap-1 sm:flex">
          <.link
            :for={{label, path} <- nav_links(@current_scope)}
            navigate={path}
            class="rounded-lg px-3 py-1.5 text-[11px] font-semibold uppercase tracking-[0.08em] text-muted-foreground transition hover:bg-muted hover:text-foreground"
          >
            {label}
          </.link>
        </nav>
        <div class="flex items-center gap-2">
          <.link
            :if={@current_scope && @current_scope.role == "admin"}
            navigate={~p"/admin"}
            class="rounded-lg px-3 py-1.5 text-[11px] font-semibold uppercase tracking-[0.08em] text-muted-foreground transition hover:bg-muted hover:text-foreground"
          >
            Admin
          </.link>
          <span
            :if={@current_scope && @current_scope.user}
            id="current-user"
            class="hidden max-w-40 truncate text-[11px] text-muted-foreground lg:inline"
          >
            {@current_scope.user.email}
          </span>
          <.link
            :if={@current_scope && @current_scope.user}
            id="log-out"
            href={~p"/users/log-out"}
            method="delete"
            class="rounded-lg px-3 py-1.5 text-[11px] font-semibold uppercase tracking-[0.08em] text-muted-foreground transition hover:bg-muted hover:text-foreground"
          >
            Log out
          </.link>
          <.theme_toggle />
        </div>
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
        <p id="range-dates" class="hidden shrink-0 text-xs text-muted-foreground md:block">
          <span class="font-medium text-foreground">{GearedWeb.DateRange.label(@range)}</span>
          <span>· {Geared.Analytics.timezone()}</span>
        </p>
      </div>
    </div>
    """
  end

  @doc "The page before the socket connects and the page loads its data."
  attr :flash, :map, required: true
  attr :current_scope, :map, default: nil

  def loading(assigns) do
    assigns = assign(assigns, :range, assigns[:range])

    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} range={@range}>
      <div id="loading" class="py-24 text-center text-sm text-muted-foreground">
        Loading the data...
      </div>
    </Layouts.app>
    """
  end

  @doc """
  The page at `path` when its view shows no numbers, because it would point
  at a team with too few people (`Geared.Analytics.Privacy.withheld?/1`).
  It links to the same page for each team that the viewer may choose.
  """
  def withheld(assigns, path) do
    assigns =
      assign(assigns,
        path: path,
        range: assigns[:range],
        choices: Geared.Analytics.teams(assigns.current_scope.teams)
      )

    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} range={@range}>
      <.card id="withheld" title={Geared.Analytics.Privacy.too_few()}>
        <p class="text-sm">
          This view has a team with fewer than {Geared.Analytics.Privacy.min_group_size()} people in the period. Geared shows no numbers, because they could point at one person, also as the total minus the other teams. Choose a larger team.
        </p>
        <div :if={@choices != []} class="mt-3">
          <.pill_group>
            <.pill
              :for={team <- @choices}
              id={"withheld-#{team}"}
              active={false}
              patch={"#{@path}?#{URI.encode_query(Map.put(range_query(@range), :team, team))}"}
            >
              {team}
            </.pill>
          </.pill_group>
        </div>
      </.card>
    </Layouts.app>
    """
  end

  defp range_query(nil), do: %{}
  defp range_query(range), do: Map.take(range.query, ~w(range from to))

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
  def theme_toggle(assigns) do
    ~H"""
    <div class="relative flex flex-row items-center rounded-lg border border-input bg-card p-0.5">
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

  # The drivers page is for admins and leads (`GearedWeb.UserAuth`).
  defp nav_links(scope) do
    links = [
      {"Overview", "/"},
      {"People", "/people"},
      {"Attention", "/attention"},
      {"Delivery", "/delivery"},
      {"Outcomes", "/outcomes"},
      {"Context", "/context"},
      {"Skills", "/skills"},
      {"Usage", "/usage"},
      {"Changes", "/changes"},
      {"Drivers", "/drivers"},
      {"Permissions", "/permissions"},
      {"Configs", "/configs"},
      {"Setup", "/setup"},
      {"Settings", "/settings"}
    ]

    if lead?(scope), do: links, else: List.keydelete(links, "Drivers", 0)
  end

  defp lead?(%{role: role}), do: role in ["admin", "lead"]
  defp lead?(_scope), do: false
end
