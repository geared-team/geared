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

  slot :inner_block, required: true

  def app(assigns) do
    ~H"""
    <header class="sticky top-0 z-40 border-b border-border bg-background/80 backdrop-blur">
      <div class="mx-auto flex max-w-7xl items-center justify-between gap-4 px-4 py-3 sm:px-6 lg:px-8">
        <a href="/" class="group flex items-center gap-3">
          <span class="grid size-7 place-items-center rounded-md bg-primary text-primary-foreground group-hover:glow">
            <.icon name="hero-cog-8-tooth-solid" class="size-4" />
          </span>
          <span class="font-display text-2xl font-extrabold uppercase leading-none tracking-tight [font-stretch:75%]">
            Geared
          </span>
        </a>
        <nav class="hidden items-center gap-1 sm:flex">
          <.link
            :for={
              {label, path} <- [
                {"Overview", "/"},
                {"People", "/people"},
                {"Delivery", "/delivery"},
                {"Outcomes", "/outcomes"},
                {"Context", "/context"},
                {"Usage", "/usage"},
                {"Changes", "/changes"},
                {"Permissions", "/permissions"},
                {"Configs", "/configs"},
                {"Setup", "/setup"},
                {"Settings", "/settings"}
              ]
            }
            navigate={path}
            class="rounded-lg px-3 py-1.5 font-mono text-[11px] uppercase tracking-wider text-muted-foreground transition hover:bg-muted hover:text-foreground"
          >
            {label}
          </.link>
        </nav>
        <div class="flex items-center gap-2">
          <.link
            :if={@current_scope && @current_scope.role == "admin"}
            navigate={~p"/admin"}
            class="rounded-lg px-3 py-1.5 font-mono text-[11px] uppercase tracking-wider text-muted-foreground transition hover:bg-muted hover:text-foreground"
          >
            Admin
          </.link>
          <span
            :if={@current_scope && @current_scope.user}
            id="current-user"
            class="hidden max-w-40 truncate font-mono text-[11px] text-muted-foreground lg:inline"
          >
            {@current_scope.user.email}
          </span>
          <.link
            :if={@current_scope && @current_scope.user}
            id="log-out"
            href={~p"/users/log-out"}
            method="delete"
            class="rounded-lg px-3 py-1.5 font-mono text-[11px] uppercase tracking-wider text-muted-foreground transition hover:bg-muted hover:text-foreground"
          >
            Log out
          </.link>
          <.theme_toggle />
        </div>
      </div>
    </header>

    <main class="px-4 py-8 sm:px-6 lg:px-8">
      <div class="mx-auto max-w-7xl space-y-6">
        {render_slot(@inner_block)}
      </div>
    </main>

    <.flash_group flash={@flash} />
    """
  end

  @doc "The page before the socket connects and the page loads its data."
  attr :flash, :map, required: true
  attr :current_scope, :map, default: nil

  def loading(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <div id="loading" class="py-24 text-center text-sm text-zinc-500">Loading the data...</div>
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
  def theme_toggle(assigns) do
    ~H"""
    <div class="relative flex flex-row items-center rounded-lg border border-border bg-card p-0.5">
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
end
