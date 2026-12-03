defmodule Geared.RetentionTest do
  # Rollups.run/0 and Rollups.backfill/0 take one advisory lock for all
  # sandboxes, so the modules that call them run one at a time.
  use Geared.DataCase, async: true, group: :rollup_lock

  alias Geared.{Ingest, Repo, Retention}

  @session "retention-session"

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => to_string(v)}}
  defp nanos(t), do: "#{DateTime.to_unix(t, :nanosecond)}"

  defp request(at) do
    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => nanos(at),
                  "body" => %{"stringValue" => "claude_code.api_request"},
                  "attributes" => [
                    attr("session.id", @session),
                    attr("request_id", "r-#{DateTime.to_unix(at)}"),
                    attr("cost_usd", 0.5)
                  ]
                }
              ]
            }
          ]
        }
      ]
    })
  end

  defp human_seconds(at) do
    Ingest.ingest("metrics", %{
      "resourceMetrics" => [
        %{
          "scopeMetrics" => [
            %{
              "metrics" => [
                %{
                  "name" => "claude_code.active_time.total",
                  "sum" => %{
                    "aggregationTemporality" => 1,
                    "dataPoints" => [
                      %{
                        "timeUnixNano" => nanos(at),
                        "asDouble" => 60.0,
                        "attributes" => [attr("session.id", @session), attr("type", "user")]
                      }
                    ]
                  }
                }
              ]
            }
          ]
        }
      ]
    })
  end

  defp hook(body, at) do
    Ingest.hook(Map.put_new(body, "session_id", @session), %{
      "x-geared-agent" => "claude_code",
      "x-geared-repo" => "git@github.com:acme/api.git",
      "x-geared-time" => "#{DateTime.to_unix(at)}"
    })
  end

  defp times(table) do
    from(r in table, select: r.time, order_by: r.time) |> Repo.all()
  end

  defp prompt(at) do
    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => nanos(at),
                  "body" => %{"stringValue" => "claude_code.user_prompt"},
                  "attributes" => [attr("session.id", @session), attr("prompt_length", 40)]
                }
              ]
            }
          ]
        }
      ]
    })
  end

  test "a refresh at the retention limit cuts a span over the limit, so the spans do not overlap" do
    {:ok, _} = Retention.save_setting(%{"raw_days" => "40"})
    limit = Geared.Rollups.retention_limit()

    # A span from an earlier build, while the rows before the limit were
    # still there, runs to 8 minutes after the limit. The raw rows from the
    # limit give a turn from 5 to 10 minutes after it.
    Repo.query!(
      "INSERT INTO session_spans (session_id, root, agent, started_at, ended_at) VALUES ($1, $1, 'claude_code', $2, $3)",
      [@session, DateTime.add(limit, -300), DateTime.add(limit, 480)]
    )

    prompt(DateTime.add(limit, 300))
    request(DateTime.add(limit, 600))
    Geared.Rollups.refresh([@session])

    spans =
      Repo.query!(
        "SELECT started_at, ended_at FROM session_spans WHERE session_id = $1 ORDER BY started_at",
        [@session]
      ).rows

    assert length(spans) >= 2

    for [[_, f], [s, _]] <- Enum.chunk_every(spans, 2, 1, :discard) do
      assert NaiveDateTime.compare(s, f) != :lt
    end
  end

  test "keeps every row without a setting" do
    request(DateTime.add(DateTime.utc_now(), -400 * 86_400))

    assert Retention.run(DateTime.add(DateTime.utc_now(), 1000 * 86_400)) == :keep_all
    assert Repo.aggregate("events", :count) == 1
  end

  test "deletes nothing while the rollup backfill runs" do
    request(DateTime.add(DateTime.utc_now(), -400 * 86_400))
    {:ok, _} = Retention.save_setting(%{"raw_days" => "32"})
    Repo.query!("UPDATE rollup_state SET backfill_before = now() WHERE id = 1")

    assert Retention.run(DateTime.utc_now()) == :backfill_running
    assert Repo.aggregate("events", :count) == 1

    assert Stream.repeatedly(&Geared.Rollups.backfill/0) |> Enum.find(&(&1 == :done))
    assert %{events: 1} = Retention.run(DateTime.utc_now())
  end

  test "deletes raw rows older than the limit and keeps pull request links" do
    {:ok, _} = Retention.save_setting(%{"raw_days" => "32"})

    # Hook rows must be recent, so the rows are at real times and `now` is
    # later than the real time.
    base =
      DateTime.utc_now()
      |> DateTime.truncate(:second)
      |> DateTime.add(-3600 * 1_000_000, :microsecond)

    now = DateTime.add(base, 32 * 86_400)
    inside = DateTime.add(base, 1)
    outside = DateTime.add(base, -1)

    for at <- [inside, outside] do
      request(at)
      human_seconds(at)
      hook(%{"hook_event_name" => "Stop"}, at)

      hook(
        %{
          "session_id" => "context-#{DateTime.to_unix(at)}",
          "hook_event_name" => "SessionEnd",
          "geared_context" => %{"mcp_servers" => [], "skills" => []}
        },
        at
      )

      hook(
        %{
          "hook_event_name" => "SessionStart",
          "geared_config" => %{
            "skills" => [%{"name" => "review-#{DateTime.to_unix(at)}", "scope" => "project"}]
          }
        },
        at
      )
    end

    hook(
      %{
        "tool_use_id" => "pr",
        "tool_input" => %{"command" => "gh pr create"},
        "tool_response" => %{"stdout" => "https://github.com/acme/api/pull/7"}
      },
      outside
    )

    hook(
      %{
        "tool_use_id" => "commit",
        "tool_input" => %{"command" => "git commit -m x"},
        "tool_response" => %{"stdout" => "[main abc1234] x"}
      },
      outside
    )

    payloads = Repo.aggregate("otlp_payloads", :count)

    assert %{
             events: 4,
             metric_points: 1,
             session_skills: 1,
             session_contexts: 1,
             otlp_payloads: 0
           } =
             Retention.run(now)

    kinds =
      from(e in Geared.Activity.Event, select: {e.kind, e.time}, order_by: [e.kind, e.time])
      |> Repo.all()

    assert Enum.sort(kinds) ==
             Enum.sort([
               {"commit", outside},
               {"pull_request", outside},
               {"request", inside},
               {"session_config", inside},
               {"session_end", inside},
               {"turn_end", inside}
             ])

    assert times(Geared.Activity.MetricPoint) == [inside]
    assert times("session_skills") == [DateTime.to_naive(inside)]
    assert times("session_contexts") == [DateTime.to_naive(inside)]

    # The payloads were received now, so they are not old yet. A payload
    # that is old and has no rows left goes.
    assert Repo.aggregate("otlp_payloads", :count) == payloads

    assert %{otlp_payloads: 4} = Retention.run(DateTime.add(DateTime.utc_now(), 33 * 86_400))
    assert times(Geared.Activity.MetricPoint) == []
  end

  test "the data starts at the limit, so a change never compares with a deleted period" do
    old = DateTime.add(DateTime.utc_now(), -100 * 86_400)
    request(old)
    assert Geared.Analytics.first_time() == DateTime.add(old, 0, :microsecond)

    {:ok, _} = Retention.save_setting(%{"raw_days" => "40"})
    limit = DateTime.add(DateTime.utc_now(), -40 * 86_400)
    assert_in_delta DateTime.diff(Geared.Analytics.first_time(), limit), 0, 2
  end

  test "refuses a limit shorter than 32 days" do
    assert {:error, changeset} = Retention.save_setting(%{"raw_days" => "31"})
    assert errors_on(changeset).raw_days != []
    assert Retention.raw_days() == nil
  end
end
