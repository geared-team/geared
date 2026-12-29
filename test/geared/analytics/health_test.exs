defmodule Geared.Analytics.HealthTest do
  use Geared.DataCase, async: true, group: :shared_keys

  import Geared.Fixtures
  import Geared.AccountsFixtures
  alias Geared.Ingest
  alias Geared.Analytics.Health

  @all %{teams: :all, person: nil, agent: nil}

  defp window(since, until), do: Map.merge(@all, %{since: since, until: until})

  # The last day, for the hook rows, which take the time of the client.
  defp today, do: window(DateTime.add(DateTime.utc_now(), -86_400), DateTime.utc_now())

  defp row(rows, person), do: Enum.find(rows, &(&1.person == person))

  # A person on the roster, on a team that no other test module uses. A
  # team name is unique in the database, so an async module that writes the
  # same name after it ingests the same captures can deadlock with this one.
  defp roster_person(email), do: user_fixture(email: email, teams: ["health-roster"])

  defp states(row), do: Map.new(row.signals, fn {k, s} -> {k, s.state} end)

  defp hook(session, event, body, agent \\ "claude_code") do
    Ingest.hook(Map.merge(%{"session_id" => session, "hook_event_name" => event}, body), %{
      "x-geared-agent" => agent,
      "x-geared-time" => "#{System.system_time(:millisecond) - 60_000}"
    })
  end

  test "reads the signals of synthetic Claude Code events as present, missing or unknown" do
    # A Bash call without tool details, and a Skill call with the skill name.
    Ingest.ingest("logs", otlp("claude_logs"))
    Ingest.ingest("logs", otlp("claude_skill_logs"))
    # The same person in Codex, whose shell calls always carry the command.
    Ingest.ingest("logs", otlp("codex_logs"))

    rows = Health.rows(window(~U[2026-11-25 00:00:00Z], ~U[2026-11-28 00:00:00Z]))

    plain = row(rows, "redacted-user.email")
    skill = row(rows, "probe@example.com")

    assert %{otel: :present, hook: :missing, tool_details: :missing, config: :missing} =
             states(plain)

    # Codex sends tool details, but Claude Code does not, so the person misses them.
    assert plain.signals.tool_details.missing == ["claude_code"]
    assert states(skill).tool_details == :present
    assert plain.agents == ["claude_code", "codex"]
    assert plain.versions == [{"claude_code", "2.1.332"}, {"codex", "0.171.0"}]
    assert plain.signals.version.state == :present
    assert %DateTime{} = plain.signals.tool_details.at
    assert %DateTime{} = plain.signals.otel.at
  end

  test "stored hours preserve dated coverage after raw data expires" do
    Ingest.ingest("logs", otlp("claude_logs"))
    Ingest.ingest("logs", otlp("claude_skill_logs"))
    Ingest.ingest("logs", otlp("codex_logs"))
    filters = window(~U[2026-11-25 00:00:00Z], ~U[2026-11-28 00:00:00Z])
    rows = Health.rows(filters)
    assert [_, _] = rows

    ids = Repo.query!("SELECT DISTINCT session_id FROM session_facts").rows |> List.flatten()
    :ok = Health.refresh(ids, filters.since)
    Repo.delete_all("rollup_queue")
    Repo.delete_all("events")

    assert Health.rows(filters) == rows
    assert Health.gap(filters, :tool_details) == {1, 2}
    assert Health.coverage(filters, :tool_details) == Health.by_agent(rows).tool_details
    assert [%{agents: ["codex"]}] = Health.rows(%{filters | agent: "codex"})

    assert [%{person: "probe@example.com"}] =
             Health.rows(%{filters | person: "probe@example.com"})
  end

  test "a refresh replaces only the selected hours and reads partial hours from raw rows" do
    start = ~U[2026-11-25 10:00:00.000000Z]
    middle = DateTime.add(start, 3600)
    stop = DateTime.add(middle, 3600)
    filters = window(DateTime.add(start, 60), DateTime.add(stop, 60))
    session = "health-hours"
    attrs = %{"user.email" => "ana@example.com", "team.name" => "Platform"}

    event = %{
      session_id: session,
      agent: "claude_code",
      source: "hook",
      attributes: attrs,
      name: "hook"
    }

    Geared.Activity.insert(Geared.Activity.Event, [
      Map.merge(event, %{time: start, kind: "turn_start", data: %{"permission_mode" => "default"}}),
      Map.merge(event, %{
        time: filters.since,
        kind: "turn_start",
        data: %{"own_length" => "20-99"}
      }),
      Map.merge(event, %{time: middle, kind: "session_config", data: %{"mcp_servers" => []}}),
      Map.merge(event, %{
        time: filters.until,
        kind: "turn_start",
        data: %{"permission_mode" => "default"}
      })
    ])

    Repo.insert_all("session_skills", [
      %{session_id: session, time: middle, list: "empty", skills: %{}}
    ])

    Geared.Activity.insert(Geared.Activity.MetricPoint, [
      %{
        session_id: session,
        agent: "claude_code",
        source: "otel",
        time: stop,
        name: "tokens",
        value: 1.0,
        attributes: %{"service.version" => "2.1"}
      }
    ])

    :ok = Health.refresh([session], start)
    Repo.delete_all("rollup_queue")
    Repo.delete_all(from e in "events", where: e.time == ^middle)
    Repo.delete_all("session_skills")
    :ok = Health.refresh([session], stop)

    assert [[1]] =
             Repo.query!("SELECT count(*) FROM session_hour_health WHERE hour = $1", [stop]).rows

    assert [] = Health.rows(%{filters | teams: ["billing"]})
    assert [ana] = Health.rows(%{filters | teams: ["platform"]})
    assert ana.versions == [{"claude_code", "2.1"}]
    assert ana.signals.skills.at == middle
    assert ana.signals.toolset.at == middle
    assert ana.signals.prompt_features.at == filters.since
    assert ana.signals.permission_mode.state == :missing
    assert ana.last_seen == stop

    week = DateTime.add(middle, 7, :day)
    assert Health.quiet_channels([ana], DateTime.add(week, -1)) == []
    assert [%{signal: :hook, at: ^middle}] = Health.quiet_channels([ana], week)

    assert [] = Health.rows(%{filters | agent: "codex"})

    assert [%{versions: [{"claude_code", "2.1"}]}] =
             Health.rows(window(stop, DateTime.add(stop, 3600)))
  end

  test "metric points without session facts stay anonymous before and after refresh" do
    filters = window(~U[2026-11-25 10:00:00.000000Z], ~U[2026-11-25 11:00:00.000000Z])
    ids = ["health-metric"]

    Repo.insert_all(Geared.Activity.MetricPoint, [
      %{
        session_id: "health-metric",
        agent: "codex",
        name: "tokens",
        value: 1.0,
        time: filters.since,
        attributes: %{"service.version" => "1.0"}
      }
    ])

    Geared.Rollups.enqueue(ids)
    assert [%{person: nil, last_seen: at} = raw] = Health.rows(filters)
    assert at == filters.since

    :ok = Health.refresh(ids, filters.since)
    Repo.delete_all("rollup_queue")
    Repo.delete_all("metric_points")

    assert [^raw] = Health.rows(filters)
    assert [] = Health.rows(%{filters | teams: ["platform"]})
    assert Health.summary([raw]).otel == {0, 0}
  end

  test "the skill list of each agent names the agent behind a gap" do
    # Ana sends the list from Claude Code, and has a Codex session with a prompt and no list.
    ana = %{"user_email" => "ana@example.com"}
    hook("a1", "SessionStart", Map.put(ana, "geared_config", %{"skills" => []}))
    hook("a2", "UserPromptSubmit", Map.put(ana, "prompt_id", "p1"), "codex")

    rows = Health.rows(today())

    assert Health.summary(rows).skills == {0, 1}
    assert Health.by_agent(rows).skills == [{"claude_code", 1, 1}, {"codex", 0, 1}]
    assert Health.coverage(today(), :skills) == [{"claude_code", 1, 1}, {"codex", 0, 1}]
  end

  test "the MCP and plugin list comes from a newer client in Claude Code only" do
    # Ana has the newer client, bo an older one. Codex has no such list, so
    # Ana's Codex session does not make the list missing.
    ana = %{"user_email" => "ana@example.com"}
    config = %{"skills" => [], "mcp_servers" => [], "plugins" => []}
    hook("a1", "SessionStart", Map.put(ana, "geared_config", config))
    hook("a2", "SessionStart", Map.put(ana, "geared_config", %{"skills" => []}), "codex")
    bo = %{"user_email" => "bo@example.com"}
    hook("b1", "SessionStart", Map.put(bo, "geared_config", %{"skills" => []}))

    rows = Health.rows(today())

    assert states(row(rows, "ana@example.com")).toolset == :present
    assert states(row(rows, "bo@example.com")).toolset == :missing
    assert Health.by_agent(rows).toolset == [{"claude_code", 1, 2}]
  end

  test "a signal that no agent of the person can send is unknown, not missing" do
    # Cursor sends the person in its hooks, a skill list, and prompt
    # features, but no permission mode and no OpenTelemetry here.
    common = %{"user_email" => "cara@example.com"}
    hook("c1", "sessionStart", Map.put(common, "geared_config", %{"skills" => []}), "cursor")

    hook(
      "c1",
      "beforeSubmitPrompt",
      Map.merge(common, %{"prompt_id" => "p1", "own_length" => "20-99", "paste_ratio" => "none"}),
      "cursor"
    )

    cara = today() |> Health.rows() |> row("cara@example.com")

    assert %{
             hook: :present,
             otel: :missing,
             config: :present,
             skills: :present,
             prompt_features: :present,
             permission_mode: :unknown,
             tool_details: :unknown,
             version: :unknown
           } = states(cara)
  end

  test "an older client without a skill list or prompt features gives missing signals" do
    common = %{"user_email" => "olga@example.com", "permission_mode" => "default"}

    hook(
      "o1",
      "SessionStart",
      Map.put(common, "geared_config", %{"CLAUDE.md" => "0123456789abcdef"})
    )

    hook("o1", "UserPromptSubmit", Map.put(common, "prompt_id", "p1"))

    olga = today() |> Health.rows() |> row("olga@example.com")

    assert %{
             config: :present,
             skills: :missing,
             prompt_features: :missing,
             permission_mode: :present
           } =
             states(olga)

    assert olga.signals.skills.at == nil
  end

  test "sessions without a person give one row for each agent" do
    hook("anon", "Stop", %{}, "opencode")

    [row] = Health.rows(today())
    assert row.person == nil
    assert row.agents == ["opencode"]
    assert %{hook: :present, otel: :unknown, config: :unknown} = states(row)
  end

  test "a person on the roster without data misses OpenTelemetry and the hook" do
    roster_person("rita@example.com")

    rita = today() |> Health.rows() |> row("rita@example.com")

    assert %{otel: :missing, hook: :missing, tool_details: :unknown, skills: :unknown} =
             states(rita)

    assert rita.last_seen == nil
    assert rita.agents == []
  end

  test "the summary counts people who send a signal against people for whom it applies" do
    roster_person("rita@example.com")

    hook(
      "c1",
      "sessionStart",
      %{"user_email" => "cara@example.com", "geared_config" => %{"skills" => []}},
      "cursor"
    )

    hook("anon", "Stop", %{}, "opencode")

    rows = Health.rows(today())
    summary = Health.summary(rows)

    # Cara and Rita are people. The OpenCode row has no person and does not count.
    assert summary.hook == {1, 2}
    assert summary.otel == {0, 2}
    assert summary.skills == {1, 1}
    assert summary.permission_mode == {0, 0}
    assert Health.gap(today(), :otel) == {2, 2}
  end

  test "the gap of each signal reads only its rows and agrees with the summary" do
    roster_person("rita@example.com")
    # Tool results and OpenTelemetry prompts of synthetic fixtures, in their own window.
    Ingest.ingest("logs", otlp("claude_logs"))
    Ingest.ingest("logs", otlp("claude_skill_logs"))
    Ingest.ingest("logs", otlp("codex_logs"))
    captures = window(~U[2026-11-25 00:00:00Z], ~U[2026-11-28 00:00:00Z])

    olga = %{"user_email" => "olga@example.com", "permission_mode" => "default"}
    hook("o1", "SessionStart", Map.put(olga, "geared_config", %{"skills" => []}))
    hook("o1", "UserPromptSubmit", Map.put(olga, "prompt_id", "p1"))
    # A Codex session of Olga without a prompt: unknown for the prompt signals.
    hook("o2", "SessionStart", olga, "codex")
    # Cara sends the permission mode in Codex, but not in Claude Code.
    cara = %{"user_email" => "cara@example.com"}
    hook("c1", "UserPromptSubmit", Map.put(cara, "prompt_id", "p1"))

    hook(
      "c2",
      "UserPromptSubmit",
      Map.merge(cara, %{"prompt_id" => "p2", "permission_mode" => "default"}),
      "codex"
    )

    assert Health.gap(today(), :permission_mode) == {1, 2}
    assert Health.gap(captures, :tool_details) == {1, 2}

    for filters <- [today(), Map.put(today(), :person, "cara@example.com"), captures] do
      summary = filters |> Health.rows() |> Health.summary()

      for {signal, _, _, _} <- Health.signals() do
        {present, applicable} = summary[signal]
        assert Health.gap(filters, signal) == {applicable - present, applicable}
      end
    end
  end

  test "the team and person filters keep only the rows of the viewer" do
    user_fixture(email: "rita@example.com", teams: ["platform"])
    user_fixture(email: "max@example.com", teams: ["billing"])

    lead = Map.merge(today(), %{teams: ["platform"]})
    assert [%{person: "rita@example.com"}] = Health.rows(lead)

    member = Map.merge(today(), %{teams: ["billing"], person: "max@example.com"})
    assert [%{person: "max@example.com"}] = Health.rows(member)
  end
end
