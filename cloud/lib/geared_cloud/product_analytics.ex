defmodule GearedCloud.ProductAnalytics do
  @moduledoc "Reports dashboard navigation and chart use without sending report data."
  import Phoenix.LiveView
  require Logger
  alias GearedCloud.OrganizationActivity

  @charts ~w(chart-cost chart-merged-lanes chart-change-costs chart-weekly chart-busy-week
    teams-chart repos-chart weeks-deliveries-chart weeks-spend-chart weeks-human_hours-chart
    impact-chart-cost impact-chart-leverage anatomy-chart burn attention-sankey delivery-waste)
  @actions ~w(inspect_mouse inspect_keyboard inspect_touch expand drill_down show_table show_chart)

  def attach(socket) do
    if connected?(socket) and Application.get_env(:geared, :posthog_token) != nil and
         socket.assigns.current_scope.user != nil do
      org = Geared.Tenant.id() || "original"
      user = socket.assigns.current_scope.user.id
      reconnect = Map.get(get_connect_params(socket), "_mounts", 0) > 0

      socket
      |> put_private(:analytics_id, {"org_#{org}", "org_#{org}:user_#{user}"})
      |> put_private(:analytics_page, if(reconnect, do: :reconnect))
      |> attach_hook(:product, :after_render, &page/1)
      |> attach_hook(:product, :handle_event, &interaction/3)
    else
      socket
    end
  end

  defp page(socket) do
    socket = activation(socket)
    properties = screen(socket)
    previous = socket.private.analytics_page

    if previous == properties do
      socket
    else
      if previous != :reconnect do
        capture(socket, "cloud:page_view", properties)
        if socket.assigns[:range], do: count("report", 1, 0)
      end

      socket
      |> put_private(:analytics_page, properties)
      |> put_private(:analytics_seen, MapSet.new())
    end
  end

  defp activation(socket) do
    if !socket.private[:activation_recorded] and populated?(socket.view, socket.assigns) do
      count("activation", 1, 0)
      put_private(socket, :activation_recorded, true)
    else
      socket
    end
  end

  defp populated?(GearedWeb.HomeLive, %{
         review: %{columns: [%{cells: %{sessions: %{raw: n}}} | _]}
       }),
       do: is_number(n) and n > 0

  defp populated?(GearedWeb.DashboardLive, %{priced: %{sessions: n}}), do: n > 0
  defp populated?(GearedWeb.DeliveryLive, %{top: n}), do: n > 0
  defp populated?(GearedWeb.SessionsLive, %{rows: [_ | _]}), do: true
  defp populated?(GearedWeb.PersonLive, %{sessions: %{rows: [_ | _]}}), do: true
  defp populated?(_, _), do: false

  defp count(metric, visits, drills) do
    if org = Geared.Tenant.id() do
      now = DateTime.utc_now(:second)

      Task.Supervisor.start_child(Geared.TaskSupervisor, fn ->
        OrganizationActivity.record(org, metric, visits, drills, now)
      end)
    end
  end

  defp screen(%{view: GearedWeb.ChartLive, assigns: %{chart: chart}}) do
    %{page: "chart", section: chart.section, chart: "#{chart.section}/#{chart.slug}"}
  end

  defp screen(%{view: GearedWeb.DashboardLive, assigns: assigns}) do
    %{page: "spend", split: assigns.split, monthly: assigns.months?}
  end

  defp screen(%{view: GearedWeb.PeopleLive}), do: %{page: "adoption"}

  defp screen(socket) do
    name = socket.view |> Module.split() |> List.last() |> String.trim_trailing("Live")
    %{page: Macro.underscore(name), section: socket.assigns.live_action}
  end

  defp interaction("chart_use", %{"action" => action, "chart" => id}, socket)
       when action in @actions do
    page = socket.private.analytics_page
    chart = page[:chart] || if(id in @charts, do: id)
    key = {chart, action}
    seen = socket.private.analytics_seen

    if chart && not MapSet.member?(seen, key) do
      first = not Enum.any?(seen, fn {name, _} -> name == chart end)

      if first or action == "drill_down" do
        count(
          "chart:" <> chart,
          if(first, do: 1, else: 0),
          if(action == "drill_down", do: 1, else: 0)
        )
      end

      capture(socket, "cloud:chart_interact", Map.merge(page, %{chart: chart, action: action}))
      {:halt, put_private(socket, :analytics_seen, MapSet.put(seen, key))}
    else
      {:halt, socket}
    end
  end

  defp interaction("chart_use", _, socket), do: {:halt, socket}
  defp interaction(_, _, socket), do: {:cont, socket}

  defp capture(socket, event, properties) do
    {org, user} = socket.private.analytics_id

    payload = %{
      api_key: Application.fetch_env!(:geared, :posthog_token),
      event: event,
      distinct_id: user,
      timestamp: DateTime.utc_now(),
      properties: Map.merge(properties, %{organization_id: org, "$geoip_disable": true})
    }

    Task.Supervisor.start_child(Geared.TaskSupervisor, fn ->
      case Req.post("https://us.i.posthog.com/i/v0/e/",
             json: payload,
             retry: false,
             redirect: false,
             receive_timeout: 3000,
             connect_options: [timeout: 2000]
           ) do
        {:ok, %{status: status}} when status in 200..299 -> :ok
        {:ok, %{status: status}} -> Logger.warning("PostHog returned HTTP #{status}")
        {:error, _} -> Logger.warning("Could not send the PostHog event")
      end
    end)
  end
end
