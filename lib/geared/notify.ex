defmodule Geared.Notify do
  @moduledoc """
  The weekly digest, monthly budgets and budget alerts, delivered to Slack
  incoming webhooks.

  Rules:

  - A digest is due each Monday at 09:00 in the dashboard time zone. Each
    setting with its own webhook gets the digest of its team, and the
    setting without a team gets the digest of all teams.
  - A budget alert is due when the spend of the current calendar month, in
    the dashboard time zone, reaches 80% and 100% of the budget. An alert
    goes to the webhook of its team, else to the webhook for all teams.
  - A forecast alert is due once a month and team when the forecast for
    the end of the month (`Geared.Analytics.Burn`) passes the budget while
    the spend is still under the budget. It goes where the budget alerts
    go.
  - A spike alert is due at most once a day for each setting with its own
    webhook, when the spend of today is far above normal by the rule of the
    usage chart (`Geared.Analytics.Burn.spike_today/2`) and at least the
    minimum of `config :geared, :spike_alert`.
  - A tool failure alert is due at most once a day for each team, and not
    in the window of the jump (24 hours) after the last one, when a tool
    of the team fails much more often than before
    (`Geared.Analytics.Alerts.tool_failures/2`). It names each such tool.
  - A silence alert is due once for each silence of a source of a team: an
    agent and OpenTelemetry or the hook that sent enough events and then
    nothing for some time (`Geared.Analytics.Alerts.sources/2`). The
    period of the alert is the source and the time of its last event, so a
    long silence sends one message, and a source that sends again and then
    stops sends a new one.
  - The tool failure and silence alerts go to the webhook of the team,
    else to the webhook for all teams. Their gates and windows are in
    `config :geared, :tool_failure_alert` and `:silence_alert`.
  - When the org does not use teams (`Geared.Accounts.teams?/0`), the tool
    failure and silence alerts are for the whole org, with team nil. The
    team names that old tokens still send do not split them.
  - `due/1` decides which messages to send, from the settings, the spend,
    the clock and the rows in `notify_sent`. `record/3` keeps the result of
    each send. `run/1` sends the due messages and records the results.
  - A sent message gets a row in `notify_sent`, so it is not due again, also
    after a restart. A failed send leaves no row, so the message is due
    again on the next run.
  - A webhook that Slack refuses for good (see `Geared.Notify.Slack`) gets
    nothing more until it changes. After a 429, a webhook gets nothing until
    the time in `Retry-After`. In one run, the first failed send to a
    webhook stops the other sends to that webhook.
  - Only one scheduler runs, so two runs do not overlap. A crash between a
    send and its record sends that message again.
  """

  import Ecto.Query
  require Logger

  alias Geared.{Accounts, Analytics, Repo, Rollups}
  alias Geared.Analytics.{Alerts, Burn}
  alias Geared.Notify.{Digest, Setting, Slack}
  alias GearedWeb.Format

  @thresholds [80, 100]
  @spike_alert Application.compile_env!(:geared, :spike_alert)

  @doc "The settings, the one for all teams first."
  def list_settings, do: Repo.all(from s in Setting, order_by: [asc_nulls_first: s.team])

  @doc "The setting of a team (nil for all teams), or nil."
  def get_setting(team) do
    Repo.one(
      from s in Setting, where: fragment("? IS NOT DISTINCT FROM ?", s.team, type(^team, :string))
    )
  end

  def change_setting(setting \\ %Setting{}, attrs \\ %{}), do: Setting.changeset(setting, attrs)

  @doc """
  Creates or updates the setting of the team in `attrs["team"]`. A blank
  webhook keeps the stored one. The query log is off, so the webhook does
  not go to the logs.
  """
  def save_setting(attrs, now \\ DateTime.utc_now()) do
    team = if attrs["team"] in [nil, ""], do: nil, else: attrs["team"]
    changeset = Setting.changeset(get_setting(team) || %Setting{}, attrs)

    Repo.transact(fn ->
      with {:ok, setting} <- Repo.insert_or_update(changeset, log: false) do
        if Ecto.Changeset.changed?(changeset, :budget_usd),
          do: record_budget(setting.team, setting.budget_usd, now)

        {:ok, setting}
      end
    end)
  end

  def remove_webhook(%Setting{} = setting) do
    setting
    |> Ecto.Changeset.change(slack_webhook: nil, slack_error: nil, slack_retry_at: nil)
    |> Repo.update(log: false)
  end

  def delete_setting(%Setting{} = setting, now \\ DateTime.utc_now()) do
    Repo.transact(fn ->
      if setting.budget_usd, do: record_budget(setting.team, nil, now)
      Repo.delete(setting)
    end)
  end

  # Each change of a budget, so a past month keeps the budget that it had.
  defp record_budget(team, budget, now) do
    Repo.insert_all("budget_changes", [
      %{team: team, budget_usd: budget, changed_at: DateTime.truncate(now, :second)}
    ])
  end

  @doc """
  The budget against the actual spend of the last 12 calendar months, the
  current month included, from the first month with data (the first raw
  row or rollup day, because retention keeps the rollups), for each
  setting with a budget that `teams` covers (`:all` also covers the
  setting for all teams). Months and spend are in the dashboard time zone,
  as for the budget alerts.

  The budget of a month is the last change before the end of the month
  (`budget_changes`). A month that ends before the first change takes the
  first budget that Geared kept, with `assumed: true`. `kept_since` is the
  time of that first change. The difference is the actual spend minus the
  budget. The months come newest first.
  """
  def budget_months(teams, now) do
    settings =
      for %Setting{budget_usd: budget} = s <- list_settings(),
          budget,
          Analytics.Query.team_allowed?(%{teams: teams}, s.team),
          do: s

    if settings == [], do: [], else: budget_months(settings, teams, now)
  end

  defp budget_months(settings, teams, now) do
    %{rows: months} =
      Repo.query!(
        """
        SELECT to_char(m, 'YYYY-MM'), m AT TIME ZONE $2, (m + interval '1 month') AT TIME ZONE $2
        FROM generate_series(
          date_trunc('month', $1::timestamptz AT TIME ZONE $2) - interval '11 months',
          date_trunc('month', $1::timestamptz AT TIME ZONE $2), interval '1 month') m
        WHERE m = date_trunc('month', $1::timestamptz AT TIME ZONE $2)
          OR (m + interval '1 month') AT TIME ZONE $2 >
            least($3::timestamptz, (SELECT min(day) FROM session_days)::timestamp AT TIME ZONE 'UTC')
        """,
        [now, Analytics.timezone(), Analytics.first_time()]
      )

    [[_, first, _] | _] = months

    spend =
      Rollups.all(
        "session_hours",
        %{since: first, until: now, teams: teams, person: nil, agent: nil},
        """
        SELECT to_char((hour AT TIME ZONE 'UTC') AT TIME ZONE $9, 'YYYY-MM') AS month, team,
          coalesce(sum(cost), 0) AS cost
        FROM rows WHERE requests > 0 GROUP BY 1, 2
        """,
        [Analytics.timezone()],
        hours: true
      )

    changes =
      Repo.all(
        from c in "budget_changes",
          order_by: [c.changed_at, c.id],
          select: %{team: c.team, budget: c.budget_usd, at: type(c.changed_at, :utc_datetime)}
      )
      |> Enum.group_by(& &1.team)

    for s <- settings do
      rows =
        for [month, _start, stop] <- months do
          {budget, assumed} = budget_at(Map.get(changes, s.team, []), stop, s.budget_usd)

          actual =
            spend
            |> Enum.filter(
              &(&1.month == month and
                  (is_nil(s.team) or Analytics.Query.team_allowed?(%{teams: [s.team]}, &1.team)))
            )
            |> Enum.reduce(0.0, &(&1.cost + &2))

          %{
            month: month,
            budget: budget,
            assumed: assumed,
            actual: actual,
            difference: budget && actual - budget
          }
        end

      kept = List.first(Map.get(changes, s.team, []))
      %{team: s.team, months: Enum.reverse(rows), kept_since: kept && kept.at}
    end
  end

  # The budget at the end of a month: the last change before `stop`, else
  # the first change, else the budget of today.
  defp budget_at(changes, stop, current) do
    case Enum.filter(changes, &(DateTime.compare(&1.at, stop) == :lt)) do
      [] -> {(List.first(changes) || %{budget: current}).budget, true}
      before -> {List.last(before).budget, false}
    end
  end

  @doc """
  Encrypts the webhooks that are still plain URLs from before encryption
  (`Geared.Notify.EncryptedWebhook`). Returns the number of webhooks.
  """
  def encrypt_webhooks do
    ids =
      Repo.all(
        from s in "notify_settings", where: like(s.slack_webhook, "https://%"), select: s.id
      )

    for setting <- Repo.all(from s in Setting, where: s.id in ^ids) do
      setting
      |> Ecto.Changeset.change()
      |> Ecto.Changeset.force_change(:slack_webhook, setting.slack_webhook)
      |> Repo.update!(log: false)
    end

    length(ids)
  end

  @doc "Shows only the end of a webhook URL."
  def mask(nil), do: nil
  def mask(:unreadable), do: "hooks.slack.com/… (cannot decrypt)"
  def mask(webhook), do: "hooks.slack.com/…" <> String.slice(webhook, -4, 4)

  @doc """
  The digest of a team (nil for all teams) at `now`, for the 7 days to the
  newest event (`Geared.Notify.Digest`).
  """
  def digest(team, now \\ DateTime.utc_now()), do: Digest.build(team, now)

  @doc """
  Builds the digest of a team and sends it to the webhook of that setting,
  if it has one, also after a failed send. It does not count as the weekly
  digest. Returns the digest and the result of
  `Geared.Notify.Slack.classify/1`, or `:no_webhook`.
  """
  def send_test_digest(team, now \\ DateTime.utc_now()) do
    digest = digest(team, now)

    case get_setting(team) do
      %Setting{slack_webhook: webhook} = setting when is_binary(webhook) ->
        result = Slack.post(webhook, Digest.slack(digest))
        record_webhook(setting, result, now)
        {digest, result}

      _other ->
        {digest, :no_webhook}
    end
  end

  @doc "The spend of a team (nil for all teams) in the calendar month of `now`."
  def month_spend(team, now), do: team |> month_filters(now) |> Analytics.total_spend()

  # The filters of a team (nil for all teams) in the calendar month of `now`.
  defp month_filters(team, now) do
    %{
      since: clock(now).month_start,
      until: now,
      teams: if(team, do: [team], else: :all),
      person: nil,
      agent: nil
    }
  end

  @doc """
  Sends the messages that are due at `now` and records each result. The
  scheduler calls it every few minutes.
  """
  def run(now) do
    results =
      now
      |> due()
      |> Enum.group_by(& &1.webhook)
      |> Enum.flat_map(fn {webhook, messages} ->
        Enum.reduce_while(messages, [], fn message, results ->
          result = Slack.post(webhook, message.payload)
          record(message, result, now)
          results = [{message, result} | results]
          if result == :sent, do: {:cont, results}, else: {:halt, results}
        end)
      end)

    failed = for {message, result} <- results, result != :sent, do: {message, result}

    for {message, result} <- failed do
      Logger.warning(
        "Geared could not send the #{message.kind} for #{message.team || "the org"}: #{inspect(result)}"
      )
    end

    %{sent: length(results) - length(failed), failed: length(failed)}
  end

  @doc """
  The messages that are due at `now`: the digest of each setting with a
  webhook, and each budget alert whose threshold the spend of the month
  reached. A message is not due when
  `notify_sent` has it, or when its webhook may not get a message now
  (`Geared.Notify.Setting.sendable?/2`).

  Each message has the key of `notify_sent` (`kind`, `team`, `period`,
  `threshold`), the `setting` that owns the webhook, the `webhook` and the
  Slack `payload`.
  """
  def due(now) do
    clock = clock(now)
    settings = list_settings()
    global = Enum.find(settings, &is_nil(&1.team))

    # A silence alert has the silence as its period, so its rows are the
    # ones of the silences that can still pass the gate.
    silence_since = DateTime.add(now, -(Alerts.silence_config()[:baseline_days] + 1) * 86_400)

    sent =
      Repo.all(
        from s in "notify_sent",
          where:
            s.period in ^[clock.week, clock.month, clock.day] or
              (s.kind == "silence" and s.sent_at >= ^silence_since),
          select: {s.kind, s.team, s.period, s.threshold}
      )
      |> MapSet.new()

    digests =
      for %Setting{slack_webhook: webhook} = s <- settings, webhook do
        message("digest", s.team, clock.week, 0, s, fn ->
          s.team |> digest(now) |> Digest.slack()
        end)
      end

    alerts =
      for %Setting{budget_usd: budget} = s <- settings,
          budget,
          owner = if(s.slack_webhook, do: s, else: global),
          owner && owner.slack_webhook,
          spend = month_spend(s.team, now),
          threshold <- @thresholds,
          spend >= budget * threshold / 100 do
        message("budget", s.team, clock.month, threshold, owner, fn ->
          alert(s.team, budget, spend, threshold, clock.month)
        end)
      end

    # These two alerts compute their condition only when they are not sent
    # yet in their period.
    unsent? = fn kind, team, period -> not MapSet.member?(sent, {kind, team, period, 0}) end

    forecasts =
      for %Setting{budget_usd: budget} = s <- settings,
          budget,
          owner = if(s.slack_webhook, do: s, else: global),
          owner && owner.slack_webhook,
          unsent?.("forecast", s.team, clock.month),
          burn = Burn.burn(month_filters(s.team, now), now),
          burn.forecast != nil and burn.spent < budget and burn.forecast.end > budget do
        message("forecast", s.team, clock.month, 0, owner, fn ->
          forecast_alert(s.team, budget, burn, clock.month)
        end)
      end

    spikes =
      for %Setting{slack_webhook: webhook} = s <- settings,
          webhook,
          unsent?.("spike", s.team, clock.day),
          spike = Burn.spike_today(month_filters(s.team, now), now),
          spike != nil and spike.cost >= @spike_alert[:min_usd] do
        message("spike", s.team, clock.day, 0, s, fn -> spike_alert(s.team, spike) end)
      end

    # The tool failure and silence alerts of a team go to the webhook of the
    # team, else to the webhook for all teams, as the budget alerts do. The
    # rows of sessions without a team go to the webhook for all teams.
    owner = fn team ->
      own = team && Enum.find(settings, &(&1.team == team and &1.slack_webhook))
      own || (global && global.slack_webhook && global)
    end

    # Without a webhook, no query runs. Without teams, the alerts are for
    # the whole org.
    webhooks? = Enum.any?(settings, & &1.slack_webhook)
    by = if webhooks? and Accounts.teams?(), do: :team, else: :org
    jumps = if webhooks?, do: Alerts.tool_failures(%{teams: :all}, now, by), else: []
    sources = if webhooks?, do: Alerts.sources(%{teams: :all}, now, by), else: []

    # The window of a jump is longer than the part of a day after it, so a
    # team that got a tool failure alert in the window gets no other one.
    muted =
      if jumps == [],
        do: MapSet.new(),
        else: recent_teams("tool_failures", Alerts.tool_config()[:window_hours], now)

    tools =
      for {team, rows} <- jumps |> Enum.filter(& &1.jump) |> Enum.group_by(& &1.team),
          o = owner.(team),
          o,
          unsent?.("tool_failures", team, clock.day),
          not MapSet.member?(muted, team) do
        message("tool_failures", team, clock.day, 0, o, fn -> tool_alert(team, rows, by) end)
      end

    silences =
      for source <- sources,
          source.silent,
          o = owner.(source.team),
          o do
        message("silence", source.team, silence_period(source), 0, o, fn ->
          silence_alert(source, by)
        end)
      end

    for m <- digests ++ alerts ++ forecasts ++ spikes ++ tools ++ silences,
        Setting.sendable?(m.setting, now),
        not MapSet.member?(sent, {m.kind, m.team, m.period, m.threshold}) do
      Map.update!(m, :payload, & &1.())
    end
  end

  # The teams with a sent message of `kind` in the last `hours`.
  defp recent_teams(kind, hours, now) do
    since = DateTime.add(now, -hours * 3600)

    Repo.all(
      from s in "notify_sent", where: s.kind == ^kind and s.sent_at > ^since, select: s.team
    )
    |> MapSet.new()
  end

  defp message(kind, team, period, threshold, setting, payload) do
    %{
      kind: kind,
      team: team,
      period: period,
      threshold: threshold,
      setting: setting,
      webhook: setting.slack_webhook,
      payload: payload
    }
  end

  @doc """
  Records the result of the send of a due message. A sent message gets its
  row in `notify_sent`. The setting that owns the webhook keeps the result:
  a permanent error stops the webhook, and a `Retry-After` delays it.
  """
  def record(message, result, now) do
    if result == :sent do
      row = Map.take(message, [:kind, :team, :period, :threshold])

      Repo.insert_all("notify_sent", [Map.put(row, :sent_at, DateTime.truncate(now, :second))],
        on_conflict: :nothing
      )
    end

    record_webhook(message.setting, result, now)
  end

  # Only a sent message clears a permanent error, so a failed test digest
  # to a refused webhook keeps the error.
  defp record_webhook(%Setting{id: id}, result, now) do
    changes =
      case result do
        :sent ->
          [slack_error: nil, slack_retry_at: nil]

        {:permanent, reason} ->
          [slack_error: reason, slack_retry_at: nil]

        {:retry, _reason, seconds} when is_integer(seconds) ->
          [slack_retry_at: now |> DateTime.add(seconds) |> DateTime.truncate(:second)]

        {:retry, _reason, nil} ->
          [slack_retry_at: nil]
      end

    Repo.update_all(from(s in Setting, where: s.id == ^id), set: changes)
    :ok
  end

  defp alert(team, budget, spend, threshold, month) do
    payload(
      team,
      "Budget alert: #{who(team)} spent #{usd(spend)} of the #{usd(budget)} budget for #{month}, #{round(spend / budget * 100)}%. The #{threshold}% limit is passed."
    )
  end

  defp forecast_alert(team, budget, burn, month) do
    payload(
      team,
      "Forecast alert: #{who(team)} will spend about #{usd(burn.forecast.end)} in #{month} (80% range #{usd(burn.forecast.low)} to #{usd(burn.forecast.high)}). The budget is #{usd(budget)}. The spend so far is #{usd(burn.spent)}."
    )
  end

  defp spike_alert(team, spike) do
    payload(
      team,
      "Spike alert: #{who(team)} spent #{usd(spike.cost)} today, #{Date.to_iso8601(spike.day)}. That is #{Float.round(spike.cost / spike.median, 1)} times the median day of the 14 days before (#{usd(spike.median)})."
    )
  end

  defp tool_alert(team, rows, by) do
    c = Alerts.tool_config()

    lines =
      Enum.map_join(rows, " ", fn r ->
        "#{r.tool} failed #{pct(r.rate)} of #{r.calls} calls in the last #{c[:window_hours]} hours, up from #{pct(r.before_rate)} of #{r.before_calls} calls in the #{c[:baseline_days]} days before."
      end)

    link =
      case rows do
        [r] ->
          {"/sessions", [tool_error: r.tool], "Open the sessions with failed #{r.tool} calls"}

        _ ->
          {"/toolset", [], "Open the toolset page"}
      end

    payload(team, "Tool failure alert: #{rows_who(team, by)}: #{lines}", link, "24h")
  end

  # A silence is one period: the source and the time of its last event. A
  # source that sends again and then stops is a new silence.
  defp silence_period(s),
    do: "#{s.agent} #{s.source} #{s.last |> DateTime.truncate(:second) |> DateTime.to_iso8601()}"

  defp silence_alert(s, by) do
    source = if s.source == "hook", do: "hook", else: "OpenTelemetry"

    payload(
      s.team,
      "Silence alert: #{rows_who(s.team, by)}: #{Format.agent_label(s.agent)} sent no #{source} events since #{Calendar.strftime(s.last, "%Y-%m-%d %H:%M")} UTC, after #{s.events} events in the #{Alerts.silence_config()[:baseline_days]} days before. Check the agent setup on the machines that sent these events.",
      {"/data-health", [], "Open the data health page"},
      "7d"
    )
  end

  # The setting without a team covers the whole org.
  defp who(nil), do: "The org"
  defp who(team), do: "Team #{team}"

  # A tool failure or silence alert has the whole org, one team, or the
  # sessions without a team.
  defp rows_who(_team, :org), do: "The org"
  defp rows_who(nil, :team), do: "Sessions without a team"
  defp rows_who(team, :team), do: who(team)

  defp pct(share), do: "#{round(share * 100)}%"

  # The Slack message of an alert, with a link `{path, dims, label}` to a
  # page of the team for `range`.
  defp payload(
         team,
         text,
         {path, dims, label} \\ {"/spend", [], "Open the spend page"},
         range \\ "30d"
       ) do
    query =
      URI.encode_query(Enum.reject([range: range, team: team] ++ dims, &is_nil(elem(&1, 1))))

    url = GearedWeb.Endpoint.url() <> path <> "?" <> query

    %{
      text: text <> " " <> url,
      blocks: [
        %{
          type: "section",
          text: %{type: "mrkdwn", text: "#{Digest.escape(text)}\n<#{url}|#{label}>"}
        }
      ]
    }
  end

  defp usd(n), do: Format.usd(n)

  # The digest week (the date of the last Monday 09:00) and the month of
  # `now`, in the dashboard time zone. Postgres converts the times, so
  # Geared needs no time zone database.
  defp clock(now) do
    %{rows: [[week, month, month_start, day]]} =
      Repo.query!(
        """
        SELECT to_char(slot, 'YYYY-MM-DD'), to_char(l, 'YYYY-MM'), date_trunc('month', l) AT TIME ZONE $2,
          to_char(l, 'YYYY-MM-DD')
        FROM (SELECT $1::timestamptz AT TIME ZONE $2 AS l) t,
          LATERAL (SELECT date_trunc('week', l - interval '9 hours') + interval '9 hours' AS slot) s
        """,
        [now, Analytics.timezone()]
      )

    %{week: week, month: month, month_start: month_start, day: day}
  end

  @doc """
  Sends a message by email. The mailer comes with login, which is built
  separately, so this function is the place to wire it later.
  """
  def email(_message), do: {:error, :not_configured}
end
