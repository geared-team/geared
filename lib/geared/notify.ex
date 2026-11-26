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
  - Each sent message has a row in `notify_sent`. The row and the send are
    in one transaction, so a message is sent once, also after a restart,
    and a failed send is tried again on the next run.
  """

  import Ecto.Query
  require Logger

  alias Geared.{Analytics, Repo}
  alias Geared.Notify.{Digest, Setting, Slack}

  @thresholds [80, 100]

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
  def save_setting(attrs) do
    team = if attrs["team"] in [nil, ""], do: nil, else: attrs["team"]

    (get_setting(team) || %Setting{})
    |> Setting.changeset(attrs)
    |> Repo.insert_or_update(log: false)
  end

  def remove_webhook(%Setting{} = setting) do
    setting |> Ecto.Changeset.change(slack_webhook: nil) |> Repo.update(log: false)
  end

  def delete_setting(%Setting{} = setting), do: Repo.delete(setting)

  @doc "Shows only the end of a webhook URL."
  def mask(nil), do: nil
  def mask(webhook), do: "hooks.slack.com/…" <> String.slice(webhook, -4, 4)

  @doc "The digest of a team (nil for all teams) for the 7 days before `now`."
  def digest(team, now \\ DateTime.utc_now()), do: Digest.build(team, now)

  @doc """
  Builds the digest of a team and sends it to the webhook of that setting,
  if it has one. It does not count as the weekly digest. Returns the digest
  and `:ok`, `:no_webhook` or `{:error, reason}`.
  """
  def send_test_digest(team) do
    digest = digest(team)

    result =
      case get_setting(team) do
        %Setting{slack_webhook: webhook} when is_binary(webhook) ->
          Slack.post(webhook, Digest.slack(digest))

        _other ->
          :no_webhook
      end

    {digest, result}
  end

  @doc "The spend of a team (nil for all teams) in the calendar month of `now`."
  def month_spend(team, now) do
    clock = clock(now)

    Analytics.total_spend(%{
      since: clock.month_start,
      until: now,
      teams: if(team, do: [team], else: :all),
      person: nil,
      agent: nil
    })
  end

  @doc """
  Sends the digests and budget alerts that are due at `now` and were not
  sent yet. The scheduler calls it every few minutes.
  """
  def run(now) do
    clock = clock(now)
    settings = list_settings()
    global = Enum.find(settings, &is_nil(&1.team))

    digests =
      for %Setting{slack_webhook: webhook} = s <- settings, webhook do
        once(
          %{kind: "digest", team: s.team, period: clock.week, threshold: 0},
          webhook,
          now,
          fn ->
            s.team |> digest(now) |> Digest.slack()
          end
        )
      end

    alerts =
      for %Setting{budget_usd: budget} = s <- settings,
          budget,
          webhook = s.slack_webhook || (global && global.slack_webhook),
          spend = month_spend(s.team, now),
          threshold <- @thresholds,
          spend >= budget * threshold / 100 do
        key = %{kind: "budget", team: s.team, period: clock.month, threshold: threshold}
        once(key, webhook, now, fn -> alert(s.team, budget, spend, threshold, clock.month) end)
      end

    results = digests ++ alerts

    for {:error, key, reason} <- results do
      Logger.warning(
        "Geared could not send the #{key.kind} for #{key.team || "all teams"}: #{inspect(reason)}"
      )
    end

    %{
      sent: Enum.count(results, &(&1 == :sent)),
      failed: Enum.count(results, &match?({:error, _, _}, &1))
    }
  end

  # Claims the message in `notify_sent` and sends it in one transaction. A
  # second claim of the same key inserts nothing, so it sends nothing. A
  # failed send rolls the claim back.
  defp once(key, webhook, now, payload) do
    row = Map.put(key, :sent_at, DateTime.truncate(now, :second))

    Repo.transact(fn ->
      case Repo.insert_all("notify_sent", [row], on_conflict: :nothing) do
        {1, _} -> with :ok <- Slack.post(webhook, payload.()), do: {:ok, :sent}
        {0, _} -> {:ok, :already_sent}
      end
    end)
    |> case do
      {:ok, result} -> result
      {:error, reason} -> {:error, key, reason}
    end
  end

  defp alert(team, budget, spend, threshold, month) do
    query = URI.encode_query(Enum.reject([range: "30d", team: team], &is_nil(elem(&1, 1))))
    url = GearedWeb.Endpoint.url() <> "/usage?" <> query
    who = if team, do: "Team #{team}", else: "All teams"

    text =
      "Budget alert: #{who} spent #{usd(spend)} of the #{usd(budget)} budget for #{month}, #{round(spend / budget * 100)}%. The #{threshold}% limit is passed."

    %{
      text: text <> " " <> url,
      blocks: [
        %{
          type: "section",
          text: %{type: "mrkdwn", text: "#{Digest.escape(text)}\n<#{url}|Open the usage page>"}
        }
      ]
    }
  end

  defp usd(n), do: GearedWeb.Format.usd(n)

  # The digest week (the date of the last Monday 09:00) and the month of
  # `now`, in the dashboard time zone. Postgres converts the times, so
  # Geared needs no time zone database.
  defp clock(now) do
    %{rows: [[week, month, month_start]]} =
      Repo.query!(
        """
        SELECT to_char(slot, 'YYYY-MM-DD'), to_char(l, 'YYYY-MM'), date_trunc('month', l) AT TIME ZONE $2
        FROM (SELECT $1::timestamptz AT TIME ZONE $2 AS l) t,
          LATERAL (SELECT date_trunc('week', l - interval '9 hours') + interval '9 hours' AS slot) s
        """,
        [now, Analytics.timezone()]
      )

    %{week: week, month: month, month_start: month_start}
  end

  @doc """
  Sends a message by email. The mailer comes with login, which is built
  separately, so this function is the place to wire it later.
  """
  def email(_message), do: {:error, :not_configured}
end
