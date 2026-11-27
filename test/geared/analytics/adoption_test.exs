defmodule Geared.Analytics.AdoptionTest do
  use Geared.DataCase, async: true

  import Geared.AccountsFixtures

  alias Geared.{Accounts, Analytics, Ingest}
  alias Geared.Analytics.People

  defp attr(k, v), do: %{"key" => to_string(k), "value" => %{"stringValue" => to_string(v)}}

  # OpenTelemetry events of one person, as `{session, name, time, attributes}`.
  defp otel(email, team, events) do
    records =
      for {session, name, at, attrs} <- events do
        %{
          "timeUnixNano" => "#{DateTime.to_unix(at, :nanosecond)}",
          "body" => %{"stringValue" => name},
          "attributes" =>
            [attr("session.id", session), attr("user.email", email)] ++
              Enum.map(attrs, fn {k, v} -> attr(k, v) end)
        }
      end

    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", team)]},
          "scopeLogs" => [%{"logRecords" => records}]
        }
      ]
    })
  end

  defp hook(session, email, event, at, extra) do
    Ingest.hook(
      Map.merge(
        %{"session_id" => session, "hook_event_name" => event, "user_email" => email},
        extra
      ),
      %{"x-geared-agent" => "claude_code", "x-geared-time" => "#{DateTime.to_unix(at)}"}
    )
  end

  # Human prompts of `email` on the dates `days` before now.
  defp active(email, team, days) do
    otel(
      email,
      team,
      for(d <- days, do: {"#{email}-#{d}", "claude_code.user_prompt", ago(d), prompt_length: 40})
    )
  end

  defp ago(days),
    do: DateTime.utc_now() |> DateTime.add(-days * 86_400) |> DateTime.truncate(:second)

  defp filters(days \\ 30),
    do: %{since: ago(days), until: DateTime.utc_now(), teams: :all, agent: nil, person: nil}

  test "an active day needs a human prompt in an interactive session or a decision by hand" do
    email = "ana@acme.dev"

    otel(email, "platform", [
      # Day 1: a human prompt.
      {"human", "claude_code.user_prompt", ago(1), prompt_length: 40},
      # Day 2: a claude -p run with a prompt is autonomous.
      {"auto", "claude_code.api_request", ago(2), request_id: "r2", query_source: "sdk"},
      {"auto", "claude_code.user_prompt", ago(2), prompt_length: 40},
      # Day 4: a reject by hand.
      {"reject", "claude_code.tool_decision", ago(4),
       tool_name: "Bash", decision: "reject", source: "user_reject", tool_use_id: "t1"},
      # Day 6: a decision by a rule.
      {"rule", "claude_code.tool_decision", ago(6),
       tool_name: "Bash", decision: "accept", source: "config", tool_use_id: "t2"},
      # Day 7: a model request only.
      {"request", "claude_code.api_request", ago(7), request_id: "r7"}
    ])

    # Day 3: the agent stops while a background task runs.
    hook("bg", email, "Stop", ago(3), %{"background_tasks" => 1})

    # Day 5: a task notification is a prompt that the agent started.
    hook("task", email, "UserPromptSubmit", ago(5), %{
      "prompt_id" => "p5",
      "prompt_origin" => "task",
      "prompt_length" => 40
    })

    dates = for d <- [1, 4], do: d |> ago() |> DateTime.to_date()

    assert filters() |> People.active_days("Etc/UTC") |> Enum.map(&elem(&1, 2)) |> Enum.sort(Date) ==
             Enum.sort(dates, Date)

    assert [%{person: ^email, active_days: 2}] = Analytics.people(filters()).people
  end

  test "counts the stages of each team, also of a small team, and divides by the roster" do
    # platform: two daily, one regular, one occasional and one tried person.
    active("d1@acme.dev", "platform", 1..16)
    active("d2@acme.dev", "platform", 1..17)
    active("r1@acme.dev", "platform", 1..8)
    active("o1@acme.dev", "platform", [1, 5])
    # 27 days ago is inside the 28 local days. 28 days ago is not.
    active("t1@acme.dev", "platform", [27, 28])
    # Active 30 days ago and not since: lapsed.
    active("l1@acme.dev", "platform", [30])

    # data: four daily people.
    for p <- ~w(a b c d), do: active("#{p}@acme.dev", "data", 1..16)

    # The roster of platform has seven people. new@ has no data and old@
    # was active 70 days ago, so old@ is lapsed. The emails of the roster
    # match in any case.
    active("old@acme.dev", "platform", [70])
    platform = team_fixture("platform")

    for email <-
          ~w(D1@acme.dev d2@acme.dev r1@acme.dev o1@acme.dev t1@acme.dev new@acme.dev old@acme.dev),
        do: Accounts.add_member(unconfirmed_user_fixture(email: email), platform)

    ops = team_fixture("ops")
    Accounts.add_member(unconfirmed_user_fixture(email: "x@acme.dev"), ops)

    %{teams: teams, persons: persons} = Analytics.adoption(filters())
    rows = Map.new(teams, &{&1.team, &1})

    assert rows["platform"].stages == %{
             "not_started" => 1,
             "tried" => 1,
             "occasional" => 1,
             "regular" => 1,
             "daily" => 2,
             "lapsed" => 2
           }

    assert rows["platform"].people == 5

    assert rows["platform"].names == %{
             "lapsed" => ["l1@acme.dev", "old@acme.dev"],
             "not_started" => ["new@acme.dev"]
           }

    assert %{stage: "lapsed", weekly: [0, 0, 0, 0, 0, 0, 0, 0]} = persons["old@acme.dev"]
    assert rows["platform"].coverage == {3, 7}
    assert %{people: 4, stages: %{"daily" => 4}, coverage: :no_roster} = rows["data"]

    assert %{people: 0, stages: %{"not_started" => 1}, coverage: {0, 1}} = rows["ops"]

    # The sparkline counts the active days of each of the last 8 weeks.
    assert persons["d1@acme.dev"].weekly == [0, 0, 0, 0, 0, 3, 7, 6]

    # A member sees only their own data.
    assert %{teams: [%{people: 1, stages: %{"daily" => 1}, coverage: {1, 1}}]} =
             Analytics.adoption(%{filters() | person: "d1@acme.dev", teams: ["platform"]})
  end
end
