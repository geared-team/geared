defmodule GearedWeb.MetricAgreementTest do
  use GearedWeb.ConnCase, async: true, group: :shared_keys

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

  defp href(view, selector) do
    [path] =
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query(selector)
      |> LazyHTML.attribute("href")

    path
  end

  defp export_rows(conn, view, selector) do
    path = href(view, selector)
    conn = get(conn, path)
    assert response_content_type(conn, :csv)
    [header | rows] = conn |> response(200) |> String.split("\r\n", trim: true)
    columns = String.split(header, ",")
    for row <- rows, do: Map.new(Enum.zip(columns, String.split(row, ",")))
  end

  defp chart_values(view, selector) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("#{selector} tbody td:last-child")
    |> LazyHTML.attribute("data-csv")
    |> Enum.map(fn value ->
      {n, ""} = Float.parse(value)
      n
    end)
  end

  test "a filtered week agrees across Home, charts, drill tables and CSV downloads", %{conn: conn} do
    lead = Geared.AccountsFixtures.user_fixture(role: "lead", teams: ["web", "api"])
    conn = log_in_user(conn, lead)
    first = Date.add(Date.utc_today(), -8)
    at = DateTime.new!(first, ~T[12:00:00])

    query = %{
      from: Date.to_iso8601(first),
      to: Date.to_iso8601(Date.add(first, 6)),
      team: "WEB",
      agent: "claude_code"
    }

    ana = "ana@example.test"
    bo = "bo@example.test"

    logs("web", [
      request("history", ana, DateTime.add(at, -8, :day), 8.0),
      request("before", ana, DateTime.add(at, -1, :day), 16.0),
      request("first", ana, at, 1.25),
      request("second", bo, at, 2.5),
      request("last", ana, DateTime.add(at, 6, :day), 4.0),
      request("after", bo, DateTime.add(at, 7, :day), 32.0)
    ])

    logs("api", [request("other-team", ana, at, 64.0)])
    merged_pr("first", "web", 1, at)
    merged_pr("last", "web", 2, DateTime.add(at, 6, :day))
    merged_pr("other-team", "api", 3, at)

    assert 1 ==
             Geared.Activity.insert(Geared.Activity.Event, [
               %{
                 session_id: "other-agent",
                 source: "otel",
                 name: "codex.api_request",
                 kind: "request",
                 agent: "codex",
                 time: DateTime.add(at, 0, :microsecond),
                 attributes: %{"team.name" => "web", "user.email" => ana},
                 data: %{"cost_usd" => 128.0}
               }
             ])

    {:ok, home, _} = live(conn, ~p"/?#{query}")
    assert has_element?(home, "#total-spend-value", "$7.75")
    assert String.trim(text(home, "#total-deliveries-value")) == "2"
    assert chart_values(home, "#weeks-spend-chart-rows") == [16, 7.75]
    assert chart_values(home, "#weeks-deliveries-chart-rows") == [0, 2]

    {:ok, sessions, _} = live(conn, href(home, "#total-spend-link"))
    assert has_element?(sessions, "#answer-text", "3 sessions cost $7.75")
    rows = export_rows(conn, sessions, "#sessions-table-export")
    assert Enum.sort(Enum.map(rows, & &1["Session"])) == ~w(first last second)
    assert Enum.sum_by(rows, &String.to_float(&1["Token cost (USD)"])) == 7.75

    {:ok, delivery, _} = live(conn, href(home, "#total-deliveries-link"))
    assert pull_request_rows(delivery) == 2
    prs = export_rows(conn, delivery, "#pull-request-table-export")

    assert Enum.sort(Enum.map(prs, & &1["Pull request"])) ==
             ~w(https://github.com/acme/web/pull/1 https://github.com/acme/web/pull/2)

    Geared.Repo.insert!(%Geared.Annotations.Annotation{at: at, title: "New model", team: "web"})
    {:ok, spend, _} = live(conn, ~p"/spend?#{query}")
    render_async(spend, 5_000)
    assert chart_values(spend, "#chart-cost") == [3.75, 0, 0, 0, 0, 0, 4]
    marker = URI.parse(href(spend, "#markers-note a"))
    assert marker.path == "/changes"

    assert URI.decode_query(marker.query) == %{
             "from" => query.from,
             "to" => query.to,
             "team" => "web",
             "agent" => "claude_code"
           }

    table =
      for row <-
            spend
            |> render()
            |> LazyHTML.from_fragment()
            |> LazyHTML.query("#spend-table tbody tr") do
        [name, cost | _] =
          row |> LazyHTML.query("td") |> Enum.map(&String.trim(LazyHTML.text(&1)))

        {name, cost}
      end

    assert table == [{ana, "$5.25"}, {bo, "$2.50"}]
    csv = export_rows(conn, spend, "#spend-table-export")
    assert Enum.map(csv, &{&1["Person"], "$" <> &1["Token cost (USD)"]}) == table

    lines = export_rows(conn, spend, "#cost-lines-export")
    assert Enum.sum_by(lines, &String.to_float(&1["Token cost (USD)"])) == 7.75

    {:ok, person, _} = live(conn, href(spend, "#spend-ana-example-test a"))
    assert has_element?(person, "#total-spend-value", "$5.25")

    member = Geared.AccountsFixtures.user_fixture(email: ana, role: "member", teams: ["web"])
    member_conn = log_in_user(build_conn(), member)
    {:ok, restricted, _} = live(member_conn, ~p"/spend?#{query}")
    render_async(restricted, 5_000)
    {:ok, own, _} = live(member_conn, href(restricted, "#spend-hidden a"))
    assert has_element?(own, "#total-spend-value", "$5.25")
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
    # The money cards of /usage load after the page.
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

    spend = money(text(usage, "#spend-headline"), ~r/\$([\d,]+\.\d\d)/)
    assert spend > 0
    assert money(text(home, "#total-spend-value"), ~r/\$([\d,]+\.\d\d)/) == spend
    assert money(text(delivery, "#delivery-waste"), ~r/of \$([\d,]+\.\d\d)/) == spend

    # The spend of each person adds up to the token cost.
    person_spend =
      for td <-
            usage
            |> render()
            |> LazyHTML.from_fragment()
            |> LazyHTML.query("#spend-table tbody td:nth-child(2)") do
        money(LazyHTML.text(td), ~r/\$([\d,]+\.\d\d)/)
      end

    # Both people have a person, so the table has no Unassigned row.
    assert [_, _] = person_spend
    assert_in_delta Enum.sum(person_spend), spend, 0.02

    {:ok, adoption, _} = live(conn, ~p"/adoption?range=30d")
    assert text(adoption, "#answer-text") =~ "2 people used the agents in the last 30 days"
    assert text(context, "#answer-text") =~ "Repeated context cost $"

    deliveries = number(text(home, "#total-deliveries-value"), ~r/([\d,]+)/)
    assert deliveries > 0

    # The copied answer keeps the totals of the cards.
    hours = String.trim(text(home, "#total-human_hours-value"))
    assert copied(home, :human_hours) =~ hours
    assert text(attention, "#answer-text") =~ "People spent #{hours} with agents"
    assert text(attention, "#attention-total") =~ hours

    refute text(home, "#answer-text") =~ "$"

    assert text(home, "#home-markdown") =~
             "Agents delivered #{deliveries} changes for $#{:erlang.float_to_binary(spend, decimals: 2)} and #{hours} of your people."

    # The answer of /delivery says the same delivered count.
    answer = text(delivery, "#delivery-total")
    assert number(answer, ~r/([\d,]+)/) == deliveries
    assert has_element?(delivery, "#answer-base", GearedWeb.Metrics.label(:deliveries))

    by_team =
      for row <-
            home
            |> render()
            |> LazyHTML.from_fragment()
            |> LazyHTML.query("[id^=by-team-] td:nth-child(2)") do
        row |> LazyHTML.text() |> String.trim() |> String.to_integer()
      end

    assert Enum.sum(by_team) == deliveries

    # The interactive changes of the ratio on home and the autonomous
    # changes of the attention flow add up to the delivered changes.
    interactive =
      number(text(home, "#total-deliveries-leverage"), ~r/([\d,]+) interactive changes? in/)

    autonomous = number(text(attention, "#attention-autonomous"), ~r/with ([\d,]+) delivered/)
    assert interactive + autonomous == deliveries
    assert autonomous > 0

    # The lists behind Delivered and the interactive changes have one row
    # for each change that they count.
    for {which, count} <- [{"1", deliveries}, {"interactive", interactive}] do
      {:ok, list, _} = live(conn, "/delivery?range=30d&delivered=#{which}")
      assert pull_request_rows(list) == count
    end

    # The metrics of the Copy as text of home show the same numbers.
    assert number(copied(home, :approvals_by_hand), ~r/^([\d,]+)/) == approvals
    assert number(copied(home, :deliveries), ~r/^([\d,]+)/) == deliveries
    assert number(copied(home, :interactive_deliveries), ~r/^([\d,]+)/) == interactive
    assert number(copied(home, :pull_requests), ~r/^([\d,]+)/) == pull_requests
    assert money(copied(home, :spend), ~r/^\$([\d,]+\.\d\d)/) == spend

    # The ratios under the totals show the values and base counts of the
    # metrics.
    leverage = text(home, "#total-deliveries-leverage")
    assert leverage =~ "#{interactive} interactive changes"
    [value] = Regex.run(~r/[\d.]+ \/ h/, leverage)
    assert copied(home, :leverage) =~ value
    cost = money(text(home, "#total-spend-cost_per_change"), ~r/\$([\d,]+\.\d\d)/)
    assert cost == Float.round(spend / deliveries, 2)

    # The labels of home and the person page come from the registry.
    {:ok, person, _} = live(conn, ~p"/people/ana@acme.dev?range=30d&outcomes=1")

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
        # Delivered, Human time and Token cost.
        [_, _, _, _, _, d, h, sp | _] = row |> LazyHTML.query("td") |> Enum.map(&LazyHTML.text/1)
        assert page_totals.deliveries == number(d, ~r/([\d,]+)/)
        assert page_totals.hours == money(h, ~r/([\d.]+) h/)
        assert page_totals.spend == money(sp, ~r/\$([\d,]+\.\d\d)/)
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
             ~s(#by-team-head-leverage[title="#{GearedWeb.Metrics.label(:leverage)}"]),
             "Changes per human hour"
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
      assert Enum.count(total.days) == 8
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
