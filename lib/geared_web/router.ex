defmodule GearedWeb.Router do
  use GearedWeb, :router

  import GearedWeb.UserAuth

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {GearedWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
  end

  pipeline :dashboard do
    plug :fetch_current_scope_for_user
  end

  if Application.compile_env(:geared, :cloud) do
    post "/cloud/loops", GearedCloud.LoopsController, :create

    scope "/setup" do
      pipe_through [:browser, :dashboard, :require_authenticated_user]

      live_session :organization_setup, on_mount: [{GearedWeb.UserAuth, :require_admin}] do
        live "/organization", GearedCloud.OnboardingLive
      end
    end

    scope "/github" do
      pipe_through [:browser, :dashboard, :require_authenticated_user]
      post "/install", GearedCloud.GitHubController, :start
      get "/callback", GearedCloud.GitHubController, :callback
      delete "/installation", GearedCloud.GitHubController, :disconnect
    end

    post "/cloud/device/start", GearedCloud.DeviceController, :start
    post "/cloud/device/token", GearedCloud.DeviceController, :token

    scope "/cloud" do
      pipe_through :browser
      get "/device", GearedCloud.DeviceController, :show
      post "/device", GearedCloud.DeviceController, :approve
      get "/workos/invitation", GearedCloud.LoginController, :invitation
      post "/workos", GearedCloud.LoginController, :workos
      get "/workos/callback", GearedCloud.LoginController, :callback
      get "/login", GearedCloud.LoginController, :show
      post "/login", GearedCloud.LoginController, :create
      post "/login/confirm", GearedCloud.LoginController, :redeem
      delete "/logout", GearedCloud.LoginController, :delete
      get "/member-invitation", GearedCloud.MemberInvitationController, :show
      post "/member-invitation", GearedCloud.MemberInvitationController, :create
      get "/invitation", GearedCloud.InvitationController, :show
      post "/invitation", GearedCloud.InvitationController, :create
    end

    scope "/o" do
      pipe_through :browser
      get "/", GearedCloud.OrganizationController, :index
      post "/:slug/invitations", GearedCloud.OrganizationController, :invite
      post "/:slug/invitations/:id/resend", GearedCloud.OrganizationController, :resend
      delete "/:slug/invitations/:id", GearedCloud.OrganizationController, :revoke
      patch "/:slug/members/:id", GearedCloud.OrganizationController, :change_role
      delete "/:slug/members/:id", GearedCloud.OrganizationController, :remove_member
      post "/:slug/members/:id/transfer", GearedCloud.OrganizationController, :transfer_ownership
      post "/:slug/open", GearedCloud.OrganizationController, :open
      delete "/:slug", GearedCloud.OrganizationController, :close
      get "/:slug", GearedCloud.OrganizationController, :show
    end

    scope "/operator" do
      pipe_through [:browser, :require_public_session, :dashboard, :require_authenticated_user]

      live_session :operators,
        on_mount: [
          {GearedWeb.UserAuth, :public_only},
          {GearedWeb.UserAuth, :require_authenticated},
          {GearedCloud.OperatorAuth, :require_operator}
        ] do
        live "/operators", GearedCloud.OperatorsLive
        live "/organizations", GearedCloud.OrganizationsLive
        live "/requests", GearedCloud.RequestsLive
      end
    end
  end

  # Every page needs a login once the first person exists.
  scope "/", GearedWeb do
    pipe_through [:browser, :dashboard, :require_authenticated_user]

    unless Application.compile_env(:geared, :cloud) do
      post "/setup/demo", DemoController, :create
      delete "/setup/demo", DemoController, :delete
    end

    live_session :pages, on_mount: [{GearedWeb.UserAuth, :require_authenticated}] do
      live "/", HomeLive
      live "/spend", DashboardLive
      live "/spend/usage", TokenUsageLive
      live "/adoption", PeopleLive
      live "/people/:person", PersonLive
      live "/setup", SetupLive, :laptop
      live "/setup/more", SetupLive, :more
      live "/account", AccountLive
      live "/sessions", SessionsLive
      live "/sessions/:id", SessionLive
      live "/permissions", PermissionsLive
      live "/data-health", HealthLive
      live "/context", ContextLive
      live "/toolset", ToolsetLive
      live "/tool-failures", ToolFailuresLive
      live "/delivery", DeliveryLive
      live "/changes", ChangesLive
      live "/waste", WasteLive
      live "/spend/outcomes", WasteLive, :outcomes
      live "/attention", AttentionLive
      live "/labels", LabelsLive
      live "/charts/:view", ChartLive, :home
      live "/delivery/charts/:view", ChartLive, :delivery
      live "/spend/charts/:view", ChartLive, :spend
      live "/attention/charts/:view", ChartLive, :attention
      live "/adoption/charts/:view", ChartLive, :adoption
      live "/people/:person/charts/:view", ChartLive, :person
      live "/context/charts/:view", ChartLive, :context
      live "/toolset/charts/:view", ChartLive, :toolset
    end

    live_session :leads, on_mount: [{GearedWeb.UserAuth, :require_lead}] do
      live "/practices", PracticesLive
    end

    post "/settings/integrations", IntegrationController, :create

    live_session :admin, on_mount: [{GearedWeb.UserAuth, :require_admin}] do
      live "/admin", AdminLive, :people
      live "/admin/rollout", AdminLive, :rollout
      live "/settings", SettingsLive
      live "/settings/instance", InstanceLive, :general
      live "/settings/audit", InstanceLive, :audit
      live "/settings/integrations", IntegrationsLive
      live "/spend/providers", ProviderCostsLive
    end

    live_session :system,
      on_mount: [{GearedWeb.UserAuth, :public_only}, {GearedWeb.UserAuth, :require_admin}] do
      live "/settings/system", InstanceLive, :system

      unless Application.compile_env(:geared, :cloud) do
        live "/settings/instance/storage", InstanceLive, :storage
        live "/settings/instance/backups", InstanceLive, :backups
        live "/settings/instance/updates", InstanceLive, :updates
        live "/settings/instance/network", InstanceLive, :network
        live "/settings/instance/about", InstanceLive, :about
      end
    end

    unless Application.compile_env(:geared, :cloud) do
      get "/settings/instance/about/:file", DistributionController, :download
    end

    get "/review", ReviewController, :show
    get "/mcp", ToolsetController, :mcp
    get "/skills", ToolsetController, :skills
    get "/outcomes", OutcomesController, :show
    get "/drivers", PracticesController, :show
    get "/configs", PracticesController, :show
    get "/practices/configurations", PracticesController, :show
    get "/usage", RedirectController, :show, assigns: %{to: "/spend"}
    get "/people", RedirectController, :show, assigns: %{to: "/adoption"}
    get "/health", RedirectController, :show, assigns: %{to: "/data-health"}
    get "/export/:table", ExportController, :show
  end

  scope "/", GearedWeb do
    pipe_through [:browser, :require_public_session, :dashboard]

    live_session :current_user, on_mount: [{GearedWeb.UserAuth, :mount_current_scope}] do
      live "/users/log-in", UserLive.Login, :new
      live "/users/log-in/:token", UserLive.Confirmation, :new
    end

    post "/users/log-in", UserSessionController, :create

    unless Application.compile_env(:geared, :cloud) do
      post "/users/oidc", OIDCController, :start
      get "/users/oidc/callback", OIDCController, :callback
    end

    get "/first-admin", FirstAdminController, :show
    get "/first-admin/:code", FirstAdminController, :new
    post "/first-admin/:code", FirstAdminController, :create
  end

  scope "/", GearedWeb do
    pipe_through :browser
    delete "/users/log-out", UserSessionController, :delete
  end

  # The client binaries and the install script, without a login.
  scope "/", GearedWeb do
    unless Application.compile_env(:geared, :cloud) do
      get "/api/v1/analytics/totals", AnalyticsController, :totals
    end

    get "/metrics", MetricsController, :show
    get "/healthz", ProbeController, :live
    get "/readyz", ProbeController, :ready
    get "/install.sh", ClientController, :install
    get "/client/latest.json", ClientController, :latest_json
    get "/client/:file", ClientController, :file
  end

  # Agents send data with an ingest token, not a browser session.
  pipeline :ingest do
    plug GearedWeb.IngestAuth

    plug Plug.Parsers,
      parsers: [:json],
      pass: ["*/*"],
      json_decoder: Phoenix.json_library(),
      body_reader: {GearedWeb.BodyReader, :read_body, []},
      length: 64_000_000
  end

  scope "/v1", GearedWeb do
    pipe_through :ingest

    post "/metrics", OtlpController, :metrics
    post "/logs", OtlpController, :logs
    post "/hooks", HookController, :create
    post "/hooks/batch", HookController, :batch
  end

  if Application.compile_env(:geared, :dev_routes) do
    scope "/dev" do
      pipe_through [:browser, :require_public_session]

      forward "/mailbox", Plug.Swoosh.MailboxPreview
    end
  end
end
