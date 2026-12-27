defmodule GearedCloud.OrganizationsLive do
  use GearedWeb, :live_view
  alias GearedCloud.OrganizationAdmin

  @impl true
  def mount(_, _, socket) do
    case OrganizationAdmin.list(socket.assigns.current_scope) do
      {:ok, organizations} ->
        {:ok, socket |> assign(:selected, nil) |> directory(organizations)}

      {:error, :forbidden} ->
        {:ok, redirect(socket, to: ~p"/operator/requests")}
    end
  end

  @impl true
  def handle_event("inspect", %{"id" => raw_id}, socket) do
    with {:ok, id} when is_integer(id) and id > 0 and id <= 9_223_372_036_854_775_807 <-
           Ecto.Type.cast(:id, raw_id) do
      show_details(socket, id)
    else
      _ -> unavailable(socket)
    end
  end

  def handle_event(event, %{"id" => raw_id}, socket)
      when event in ~w(suspend reactivate cancel_closure) do
    scope = socket.assigns.current_scope

    with %{id: id} <- socket.assigns.selected,
         {:ok, ^id} <- Ecto.Type.cast(:id, raw_id),
         {:ok, _} <- change_status(event, scope, id),
         {:ok, organizations} <- OrganizationAdmin.list(scope) do
      show_details(directory(socket, organizations), id)
    else
      _ -> unavailable(socket)
    end
  end

  def handle_event("save_limit", %{"org_id" => raw_id, "organization" => attrs}, socket)
      when is_map(attrs) do
    with %{id: id} <- socket.assigns.selected,
         {:ok, ^id} <- Ecto.Type.cast(:id, raw_id),
         {:ok, org} <-
           OrganizationAdmin.update_ingest_limit(socket.assigns.current_scope, id, attrs) do
      {:noreply,
       socket
       |> select_organization(org)
       |> put_flash(:info, "Saved the ingest limit for #{org.name}.")}
    else
      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, :limit_form, to_form(changeset))}

      _ ->
        unavailable(socket)
    end
  end

  defp directory(socket, organizations) do
    {issues, others} = Enum.split_with(organizations, &(&1.suspended_at || &1.sync_issue))

    socket
    |> assign(:funnel, OrganizationAdmin.funnel(socket.assigns.current_scope))
    |> assign(total: length(organizations), issues: length(issues))
    |> stream(:organizations, issues ++ others, reset: true)
  end

  defp select_organization(socket, org) do
    assign(socket, selected: org, limit_form: to_form(Ecto.Changeset.change(org)))
  end

  defp change_status("cancel_closure", scope, id), do: OrganizationAdmin.cancel_closure(scope, id)
  defp change_status("suspend", scope, id), do: OrganizationAdmin.suspend(scope, id)
  defp change_status("reactivate", scope, id), do: OrganizationAdmin.reactivate(scope, id)

  defp show_details(socket, id) do
    case OrganizationAdmin.details(socket.assigns.current_scope, id) do
      {:ok, details} ->
        {:noreply,
         socket
         |> select_organization(details.organization)
         |> assign(:closure_requested?, details.closure_requested?)
         |> assign(:usage, details.usage)
         |> assign(:activity, details.activity)
         |> stream(:chart_usage, details.activity.charts, reset: true)
         |> stream(:history, details.history, reset: true)}

      {:error, _} ->
        unavailable(socket)
    end
  end

  defp unavailable(socket) do
    {:noreply,
     put_flash(
       socket,
       :error,
       "The organization is unavailable or its status changed. Reload the page."
     )}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      current_path={~p"/operator/organizations"}
    >
      <.page_header>Cloud organizations</.page_header>
      <.card id="activation" title="From invitation to first report">
        <dl class="grid grid-cols-2 gap-4 text-sm sm:grid-cols-4">
          <div :for={
            {label, value} <- [
              {"Invited", @funnel.invited},
              {"Accepted", @funnel.accepted},
              {"Opened workspace", @funnel.opened},
              {"Viewed data", @funnel.activated}
            ]
          }>
            <dt class="text-muted-foreground">{label}</dt>
            <dd class="text-2xl font-semibold tabular-nums">{value}</dd>
          </div>
        </dl>
        <p class="mt-3 text-xs text-muted-foreground">
          Each invitation request counts once. The last step requires a session in Home, Spend, Delivery, Sessions or a person report. Tracking starts at rollout.
        </p>
      </.card>
      <.card id="directory" title="Organizations">
        <p id="overview" class="mb-2 text-sm text-muted-foreground">
          Suspension or GitHub sync issue in {@issues} of {@total} organizations. Inspect an organization to check ingestion and growth.
        </p>
        <div id="organizations" phx-update="stream" class="divide-y divide-border">
          <p id="empty-organizations" class="hidden only:block text-sm text-muted-foreground">
            No Cloud organizations yet.
          </p>
          <div
            :for={{id, org} <- @streams.organizations}
            id={id}
            class="flex flex-wrap items-center gap-4 py-3 text-sm"
          >
            <div class="min-w-0 flex-1 break-words">
              <p class="font-semibold">{org.name}</p>
              <p class="text-muted-foreground">{org.slug}</p>
              <p :if={org.suspended_at} id={"suspended-#{org.id}"} class="mt-1 text-destructive">
                Access and ingestion are off. Inspect the status history before you reactivate this organization.
              </p>
              <p :if={org.sync_issue} id={"sync-#{org.id}"} class="mt-1 text-warning">
                {if org.sync_issue == :failed,
                  do: "The last GitHub sync failed.",
                  else: "The last GitHub sync was incomplete."}
                <span :if={org.last_success_at}>Last successful sync on {date(org.last_success_at)}.</span>
                Ask the organization administrator to check the GitHub connection and repository access.
              </p>
            </div>
            <span>{org.members} {if org.members == 1, do: "member", else: "members"}</span>
            <span class={["font-medium", org.suspended_at && "text-destructive"]}>{if org.suspended_at,
              do: "Suspended",
              else: "Active"}</span>
            <.button id={"inspect-#{org.id}"} phx-click="inspect" phx-value-id={org.id}>Inspect</.button>
          </div>
        </div>
      </.card>
      <.card :if={@selected} id="organization-details" title={@selected.name}>
        <div class="flex flex-wrap items-center justify-between gap-3 text-sm">
          <p class="text-muted-foreground">{@selected.slug}</p>
          <%= cond do %>
            <% @closure_requested? -> %>
              <p>The owner requested closure. Geared retained the data.</p>
              <.button
                id="cancel-closure"
                phx-click="cancel_closure"
                phx-value-id={@selected.id}
                data-confirm={"Cancel closure and restore access to #{@selected.name}?"}
              >Cancel closure and restore access</.button>
            <% @selected.suspended_at -> %>
              <.button
                id="reactivate"
                phx-click="reactivate"
                phx-value-id={@selected.id}
                data-confirm={"Reactivate #{@selected.name}?"}
              >Reactivate</.button>
            <% true -> %>
              <.button
                id="suspend"
                phx-click="suspend"
                phx-value-id={@selected.id}
                data-confirm={"Suspend access for #{@selected.name}?"}
              >Suspend</.button>
          <% end %>
        </div>
        <p :if={@usage && @usage.stale?} id="stale-ingestion" class="mt-4 text-sm text-warning">
          No payloads arrived in the last 48 hours. Check the agent configuration and ingest tokens with the organization administrator.
        </p>
        <p
          :if={@usage && is_nil(@usage.last_payload)}
          id="empty-ingestion"
          class="mt-4 text-sm text-muted-foreground"
        >
          No retained payloads. Check whether the organization has connected an agent.
        </p>
        <dl :if={@usage} id="usage" class="grid gap-4 py-5 text-sm sm:grid-cols-3">
          <div>
            <dt>Retained events</dt><dd class="font-semibold">{@usage.events}</dd>
          </div>
          <div>
            <dt>Retained payloads</dt><dd class="font-semibold">{@usage.payloads}</dd>
          </div>
          <div>
            <dt>Last event</dt><dd class="font-semibold">{date(@usage.last_event)}</dd>
          </div>
          <div>
            <dt>Last payload</dt><dd class="font-semibold">
              {if @usage.last_payload, do: date(@usage.last_payload), else: "None"}
            </dd>
          </div>
          <div id="payload-growth" class="sm:col-span-2">
            <dt>Weekly change in retained payloads</dt>
            <dd class="font-semibold">
              {@usage.recent} in the last 7 days, compared with {@usage.previous} in the previous 7 days
              ({if @usage.recent > @usage.previous, do: "+"}{@usage.recent - @usage.previous})
            </dd>
          </div>
        </dl>
        <p :if={!@usage} class="py-5 text-sm">Usage is unavailable during suspension.</p>
        <section :if={@usage} id="report-use" class="mb-5 space-y-2 text-sm">
          <h3 class="font-semibold">Report use</h3>
          <p :if={@activity.quiet?} id="quiet-reports" class="text-warning">
            Data arrived in the last 48 hours. Nobody opened a report in the last 7 days.
          </p>
          <p>
            First report with data · {if @activity.first,
              do: date(@activity.first),
              else: "None recorded"}
          </p>
          <p>
            Last report visit · {if @activity.last, do: date(@activity.last), else: "None recorded"}
          </p>
          <h3 class="pt-2 font-semibold">Chart use</h3>
          <div
            class="grid grid-cols-[1fr_auto_auto] gap-x-4 gap-y-1 tabular-nums"
            id="chart-usage"
            phx-update="stream"
          >
            <div id="chart-columns" class="contents text-muted-foreground">
              <span>Chart</span><span>Used</span><span>Opened details</span>
            </div>
            <div :for={{id, row} <- @streams.chart_usage} id={id} class="contents">
              <span class="break-all">{row.metric
              |> String.replace_prefix("chart:", "")
              |> String.replace("-", " ")}</span>
              <span class="text-right">{row.visits}</span>
              <span class="text-right">{row.drills}</span>
            </div>
          </div>
          <p :if={@activity.charts == []} class="text-muted-foreground">
            No chart interactions recorded.
          </p>
          <p :if={@activity.charts != []} class="text-xs text-muted-foreground">
            Each visit counts once per chart. Opening details means following a chart link.
          </p>
        </section>
        <.form for={@limit_form} id="ingest-limit" phx-submit="save_limit" class="mb-5">
          <input type="hidden" name="org_id" value={@selected.id} />
          <.input
            field={@limit_form[:ingest_requests_per_minute]}
            type="number"
            min="1"
            required
            label="Ingest requests per minute per server"
          />
          <p class="mb-3 text-sm text-muted-foreground">
            All tokens share this limit. Each token also has its own limit.
          </p>
          <.button id="save-ingest-limit" type="submit">Save limit</.button>
        </.form>
        <h3 class="text-sm font-semibold">Status history</h3>
        <div id="history" phx-update="stream" class="text-sm text-muted-foreground">
          <p id="empty-history" class="hidden only:block">No status changes.</p>
          <p :for={{id, change} <- @streams.history} id={id} class="break-words py-1">
            {String.capitalize(change.action)} by {change.actor} on {date(change.inserted_at)}.
          </p>
        </div>
      </.card>
    </Layouts.app>
    """
  end

  defp date(nil), do: "No events"
  defp date(time), do: Calendar.strftime(time, "%b %-d, %Y at %H:%M:%S UTC")
end
