defmodule GearedWeb.Router do
  use GearedWeb, :router

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {GearedWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
  end

  scope "/", GearedWeb do
    pipe_through :browser

    live "/", OverviewLive
    live "/usage", DashboardLive
    live "/people", PeopleLive
    live "/people/:person", PersonLive
    live "/setup", SetupLive
    live "/sessions/:id", SessionLive
    live "/permissions", PermissionsLive
    live "/configs", ConfigsLive
    live "/context", ContextLive
    live "/outcomes", OutcomesLive
    live "/delivery", DeliveryLive
    live "/settings", SettingsLive
  end

  scope "/v1", GearedWeb do
    post "/metrics", OtlpController, :metrics
    post "/logs", OtlpController, :logs
    post "/hooks", HookController, :create
  end
end
