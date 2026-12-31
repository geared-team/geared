defmodule Geared.Activity.SessionFactsTest do
  use Geared.DataCase, async: true, group: :shared_keys

  import Geared.Fixtures
  alias Geared.{Ingest, Repo, Retention}
  alias Geared.Activity.{Event, SessionFacts}

  # The raw queries that the facts replace.
  defp raw do
    from(e in Event,
      where: not is_nil(e.session_id),
      group_by: e.session_id,
      select: %{
        session_id: e.session_id,
        agent: max(e.agent),
        team: max(fragment("?->>'team.name'", e.attributes)),
        otel_team: filter(max(fragment("?->>'team.name'", e.attributes)), e.source == "otel"),
        otel_person:
          filter(
            max(
              fragment(
                "coalesce(?->>'user.email', ?->>'user.account_id', ?->>'user.id')",
                e.attributes,
                e.attributes,
                e.attributes
              )
            ),
            e.source == "otel"
          ),
        first_at: filter(min(e.time), e.kind not in ^Geared.Activity.Event.signals()),
        headless:
          filter(
            fragment(
              "bool_or(?->>'query_source' = 'sdk' OR ?->>'originator' = 'codex_exec' OR ?->>'service.name' = 'codex_exec')",
              e.attributes,
              e.attributes,
              e.attributes
            ),
            e.source == "otel"
          )
      }
    )
    |> Repo.all()
    |> Enum.sort_by(& &1.session_id)
  end

  defp facts, do: SessionFacts.merged() |> Repo.all() |> Enum.sort_by(& &1.session_id)

  defp stop(session, at) do
    Ingest.hook(%{"session_id" => session, "hook_event_name" => "Stop"}, %{
      "x-geared-agent" => "claude_code",
      "x-geared-team" => "hooks-team",
      "x-geared-time" => "#{DateTime.to_unix(at)}"
    })
  end

  test "a hook batch uses the OpenTelemetry team when an older hook named another team" do
    Ingest.ingest("logs", otlp("claude_logs"), %{"team.name" => "growth"})
    [%{session_id: session} | _] = raw()
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    stop(session, now)
    stop("other", now)

    assert Geared.Activity.session_teams([session, "other", "unknown"]) == %{
             session => "growth",
             "other" => "hooks-team"
           }
  end

  test "the facts equal the raw rows, and stay after retention deletes the raw rows" do
    # A hook row arrives first, with another team than the OpenTelemetry
    # rows that follow, as when a hook has no token.
    session = "00000000-0000-4000-8000-000000000001"
    stop(session, DateTime.utc_now() |> DateTime.add(-3600) |> DateTime.truncate(:second))
    for name <- ~w(claude_logs codex_logs), do: Ingest.ingest("logs", otlp(name))
    Ingest.ingest("metrics", otlp("claude_metrics"))

    assert [_, _ | _] = raw()
    assert facts() == raw()

    {:ok, _} = Retention.save_setting(%{"raw_days" => "32"})
    before = facts()
    Retention.run(DateTime.add(DateTime.utc_now(), 400 * 86_400))
    assert Repo.aggregate(Event, :count) == 0

    # A new row of a known session merges with the stored facts.
    stop(session, DateTime.utc_now() |> DateTime.truncate(:second))
    assert facts() == before
  end
end
