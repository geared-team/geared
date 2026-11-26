defmodule Geared.AnnotationsTest do
  # One test changes the global time zone setting, so the module is not async.
  use Geared.DataCase, async: false

  alias Geared.{Analytics, Annotations, Ingest}
  alias Geared.Accounts.Scope
  alias Geared.Annotations.{Annotation, Comparison}
  alias Geared.Outcomes.PullRequest

  @day 86_400

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => v}}
  defp nanos(t), do: "#{DateTime.to_unix(t, :nanosecond)}"

  # One Claude Code session: a priced request and one hour of human time.
  defp session(id, team, cost, at) do
    resource = %{"attributes" => [attr("team.name", team)]}
    common = [attr("session.id", id), attr("user.email", "#{id}@acme.com")]

    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => resource,
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => nanos(at),
                  "body" => %{"stringValue" => "claude_code.api_request"},
                  "attributes" =>
                    common ++ [attr("request_id", "r-#{id}"), attr("cost_usd", "#{cost}")]
                }
              ]
            }
          ]
        }
      ]
    })

    Ingest.ingest("metrics", %{
      "resourceMetrics" => [
        %{
          "resource" => resource,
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
                        "asDouble" => 3600.0,
                        "attributes" => common ++ [attr("type", "user")]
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

  # A pull request that the session opened and that merged at `merged_at`.
  defp delivery(session, number, merged_at) do
    Ingest.hook(
      %{
        "session_id" => session,
        "tool_use_id" => "t-#{session}-#{number}",
        "tool_input" => %{"command" => "gh pr create --fill"},
        "tool_response" => %{"stdout" => "https://github.com/acme/web/pull/#{number}"}
      },
      %{"x-geared-agent" => "claude_code", "x-geared-time" => "#{DateTime.to_unix(merged_at)}"}
    )

    Repo.insert!(%PullRequest{
      url: "https://github.com/acme/web/pull/#{number}",
      repo: "acme/web",
      number: number,
      state: "merged",
      additions: 100,
      surviving_lines: 90,
      opened_at: DateTime.add(merged_at, -3600) |> DateTime.truncate(:second),
      merged_at: DateTime.truncate(merged_at, :second),
      closed_at: DateTime.truncate(merged_at, :second),
      synced_at: DateTime.utc_now(:second)
    })
  end

  defp survival(pr, age, lines) do
    Repo.insert_all("pull_request_survival", [
      %{
        pull_request_id: pr.id,
        age_days: age,
        surviving_lines: lines,
        checked_at: DateTime.utc_now(:second)
      }
    ])
  end

  defp lead(teams), do: %Scope{role: "lead", teams: teams}
  defp member(teams), do: %Scope{role: "member", teams: teams}
  @admin %Scope{role: "admin", teams: :all}

  defp attrs(team, at \\ ~N[2026-11-01 09:00:00]),
    do: %{"local_at" => at, "title" => "New model", "team" => team}

  describe "access" do
    test "an admin adds changes for all teams and for any team" do
      assert {:ok, %Annotation{team: nil}} = Annotations.create(@admin, attrs(""))
      assert {:ok, %Annotation{team: "api"}} = Annotations.create(@admin, attrs("api"))
    end

    test "a lead adds changes only for one of their own teams" do
      assert {:ok, %Annotation{team: "web"}} = Annotations.create(lead(["web"]), attrs("web"))
      assert {:error, cs} = Annotations.create(lead(["web"]), attrs("api"))
      assert %{team: [_]} = errors_on(cs)
      assert {:error, _} = Annotations.create(lead(["web"]), attrs(""))
      assert {:error, _} = Annotations.create(member(["web"]), attrs("web"))
      assert [%{team: "web"}] = Repo.all(Annotation)
    end

    test "a person sees all-teams changes and the changes of their teams" do
      {:ok, all} = Annotations.create(@admin, attrs(""))
      {:ok, web} = Annotations.create(@admin, attrs("web"))
      {:ok, api} = Annotations.create(@admin, attrs("api"))

      ids = fn teams -> teams |> Annotations.list() |> Enum.map(& &1.id) |> Enum.sort() end

      assert ids.(["web"]) == Enum.sort([all.id, web.id])
      assert ids.(:all) == Enum.sort([all.id, web.id, api.id])
    end

    test "a lead cannot remove a change of another team or of all teams" do
      {:ok, all} = Annotations.create(@admin, attrs(""))
      {:ok, api} = Annotations.create(@admin, attrs("api"))
      {:ok, web} = Annotations.create(@admin, attrs("web"))

      assert {:error, :forbidden} = Annotations.delete(lead(["web"]), api)
      assert {:error, :forbidden} = Annotations.delete(lead(["web"]), all)
      assert {:ok, _} = Annotations.delete(lead(["web"]), web)
    end
  end

  describe "time zone" do
    setup do
      Application.put_env(:geared, :timezone, "America/Sao_Paulo")
      on_exit(fn -> Application.put_env(:geared, :timezone, "Etc/UTC") end)
    end

    test "reads the time in the dashboard time zone and puts the marker in the chart bucket" do
      # 22:30 on Nov 1 in São Paulo is 01:30 on Nov 2 in UTC.
      {:ok, a} = Annotations.create(@admin, attrs("", ~N[2026-11-01 22:30:00]))
      assert a.at == ~U[2026-11-02 01:30:00Z]
      assert [%{local_at: local}] = Annotations.list(:all)
      assert NaiveDateTime.truncate(local, :second) == ~N[2026-11-01 22:30:00]

      filters = %{since: ~U[2026-10-30 00:00:00Z], until: ~U[2026-11-05 00:00:00Z], teams: :all}
      [{bucket, "New model"}] = Annotations.markers(filters, "day")

      assert NaiveDateTime.truncate(bucket, :second) == ~N[2026-11-01 00:00:00]
      assert bucket in Analytics.series(Map.put(filters, :agent, nil), "day").buckets
    end
  end

  describe "compare/4" do
    setup do
      now = DateTime.utc_now()
      at = DateTime.add(now, -10 * @day)

      # Data from 20 days ago, so the before window of 7 days is covered.
      session("old", "web", 1.0, DateTime.add(now, -20 * @day + 3600))

      # Before: 10 sessions at $2 and 5 deliveries. After: 10 sessions at
      # $1 and 4 deliveries. The api team spends $100 after the change.
      for i <- 1..10 do
        session("b#{i}", "web", 2.0, DateTime.add(at, -i * 3600 * 12))
        session("a#{i}", "web", 1.0, DateTime.add(at, i * 3600 * 12))
      end

      session("api1", "api", 100.0, DateTime.add(at, @day))

      before_prs = for i <- 1..5, do: delivery("b#{i}", i, DateTime.add(at, -i * 3600 * 12))
      after_prs = for i <- 1..4, do: delivery("a#{i}", 10 + i, DateTime.add(at, i * 3600 * 12))

      # Before merges are older, so they have a 7-day survival measure too.
      for pr <- before_prs, do: {survival(pr, 0, 95), survival(pr, 7, 60)}
      for pr <- after_prs, do: survival(pr, 0, 90)

      {:ok, annotation} =
        Annotations.create(
          @admin,
          attrs("web", at |> DateTime.to_naive() |> NaiveDateTime.truncate(:second))
        )

      %{now: now, annotation: annotation, filters: %{teams: ["web"], person: nil, agent: nil}}
    end

    test "gives the numbers of the other pages for both windows", ctx do
      c = Comparison.compare(ctx.annotation, ctx.filters, 7, ctx.now)
      assert c.status == :ok
      rows = Map.new(c.rows, &{&1.key, &1})

      {since, until} = c.windows.after

      after_total =
        Analytics.overview(Map.merge(ctx.filters, %{since: since, until: until})).total

      assert rows.ratio.after == after_total.ratio
      assert rows.friction.after == after_total.spend_per_delivery
      assert rows.friction.sample == {5, 4}
      assert rows.friction.before == 4.0
      assert rows.friction.after == 2.5

      # The api team spends after the change, but it is not in the web numbers.
      assert rows.cost_per_session.before == 2.0
      assert rows.cost_per_session.after == 1.0
      assert rows.cost_per_session.change == {:percent, -50.0}
      assert rows.people.sample == {10, 10}
    end

    test "shows no change for 4 deliveries and a change for 10 sessions", ctx do
      rows =
        Comparison.compare(ctx.annotation, ctx.filters, 7, ctx.now).rows |> Map.new(&{&1.key, &1})

      assert rows.ratio.status == :small
      assert rows.friction.status == :small
      assert rows.cost_per_session.status == :ok
    end

    test "compares survival at the oldest age that both windows have", ctx do
      c = Comparison.compare(ctx.annotation, ctx.filters, 7, ctx.now)
      survival = Enum.find(c.rows, &(&1.key == :survival))

      assert c.survival_age == 0
      assert survival.before == 0.95
      assert survival.after == 0.9
      assert survival.sample == {5, 4}
    end

    test "gives no comparison when the data does not cover the before window", ctx do
      # 28 days before the change is before the first data.
      assert %{status: :no_before, rows: []} =
               Comparison.compare(ctx.annotation, ctx.filters, 28, ctx.now)
    end

    test "gives no comparison before the after window starts", ctx do
      assert %{status: :not_started} =
               Comparison.compare(ctx.annotation, ctx.filters, 7, ctx.annotation.at)
    end
  end
end
