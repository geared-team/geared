defmodule Geared.AnnotationsTest do
  # One test changes the global time zone setting, so the module is not async.
  use Geared.DataCase, async: false

  @moduletag :pull_requests

  alias Geared.{Analytics, Annotations, Ingest}
  alias Geared.Accounts.Scope
  alias Geared.Annotations.{Annotation, Comparison}

  @day 86_400

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => v}}
  defp nanos(t), do: "#{DateTime.to_unix(t, :nanosecond)}"

  # One Claude Code session: a human prompt, a priced request and a turn of
  # one hour that ends with the Stop hook.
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
                  "body" => %{"stringValue" => "claude_code.user_prompt"},
                  "attributes" => common ++ [attr("prompt_length", "40")]
                },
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

    Ingest.hook(%{"session_id" => id, "hook_event_name" => "Stop"}, %{
      "x-geared-agent" => "claude_code",
      "x-geared-time" => "#{DateTime.to_unix(at) + 3600}"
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

    Geared.Fixtures.pull_request!(%{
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

    test "a lead edits a change of their team, but cannot move it to another team" do
      {:ok, web} = Annotations.create(@admin, attrs("web"))
      {:ok, api} = Annotations.create(@admin, attrs("api"))

      assert {:ok, %{rollout_kind: "skill", rollout_name: "review"}} =
               Annotations.update(lead(["web"]), web, %{
                 "rollout_kind" => "skill",
                 "rollout_name" => "review"
               })

      assert {:error, _} = Annotations.update(lead(["web"]), web, %{"team" => "api"})
      assert {:error, _} = Annotations.update(lead(["web"]), api, %{"title" => "Mine"})
    end
  end

  describe "rollout" do
    test "a kind needs a name, only a rule keeps a command, and no kind clears both" do
      change = &Annotation.changeset(%Annotation{}, Map.merge(attrs("web"), &1))

      assert %{rollout_name: [_]} = errors_on(change.(%{"rollout_kind" => "skill"}))

      skill =
        change.(%{
          "rollout_kind" => "skill",
          "rollout_name" => "review",
          "rollout_command" => "x"
        })

      assert skill.valid? and Ecto.Changeset.get_field(skill, :rollout_command) == nil

      rule =
        change.(%{"rollout_kind" => "rule", "rollout_name" => "Bash", "rollout_command" => "mix"})

      assert Ecto.Changeset.get_field(rule, :rollout_command) == "mix"

      none = change.(%{"rollout_kind" => "", "rollout_name" => "review"})
      assert none.valid? and Ecto.Changeset.get_field(none, :rollout_name) == nil
    end

    test "the marker of a change names its skill or model, and of a rule only its title" do
      at = ~N[2026-11-01 10:00:00]

      for {kind, name} <- [{"skill", "review"}, {"rule", "Bash"}] do
        Annotations.create(
          @admin,
          Map.merge(attrs("", at), %{
            "title" => "Roll out #{kind}",
            "rollout_kind" => kind,
            "rollout_name" => name
          })
        )
      end

      filters = %{since: ~U[2026-10-30 00:00:00Z], until: ~U[2026-11-05 00:00:00Z], teams: :all}

      assert Annotations.markers(filters, "day") |> Enum.map(&elem(&1, 1)) |> Enum.sort() ==
               ["Roll out rule", "Roll out skill (skill: review)"]
    end
  end

  describe "status/4" do
    @ok_impact %{status: :ok, overlaps: [], metrics: [%{key: :leverage, status: :ok}]}
    @small_impact %{status: :ok, overlaps: [], metrics: [%{key: :leverage, status: :small}]}
    @low_reach %{after: %{users: 6, active: 21}}

    defp status(comparison, overlaps, impact, gate) do
      Annotations.status(
        Map.merge(%{status: :ok, reach: @low_reach}, comparison),
        overlaps,
        impact,
        gate
      )
    end

    test "gives the first state that applies, in order of severity" do
      overlap = %{id: 9, title: "Other"}

      assert status(%{status: :not_started}, [overlap], %{status: :no_before}, :waits) ==
               :not_started

      assert status(%{status: :no_before}, [overlap], @small_impact, :waits) == :no_before
      assert status(%{}, [overlap], %{status: :no_before}, :waits) == :no_before

      assert status(%{}, [overlap], @small_impact, :waits) ==
               {:reach_below, %{users: 6, active: 21}}

      assert status(%{}, [overlap], @small_impact, :open) == :few_weeks
      assert status(%{}, [overlap], %{status: :not_started}, :unknown) == :few_weeks
      assert status(%{}, [overlap], @ok_impact, :open) == {:overlaps, [overlap]}

      assert status(%{}, [], @ok_impact, :unknown) ==
               {:verdict, @ok_impact.metrics, :unknown}
    end

    test "names an overlap of the table or of the weeks once" do
      overlap = %{id: 9, title: "Other"}
      impact = %{@ok_impact | overlaps: [overlap, %{id: 10, title: "Later"}]}

      assert {:overlaps, [%{id: 9}, %{id: 10}]} = status(%{}, [overlap], impact, :open)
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

    test "4 deliveries give a small change and 10 sessions a full one", ctx do
      rows =
        Comparison.compare(ctx.annotation, ctx.filters, 7, ctx.now).rows |> Map.new(&{&1.key, &1})

      assert rows.ratio.status == :small
      assert %{status: :small, change: {:percent, -37.5}} = rows.friction
      assert rows.cost_per_session.status == :ok
    end

    test "gives total spend and spend per active person for both windows", ctx do
      rows =
        Comparison.compare(ctx.annotation, ctx.filters, 7, ctx.now).rows |> Map.new(&{&1.key, &1})

      # 10 people spend $2 each before and $1 each after.
      assert %{before: 20.0, after: 10.0, change: {:percent, -50.0}} = rows.spend
      assert %{before: 2.0, after: 1.0} = rows.spend_per_person
    end

    test "has no reach for a change that rolls out nothing, and a reach for one that does",
         ctx do
      assert %{reach: nil} = Comparison.compare(ctx.annotation, ctx.filters, 7, ctx.now)

      {:ok, model} =
        Annotations.update(@admin, ctx.annotation, %{
          "rollout_kind" => "model",
          "rollout_name" => "claude-opus-5-5"
        })

      assert %{reach: %{before: %{users: 0, active: 10}, after: %{users: 0, active: 10}}} =
               Comparison.compare(model, ctx.filters, 7, ctx.now)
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
      assert %{status: :no_before, rows: [], reach: nil} =
               Comparison.compare(ctx.annotation, ctx.filters, 28, ctx.now)

      # The reach of the after window still gates the weekly impact.
      {:ok, model} =
        Annotations.update(@admin, ctx.annotation, %{
          "rollout_kind" => "model",
          "rollout_name" => "claude-opus-5-5"
        })

      assert %{status: :no_before, reach: %{before: nil, after: %{users: 0, active: 10}}} =
               Comparison.compare(model, ctx.filters, 28, ctx.now)
    end

    test "gives no comparison before the after window starts", ctx do
      assert %{status: :not_started} =
               Comparison.compare(ctx.annotation, ctx.filters, 7, ctx.annotation.at)
    end
  end
end
