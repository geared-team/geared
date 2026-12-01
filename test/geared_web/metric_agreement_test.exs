defmodule GearedWeb.MetricAgreementTest do
  use GearedWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Geared.{Fixtures, Ingest}

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => v}}

  defp record(session, person, name, time, extra) do
    %{
      "timeUnixNano" => "#{DateTime.to_unix(time, :nanosecond)}",
      "body" => %{"stringValue" => "claude_code.#{name}"},
      "attributes" => [attr("session.id", session), attr("user.email", person)] ++ extra
    }
  end

  defp logs(team, records) do
    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", team)]},
          "scopeLogs" => [%{"logRecords" => records}]
        }
      ]
    })
  end

  defp request(session, person, time, cost, extra \\ []) do
    record(session, person, "api_request", time, [
      attr("request_id", "#{session}-#{DateTime.to_unix(time)}"),
      attr("cost_usd", "#{cost}")
      | extra
    ])
  end

  defp prompt(session, person, time),
    do: record(session, person, "user_prompt", time, [attr("prompt_length", "120")])

  defp approval(session, person, time, tool) do
    record(session, person, "tool_decision", time, [
      attr("tool_name", tool),
      attr("tool_use_id", "#{session}-#{tool}"),
      attr("decision", "accept"),
      attr("source", "user_temporary")
    ])
  end

  # The session links an agent pull request that merges 2 hours later.
  # Pull request 1 is reverted an hour after its merge, so it is an escaped
  # delivery by the merge rule.
  defp merged_pr(session, team, number, at) do
    url = "https://github.com/acme/#{team}/pull/#{number}"

    Ingest.hook(
      %{
        "session_id" => session,
        "tool_use_id" => "#{session}-pr",
        "tool_input" => %{"command" => "gh pr create --fill"},
        "tool_response" => %{"stdout" => url}
      },
      %{
        "x-geared-agent" => "claude_code",
        "x-geared-time" => "#{DateTime.to_unix(DateTime.add(at, 300), :millisecond)}"
      }
    )

    Fixtures.pull_request!(%{
      url: url,
      repo: "acme/#{team}",
      number: number,
      state: "merged",
      additions: 40,
      deletions: 10,
      opened_at: DateTime.add(at, 900),
      merged_at: DateTime.add(at, 7200),
      closed_at: DateTime.add(at, 7200),
      reverted_at: if(number == 1, do: DateTime.truncate(DateTime.add(at, 10_800), :second)),
      synced_at: DateTime.utc_now(:second)
    })
  end

  # Two teams with one interactive session on each of the last 15 days, so
  # both 7-day windows of the digest have days to resample. Each session has
  # two prompts, spend, an approval by hand inside its first turn and a
  # merged pull request. Every third day also has an autonomous session
  # (`claude -p`) with a merged pull request. Two approvals by hand are
  # outside the turn count: a plan approval and an approval before the first
  # prompt of its session. /permissions counts both, so a page that counts
  # approvals from the turn table shows 2 fewer.
  defp seed(now) do
    for day <- 1..15,
        {team, person, n} <- [{"platform", "ana@acme.dev", 0}, {"mobile", "bo@acme.dev", 1}] do
      at = DateTime.add(now, -day * 86_400 + n * 1800)
      id = "#{team}-#{day}"

      logs(team, [
        prompt(id, person, at),
        request(id, person, DateTime.add(at, 60), 1.0 + day / 10),
        approval(id, person, DateTime.add(at, 120), "Bash"),
        prompt(id, person, DateTime.add(at, 300 + day * 60)),
        request(id, person, DateTime.add(at, 360 + day * 60), 0.5)
      ])

      merged_pr(id, team, 100 * n + day, at)

      if rem(day, 3) == 0 do
        auto = "#{id}-auto"
        logs(team, [request(auto, person, at, 0.75, [attr("query_source", "sdk")])])
        merged_pr(auto, team, 1000 + 100 * n + day, at)
      end
    end

    at = DateTime.add(now, -3600)

    logs("platform", [
      prompt("plan", "ana@acme.dev", at),
      approval("plan", "ana@acme.dev", DateTime.add(at, 30), "ExitPlanMode"),
      approval("early", "ana@acme.dev", at, "Bash"),
      prompt("early", "ana@acme.dev", DateTime.add(at, 60)),
      request("early", "ana@acme.dev", DateTime.add(at, 90), 0.25)
    ])
  end

  defp text(view, selector), do: view |> element(selector) |> render() |> strip()

  defp strip(html),
    do: html |> LazyHTML.from_fragment() |> LazyHTML.text() |> String.replace(~r/\s+/, " ")

  defp number(text, regex) do
    [n] = Regex.run(regex, text, capture: :all_but_first)
    n |> String.replace(",", "") |> String.to_integer()
  end

  # The cell of `metric` in the metrics table of the Copy as text of home.
  defp copied(view, metric) do
    markdown =
      view |> element("#home-markdown") |> render() |> LazyHTML.from_fragment() |> LazyHTML.text()

    label = metric |> GearedWeb.Metrics.label() |> String.replace("|", "\\|") |> Regex.escape()
    [cell] = Regex.run(~r/^\| #{label} \| (.*) \|$/m, markdown, capture: :all_but_first)
    cell
  end

  defp money(text, regex) do
    [n] = Regex.run(regex, text, capture: :all_but_first)
    n |> String.replace(",", "") |> String.to_float()
  end

  test "the pages agree on the shared metrics of one seed, with labels from the registry",
       %{conn: conn} do
    seed(DateTime.utc_now(:second))
    # The by-team view of home shows once an admin made teams.
    for team <- ~w(platform mobile), do: {:ok, _} = Geared.Accounts.create_team(%{name: team})

    {:ok, home, _} = live(conn, ~p"/?range=30d")
    {:ok, attention, _} = live(conn, ~p"/attention?range=30d")
    {:ok, permissions, _} = live(conn, ~p"/permissions?range=30d")
    {:ok, usage, _} = live(conn, ~p"/spend?range=30d")
    {:ok, context, _} = live(conn, ~p"/context?range=30d")
    {:ok, delivery, _} = live(conn, ~p"/delivery?range=30d")
    # The money cards of /usage and the attention cards of /attention load
    # after the page.
    render_async(attention, 5_000)
    render_async(usage, 5_000)

    approvals = number(text(permissions, "#answer-text"), ~r/People approved ([\d,]+) tool/)
    assert approvals == 32

    assert number(
             text(attention, "#attention"),
             ~r/Approvals by hand (?:[\d.]+ \/ session )?([\d,]+)/
           ) == approvals

    assert number(text(attention, "#attention-approvals"), ~r/([\d,]+)/) == approvals

    pull_requests = number(text(delivery, "#pull-request-table-export"), ~r/Export ([\d,]+) row/)
    assert pull_requests > 0

    spend = money(text(usage, "#answer-text"), ~r/Spend was \$([\d,]+\.\d\d)/)
    assert spend > 0
    assert money(text(home, "#total-spend-value"), ~r/\$([\d,]+\.\d\d)/) == spend
    assert money(text(delivery, "#delivery-waste"), ~r/of \$([\d,]+\.\d\d)/) == spend

    # The spend of each person and the Unassigned row add up to the spend.
    person_spend =
      for td <-
            usage
            |> render()
            |> LazyHTML.from_fragment()
            |> LazyHTML.query("#spend-table tbody td:nth-child(2)") do
        money(LazyHTML.text(td), ~r/\$([\d,]+\.\d\d)/)
      end

    assert length(person_spend) == 3
    assert_in_delta Enum.sum(person_spend), spend, 0.01 * length(person_spend)

    {:ok, adoption, _} = live(conn, ~p"/adoption?range=30d")
    assert text(adoption, "#answer-text") =~ "2 people used the agents in the last 30 days"
    assert text(context, "#answer-text") =~ "Repeated context cost $"

    deliveries = number(text(home, "#total-deliveries-value"), ~r/([\d,]+)/)
    assert deliveries > 0

    # The answer sentence says the totals of the cards.
    hours = String.trim(text(home, "#total-human_hours-value"))
    assert copied(home, :human_hours) =~ hours
    assert text(attention, "#answer-text") =~ "People spent #{hours} with agents"
    assert text(attention, "#attention-total") =~ hours

    assert text(home, "#answer-text") =~
             "Agents delivered #{deliveries} changes for $#{:erlang.float_to_binary(spend, decimals: 2)} and #{hours} of your people."

    # The escaped count of Delivered and the escape rate count the same
    # escaped delivery.
    escaped = text(home, "#total-deliveries-escaped")
    assert number(escaped, ~r/(\d+)\s*of/) == 1
    assert escaped =~ "of #{deliveries} changes"
    assert number(copied(home, :escaped), ~r/^(\d+)/) == 1

    # The answer of /delivery says the same delivered and reverted or
    # failed counts, and its table by repository adds up to them.
    answer = text(delivery, "#answer-text")
    assert number(answer, ~r/delivered ([\d,]+) changes/) == deliveries
    assert answer =~ "1 of #{deliveries} (#{round(100 / deliveries)}%) were reverted or failed"

    production =
      for td <-
            delivery
            |> render()
            |> LazyHTML.from_fragment()
            |> LazyHTML.query("[id^=production-] td:nth-child(2)") do
        td |> LazyHTML.text() |> String.trim() |> String.to_integer()
      end

    assert Enum.sum(production) == deliveries
    assert has_element?(delivery, "#answer-base", GearedWeb.Metrics.label(:deliveries))
    assert copied(home, :escape_rate) =~ "1 of #{deliveries} changes"
    assert copied(home, :escape_rate) =~ "#{round(100 / deliveries)}%"

    by_team =
      for row <-
            home
            |> render()
            |> LazyHTML.from_fragment()
            |> LazyHTML.query("[id^=by-team-] td:nth-child(2)") do
        row |> LazyHTML.text() |> String.trim() |> String.to_integer()
      end

    assert Enum.sum(by_team) == deliveries

    [interactive, autonomous] =
      Regex.run(~r/Deliveries\s*([\d,]+)\s*·\s*([\d,]+)/, text(attention, "#modes-deliveries"),
        capture: :all_but_first
      )
      |> Enum.map(&String.to_integer/1)

    assert interactive + autonomous == deliveries

    assert number(text(attention, "#attention-autonomous"), ~r/with ([\d,]+) delivered changes/) ==
             autonomous

    # The metrics of the Copy as text of home show the same numbers.
    assert number(copied(home, :approvals_by_hand), ~r/^([\d,]+)/) == approvals
    assert number(copied(home, :deliveries), ~r/^([\d,]+)/) == deliveries
    assert number(copied(home, :interactive_deliveries), ~r/^([\d,]+)/) == interactive
    assert number(copied(home, :pull_requests), ~r/^([\d,]+)/) == pull_requests
    assert money(copied(home, :spend), ~r/^\$([\d,]+\.\d\d)/) == spend

    # The ratios under the totals show the values and base counts of the
    # metrics.
    leverage = text(home, "#total-deliveries-leverage")
    assert leverage =~ "#{interactive} changes"
    [value] = Regex.run(~r/[\d.]+ \/ h/, leverage)
    assert copied(home, :leverage) =~ value
    assert text(home, "#total-spend-cost_per_change") =~ "for #{deliveries} changes"

    # The labels of home and the person page come from the registry.
    {:ok, person, _} = live(conn, ~p"/people/ana@acme.dev?range=30d")

    for metric <- ~w(deliveries spend human_hours)a do
      assert has_element?(home, "#total-#{metric}-metric", GearedWeb.Metrics.label(metric))
      assert has_element?(person, "#total-#{metric}-metric", GearedWeb.Metrics.label(metric))
    end

    for metric <- ~w(leverage cost_per_change)a do
      assert has_element?(person, "#ratio-#{metric}-metric", GearedWeb.Metrics.name(metric))
    end

    # The totals of a person page are the row of the person on /adoption,
    # and the people add up to the totals of home.
    totals =
      for who <- ~w(ana bo) do
        {:ok, page, _} = live(conn, ~p"/people/#{who <> "@acme.dev"}?range=30d")

        page_totals = %{
          deliveries: number(text(page, "#total-deliveries-value"), ~r/([\d,]+)/),
          spend: money(text(page, "#total-spend-value"), ~r/\$([\d,]+\.\d\d)/),
          hours: money(text(page, "#total-human_hours-value"), ~r/([\d.]+) h/)
        }

        [row] =
          adoption
          |> render()
          |> LazyHTML.from_fragment()
          |> LazyHTML.query("#person-numbers-#{who}\\@acme\\.dev")
          |> Enum.to_list()

        # Person, team, stage, active days and practices come first, then
        # Delivered, Human time and Spend.
        [_, _, _, _, _, d, h, sp | _] = row |> LazyHTML.query("td") |> Enum.map(&LazyHTML.text/1)
        assert page_totals.deliveries == number(d, ~r/([\d,]+)/)
        assert page_totals.hours == money(h, ~r/([\d.]+) h/)
        assert page_totals.spend == money(sp, ~r/\$([\d,]+\.\d\d)/)

        assert text(page, "#total-deliveries-extra") =~
                 ~r/^ ?\d+ of #{page_totals.deliveries} changes reverted or failed/

        page_totals
      end

    assert Enum.sum_by(totals, & &1.deliveries) == deliveries
    assert_in_delta Enum.sum_by(totals, & &1.spend), spend, 0.01 * length(totals)

    assert_in_delta Enum.sum_by(totals, & &1.hours),
                    money(hours, ~r/([\d.]+) h/),
                    0.1 * length(totals)

    assert has_element?(
             home,
             "#by-team-head-interactive_deliveries",
             "Interactive deliveries"
           )

    assert has_element?(
             home,
             "#by-team-head-leverage",
             "changes per hour of human time"
           )

    # The days of a period add up to its total, so the bootstrap resamples
    # the whole period.
    now = DateTime.utc_now()

    filters = %{
      since: DateTime.add(now, -7 * 86_400),
      until: now,
      teams: :all,
      person: nil,
      agent: nil
    }

    period = Geared.Analytics.period(filters)

    for total <- [period.overview.total, period.previous] do
      assert length(total.days) == 8
      assert Enum.sum_by(total.days, & &1.deliveries) == total.deliveries

      assert Enum.sum_by(total.days, & &1.interactive) ==
               total.deliveries - total.autonomous_deliveries

      assert_in_delta Enum.sum_by(total.days, & &1.spend), total.spend, 1.0e-6
      assert_in_delta Enum.sum_by(total.days, & &1.hours), total.human_hours, 1.0e-6
    end

    assert {low, high} = period.context.intervals.leverage
    assert low < high
  end
end
