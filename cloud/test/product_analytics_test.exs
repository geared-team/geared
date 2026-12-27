defmodule GearedCloud.ProductAnalyticsTest do
  use GearedWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  alias GearedCloud.ProductAnalytics

  setup %{conn: conn} do
    old = Application.get_env(:geared, :posthog_token)
    options = Req.default_options()

    on_exit(fn ->
      Application.put_env(:geared, :posthog_token, old)
      Req.default_options(options)
    end)

    Application.put_env(:geared, :posthog_token, "test")
    Req.default_options(plug: {Req.Test, ProductAnalytics})
    pid = self()

    Req.Test.stub(ProductAnalytics, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(pid, {:event, JSON.decode!(body)})
      Plug.Conn.send_resp(conn, 200, "ok")
    end)

    user = Geared.AccountsFixtures.user_fixture(%{role: "admin"})
    %{conn: log_in_user(conn, user), user: user}
  end

  test "screen changes and chart actions exclude filters and client identity", %{
    conn: conn,
    user: user
  } do
    {:ok, view, _} = live(conn, "/spend?split=model&repo=private")

    assert_receive {:event,
                    %{"event" => "cloud:page_view", "distinct_id" => id, "properties" => props}},
                   2000

    assert id == "org_original:user_#{user.id}"

    assert props == %{
             "page" => "spend",
             "monthly" => false,
             "split" => "model",
             "organization_id" => "org_original",
             "$geoip_disable" => true
           }

    assert has_element?(view, "main[data-chart-events]")
    render_patch(view, "/spend?split=model&range=7d")
    render_hook(view, "chart_use", %{"chart" => "private", "action" => "expand"})

    for _ <- 1..2 do
      render_hook(view, "chart_use", %{
        "chart" => "chart-cost",
        "action" => "expand",
        "user" => "private"
      })
    end

    assert_receive {:event, %{"event" => "cloud:chart_interact", "properties" => chart}}, 2000
    assert chart == Map.merge(props, %{"action" => "expand", "chart" => "chart-cost"})
    render_patch(view, "/spend?split=agent")
    assert_receive {:event, %{"properties" => %{"split" => "agent"}}}, 2000
    refute_receive {:event, _}
  end

  test "chart identity comes from the authorized view in each organization", %{
    conn: conn,
    user: user
  } do
    ids =
      for name <- ["North", "South"] do
        {:ok, request} = GearedCloud.request(%{email: user.email, organization: name}, user)
        :ok = GearedCloud.decide(request.id, "approved", user)
        {:ok, slug} = GearedCloud.Organizations.reserve(request)
        opened = post(conn, ~p"/o/#{slug}/open")
        org = "org_#{get_session(opened, :tenant_id)}"
        {:ok, view, _} = live(opened, "/charts/calendar")

        assert_receive {:event,
                        %{
                          "distinct_id" => id,
                          "properties" => %{"organization_id" => ^org, "chart" => "home/calendar"}
                        }},
                       2000

        assert String.starts_with?(id, org <> ":user_")
        render_hook(view, "chart_use", %{"chart" => user.email, "action" => "inspect_touch"})

        assert_receive {:event,
                        %{
                          "distinct_id" => ^id,
                          "properties" => %{
                            "chart" => "home/calendar",
                            "action" => "inspect_touch"
                          }
                        }},
                       2000

        Geared.Tenant.select(nil)
        id
      end

    assert length(Enum.uniq(ids)) == 2
  end

  test "a reconnect skips the current screen but tracks the next tab", %{user: user} do
    # LiveViewTest always resets _mounts to zero.
    socket = %Phoenix.LiveView.Socket{
      transport_pid: self(),
      view: GearedWeb.DashboardLive,
      assigns: %{current_scope: Geared.Accounts.scope_for(user), split: "agent", months?: false},
      private: %{connect_params: %{"_mounts" => 1}, lifecycle: %Phoenix.LiveView.Lifecycle{}}
    }

    socket = socket |> ProductAnalytics.attach() |> Phoenix.LiveView.Lifecycle.after_render()

    Phoenix.LiveView.Lifecycle.after_render(%{
      socket
      | assigns: %{socket.assigns | split: "model"}
    })

    assert_receive {:event, %{"properties" => %{"split" => "model"}}}, 2000
    refute_receive {:event, _}
  end
end
