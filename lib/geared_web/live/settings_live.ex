defmodule GearedWeb.SettingsLive do
  @moduledoc """
  Monthly budgets and Slack webhooks for all spend and, when the org uses
  teams, for each team, a
  button that builds and sends a test digest, and the paid seats of each
  agent, and how long Geared keeps raw rows. The page never shows a stored
  webhook URL, only its end.
  """

  use GearedWeb, :live_view

  alias Geared.{Accounts, Analytics, Holidays, Notify, Retention, Seats}

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(digest: nil, seats_form: to_form(Seats.change(), as: :seats))
     |> reset_form()
     |> retention_form()
     |> region_form(Holidays.setting())
     |> load()}
  end

  @impl true
  def handle_event("validate_region", %{"region" => params}, socket) do
    # A new country starts without a state.
    params =
      if params["country"] == socket.assigns.region_form[:country].value,
        do: params,
        else: Map.put(params, "state", "")

    changeset = Holidays.change_setting(Holidays.setting(), params)
    {:noreply, assign(socket, region_form: to_form(changeset, action: :validate, as: :region))}
  end

  def handle_event("save_region", %{"region" => params}, socket) do
    case Holidays.save_setting(params) do
      {:ok, setting} ->
        {:noreply,
         socket |> put_flash(:info, "Saved the holiday region.") |> region_form(setting)}

      {:error, changeset} ->
        {:noreply, assign(socket, region_form: to_form(changeset, action: :insert, as: :region))}
    end
  end

  def handle_event("validate_retention", %{"retention" => params}, socket) do
    changeset = Retention.change_setting(Retention.setting(), params)

    {:noreply,
     assign(socket, retention_form: to_form(changeset, action: :validate, as: :retention))}
  end

  def handle_event("save_retention", %{"retention" => params}, socket) do
    case Retention.save_setting(params) do
      {:ok, _setting} ->
        {:noreply, socket |> put_flash(:info, "Saved the retention setting.") |> retention_form()}

      {:error, changeset} ->
        {:noreply,
         assign(socket, retention_form: to_form(changeset, action: :insert, as: :retention))}
    end
  end

  def handle_event("validate_seats", %{"seats" => params}, socket) do
    form = params |> Seats.change() |> Map.put(:action, :validate) |> to_form(as: :seats)
    {:noreply, assign(socket, seats_form: form)}
  end

  def handle_event("save_seats", %{"seats" => params}, socket) do
    case Seats.save(params) do
      {:ok, _counts} ->
        {:noreply,
         socket
         |> put_flash(:info, "Saved the seats.")
         |> assign(seats_form: to_form(Seats.change(), as: :seats))}

      {:error, changeset} ->
        {:noreply, assign(socket, seats_form: to_form(changeset, as: :seats))}
    end
  end

  def handle_event("validate", %{"setting" => params}, socket) do
    changeset = Notify.change_setting(%Notify.Setting{}, params)
    {:noreply, assign(socket, form: to_form(changeset, action: :validate))}
  end

  def handle_event("save", %{"setting" => params}, socket) do
    case Notify.save_setting(params) do
      {:ok, setting} ->
        {:noreply,
         socket
         |> put_flash(:info, "Saved the setting for #{label(setting.team)}.")
         |> reset_form()
         |> load()}

      {:error, changeset} ->
        {:noreply, assign(socket, form: to_form(changeset, action: :insert))}
    end
  end

  def handle_event("edit", %{"team" => team}, socket) do
    setting = Notify.get_setting(blank(team))

    params = %{
      "team" => team,
      "budget_usd" =>
        setting.budget_usd && :erlang.float_to_binary(setting.budget_usd, decimals: 2)
    }

    {:noreply, assign(socket, form: to_form(Notify.change_setting(%Notify.Setting{}, params)))}
  end

  def handle_event("remove_webhook", %{"team" => team}, socket) do
    {:ok, _} = team |> blank() |> Notify.get_setting() |> Notify.remove_webhook()

    {:noreply,
     socket |> put_flash(:info, "Removed the webhook of #{label(blank(team))}.") |> load()}
  end

  def handle_event("delete", %{"team" => team}, socket) do
    {:ok, _} = team |> blank() |> Notify.get_setting() |> Notify.delete_setting()

    {:noreply,
     socket |> put_flash(:info, "Deleted the setting of #{label(blank(team))}.") |> load()}
  end

  def handle_event("test_digest", %{"team" => team}, socket) do
    {digest, result} = Notify.send_test_digest(blank(team))

    socket =
      case result do
        :sent ->
          put_flash(socket, :info, "Sent the test digest to Slack.")

        :no_webhook ->
          put_flash(
            socket,
            :info,
            "Built the test digest. No webhook is set, so Geared sent nothing."
          )

        {:permanent, reason} ->
          put_flash(socket, :error, "Slack refused the webhook: #{reason}. Save a new webhook.")

        {:retry, reason, _seconds} ->
          put_flash(
            socket,
            :error,
            "Slack did not accept the digest: #{reason}. Try again later."
          )
      end

    {:noreply, socket |> assign(digest: digest) |> load()}
  end

  defp load(socket) do
    now = DateTime.utc_now()
    settings = Notify.list_settings()

    rows =
      for s <- settings do
        %{
          setting: s,
          spend: s.budget_usd && Notify.month_spend(s.team, now),
          webhook: Notify.mask(s.slack_webhook),
          webhook_error: Geared.Notify.Setting.webhook_error(s)
        }
      end

    # The teams that have a setting, so each row stays editable, and the
    # teams of the data when the org uses teams.
    data_teams = if Accounts.teams?(), do: Analytics.teams(), else: []
    teams = Enum.uniq(data_teams ++ Enum.reject(Enum.map(settings, & &1.team), &is_nil/1))

    assign(socket, rows: rows, teams: Enum.sort(teams))
  end

  defp retention_form(socket) do
    setting = Retention.setting()

    assign(socket,
      retention_days: setting.raw_days,
      retention_form: to_form(Retention.change_setting(setting), as: :retention)
    )
  end

  defp region_form(socket, setting) do
    assign(socket,
      region: Holidays.label(setting),
      region_form: to_form(Holidays.change_setting(setting), as: :region)
    )
  end

  defp tool_alert, do: Geared.Analytics.Alerts.tool_config()
  defp silence_alert, do: Geared.Analytics.Alerts.silence_config()

  defp reset_form(socket),
    do: assign(socket, form: to_form(Notify.change_setting(%Notify.Setting{}, %{})))

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path={~p"/settings"}>
      <.page_header eyebrow="Settings">
        Digest and budgets
        <:subtitle>
          Geared sends a weekly digest to Slack each Monday at 09:00, and an alert when a team passes 80% and 100% of its monthly budget. It also sends one alert a month when the forecast for the month passes the budget, and at most one alert a day when the spend of the day is far above normal and at least {usd(
            Application.get_env(:geared, :spike_alert)[:min_usd]
          )}. A team gets at most one alert in {tool_alert()[:window_hours]} hours when a tool fails {tool_alert()[
            :min_points
          ]} or more percentage points more often in the last {tool_alert()[
            :window_hours
          ]} hours than in the {tool_alert()[:baseline_days]} days before, with at least {tool_alert()[
            :min_calls
          ]} calls in both and {tool_alert()[:min_failures]} failures. A team also gets one alert when an agent stops sending OpenTelemetry or hook events for {silence_alert()[
            :silent_hours
          ]} hours, after at least {silence_alert()[:min_events]} events in the {silence_alert()[
            :baseline_days
          ]} days before. Times are in the {Analytics.timezone()} time zone.
        </:subtitle>
        <:actions>
          <.button
            id="test-digest"
            phx-click="test_digest"
            phx-value-team=""
            phx-disable-with="Building…"
          >
            <.icon name="hero-paper-airplane-micro" /> Send a test digest
          </.button>
        </:actions>
      </.page_header>

      <.card id="settings" title="Budgets and Slack webhooks">
        <div class="overflow-x-auto">
          <table :if={@rows != []} class="w-full text-sm">
            <thead>
              <tr>
                <.th>Team</.th>
                <.th numeric>Budget, USD</.th>
                <.th numeric>Spent this month</.th>
                <.th>Slack webhook</.th>
                <.th numeric>Actions</.th>
              </tr>
            </thead>
            <tbody>
              <tr
                :for={row <- @rows}
                id={"setting-#{row.setting.id}"}
                class="border-t border-border"
              >
                <td class="py-2.5 pr-4">{label(row.setting.team)}</td>
                <td class="py-2.5 pr-4 text-right text-xs tabular-nums">
                  {if row.setting.budget_usd, do: usd(row.setting.budget_usd), else: "–"}
                </td>
                <td class="py-2.5 pr-4 text-right text-xs tabular-nums">
                  <span :if={row.spend} class={spend_tone(row.spend, row.setting.budget_usd)}>
                    {usd(row.spend)} · {round(row.spend / row.setting.budget_usd * 100)}%
                  </span>
                  <span :if={!row.spend}>–</span>
                </td>
                <td class="py-2.5 pr-4 text-xs text-muted-foreground">
                  {row.webhook || "–"}
                  <p
                    :if={row.webhook && row.webhook_error}
                    id={"webhook-error-#{row.setting.id}"}
                    class="mt-1 text-destructive"
                  >
                    {row.webhook_error} Geared sends nothing to it. Save a new webhook.
                  </p>
                </td>
                <td class="py-2.5">
                  <div class="flex flex-wrap justify-end gap-1">
                    <.button variant="ghost" phx-click="edit" phx-value-team={row.setting.team || ""}>
                      Edit
                    </.button>
                    <.button
                      id={"test-digest-#{row.setting.id}"}
                      variant="ghost"
                      phx-click="test_digest"
                      phx-value-team={row.setting.team || ""}
                      phx-disable-with="Building…"
                    >
                      Test digest
                    </.button>
                    <.button
                      :if={row.webhook}
                      variant="ghost"
                      phx-click="remove_webhook"
                      phx-value-team={row.setting.team || ""}
                      data-confirm="Remove this webhook?"
                    >
                      Remove webhook
                    </.button>
                    <.button
                      variant="ghost"
                      phx-click="delete"
                      phx-value-team={row.setting.team || ""}
                      data-confirm="Delete this setting?"
                    >
                      Delete
                    </.button>
                  </div>
                </td>
              </tr>
            </tbody>
          </table>
        </div>
        <.empty :if={@rows == []}>No budget or webhook yet. Add one below.</.empty>
        <p class="mt-3 text-xs text-muted-foreground">
          Spend is the cost of all model requests in the calendar month, as on the home page. The digest of a team goes to the webhook of that team. A budget alert goes to the webhook of its team, else to the webhook for all teams.
        </p>
      </.card>

      <div class="grid gap-3 lg:grid-cols-2">
        <.card id="setting-form-card" title="Add or change a setting">
          <.form for={@form} id="setting-form" phx-change="validate" phx-submit="save">
            <div :if={@teams != []} class="mb-2">
              <label for="setting-team" class="block">
                <span class="mb-1.5 block text-[11px] font-semibold uppercase tracking-[0.08em] text-muted-foreground">
                  Team
                </span>
                <select
                  id="setting-team"
                  name={@form[:team].name}
                  class="w-full rounded-lg border border-input bg-card px-3 py-2 text-sm outline-none transition placeholder:text-muted-foreground focus:border-ring focus:glow"
                >
                  <option value="">All teams</option>
                  <option :for={team <- @teams} value={team} selected={@form[:team].value == team}>
                    {team}
                  </option>
                </select>
              </label>
            </div>
            <.input
              field={@form[:budget_usd]}
              type="number"
              step="0.01"
              min="0"
              label="Monthly budget, USD"
              placeholder="No budget"
            />
            <.input
              field={@form[:slack_webhook]}
              value={@form.params["slack_webhook"]}
              type="password"
              autocomplete="off"
              label="Slack incoming webhook URL"
              placeholder={webhook_hint(@rows, @form[:team].value)}
            />
            <.button type="submit" variant="primary" class="mt-2" phx-disable-with="Saving…">
              Save
            </.button>
          </.form>
        </.card>

        <.card id="digest-preview" title="Test digest">
          <div :if={@digest} class="space-y-4">
            <p class="font-medium">{@digest.title}</p>
            <div :for={a <- @digest.answers} class="text-sm">
              <p class="text-[11px] font-semibold uppercase tracking-[0.1em] text-accent-ink">
                {a.label} · {a.value}
                <.change :if={a.change} change={a.change} />
              </p>
              <p class="mt-1">{a.sentence}</p>
            </div>
            <ul class="divide-y divide-border text-sm">
              <li :for={f <- @digest.findings} class="py-2">
                <p class="font-medium">{f.title}</p>
                <p class="text-muted-foreground">{f.detail}</p>
              </li>
            </ul>
            <.empty :if={@digest.findings == []}>Nothing to trim this week.</.empty>
          </div>
          <.empty :if={!@digest}>
            Press "Send a test digest" to see the digest that Geared sends on Monday.
          </.empty>
        </.card>
      </div>

      <.card id="holiday-region" title="Public holidays">
        <.form
          for={@region_form}
          id="region-form"
          phx-change="validate_region"
          phx-submit="save_region"
          class="grid max-w-xl gap-x-3 sm:grid-cols-2"
        >
          <.input
            field={@region_form[:country]}
            type="select"
            label="Country"
            options={[{"No region", ""} | Holidays.countries()]}
          />
          <.input
            field={@region_form[:state]}
            type="select"
            label="State"
            options={[{"All of the country", ""} | Holidays.states(@region_form[:country].value)]}
            disabled={Holidays.states(@region_form[:country].value) == []}
          />
          <div>
            <.button id="region-save" type="submit" variant="primary" phx-disable-with="Saving…">
              Save
            </.button>
          </div>
        </.form>
        <p id="region-state" class="mt-3 text-xs text-muted-foreground">
          {if @region,
            do: "The forecast on the usage page uses the public holidays of #{@region}.",
            else: "No holiday region. The forecast counts public holidays as normal days."} With a region, a past holiday counts as a normal day of the same weekday. A holiday in the rest of the month costs as much as a past holiday. This setting is for the whole install.
        </p>
      </.card>

      <.card id="retention" title="Raw data retention">
        <.form
          for={@retention_form}
          id="retention-form"
          phx-change="validate_retention"
          phx-submit="save_retention"
          class="max-w-sm"
        >
          <.input
            field={@retention_form[:raw_days]}
            type="number"
            min="32"
            step="1"
            label="Keep raw rows for this many days"
            placeholder="Keep every row"
          />
          <.button
            id="retention-save"
            type="submit"
            variant="primary"
            class="mt-2"
            phx-disable-with="Saving…"
            data-confirm="Geared deletes raw rows older than the limit, once an hour. Deleted rows cannot come back."
          >
            Save
          </.button>
        </.form>
        <p id="retention-state" class="mt-3 text-xs text-muted-foreground">
          {if @retention_days,
            do:
              "Geared deletes events, metric points and payloads older than #{@retention_days} days, once an hour.",
            else: "Geared keeps every raw row."} The links between sessions and pull requests, and the pull requests, stay. A range that starts before the limit shows only the rows that are left. Leave the field blank to keep every row. The minimum is 32 days, because a budget alert needs the spend of the whole month.
        </p>
      </.card>

      <.card id="seats" title="Paid seats">
        <.form
          for={@seats_form}
          id="seats-form"
          phx-change="validate_seats"
          phx-submit="save_seats"
        >
          <div class="grid gap-x-3 sm:grid-cols-3 lg:grid-cols-5">
            <.input
              :for={agent <- Seats.agents()}
              field={@seats_form[String.to_existing_atom(agent)]}
              type="number"
              min="0"
              step="1"
              label={agent_label(agent)}
              placeholder="No seats"
            />
          </div>
          <.button type="submit" variant="primary" class="mt-2" phx-disable-with="Saving…">
            Save seats
          </.button>
        </.form>
        <p class="mt-3 text-xs text-muted-foreground">
          The number of paid seats of each agent, for the whole organization. The people page compares them with the people who used each agent in the last 30 days. Leave a field blank for an agent without seats.
        </p>
      </.card>
    </Layouts.app>
    """
  end

  defp webhook_hint(rows, team) do
    team = blank(team)

    case Enum.find(rows, &(&1.setting.team == team)) do
      %{webhook: masked} when is_binary(masked) -> "Stored: #{masked}. Leave blank to keep it."
      _other -> "https://hooks.slack.com/services/…"
    end
  end

  defp spend_tone(spend, budget) when spend >= budget, do: "text-destructive"
  defp spend_tone(spend, budget) when spend >= budget * 0.8, do: "text-warning"
  defp spend_tone(_spend, _budget), do: nil

  defp label(nil), do: "All teams"
  defp label(team), do: team

  defp blank(""), do: nil
  defp blank(team), do: team
end
