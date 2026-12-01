defmodule Geared.AnnotationsTest do
  # One test changes the global time zone setting, so the module is not async.
  use Geared.DataCase, async: false

  alias Geared.{Analytics, Annotations, Ingest}
  alias Geared.Accounts.Scope
  alias Geared.Annotations.{Annotation, Comparison}

  @day 86_400

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => v}}
  defp nanos(t), do: "#{DateTime.to_unix(t, :nanosecond)}"

  # One Claude Code session: a human prompt, a priced request and a turn of
  # one hour that ends with the Stop hook. The person is `<id>@acme.com`
  # unless `email` names one.
  defp session(id, team, cost, at, email \\ nil) do
    resource = %{"attributes" => [attr("team.name", team)]}
    common = [attr("session.id", id), attr("user.email", email || "#{id}@acme.com")]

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

  # Claude Code log records of one session of the web team, as
  # `{name, time, attributes}`.
  defp records(session, records) do
    common = [attr("session.id", session), attr("user.email", "#{session}@acme.com")]

    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", "web")]},
          "scopeLogs" => [
            %{
              "logRecords" =>
                for {name, at, attrs} <- records do
                  %{
                    "timeUnixNano" => nanos(at),
                    "body" => %{"stringValue" => "claude_code.#{name}"},
                    "attributes" => common ++ Enum.map(attrs, fn {k, v} -> attr(k, v) end)
                  }
                end
            }
          ]
        }
      ]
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

  @lead %Scope{role: "lead"}
  @member %Scope{role: "member"}
  @admin %Scope{role: "admin"}

  defp attrs(team, at \\ ~N[2026-11-01 09:00:00]),
    do: %{"local_at" => at, "title" => "New model", "team" => team}

  describe "access" do
    test "admins and leads add, edit and remove changes for any team, a member does not" do
      assert {:ok, %Annotation{team: nil} = all} = Annotations.create(@admin, attrs(""))
      assert {:ok, %Annotation{team: "api"} = api} = Annotations.create(@lead, attrs("api"))

      assert {:error, cs} = Annotations.create(@member, attrs("web"))
      assert %{title: [_]} = errors_on(cs)
      assert {:error, _} = Annotations.update(@member, api, %{"title" => "Mine"})
      assert {:error, :forbidden} = Annotations.delete(@member, all)

      assert {:ok, %{team: "web"}} = Annotations.update(@lead, api, %{"team" => "web"})
      assert {:ok, _} = Annotations.delete(@lead, all)
      assert [%{team: "web"}] = Repo.all(Annotation)
    end

    test "a team filter sees all-teams changes and the changes of its teams" do
      {:ok, all} = Annotations.create(@admin, attrs(""))
      {:ok, web} = Annotations.create(@admin, attrs("web"))
      {:ok, api} = Annotations.create(@admin, attrs("api"))

      ids = fn teams ->
        %{teams: teams, visible: :all} |> Annotations.list() |> Enum.map(& &1.id) |> Enum.sort()
      end

      assert ids.(["web"]) == Enum.sort([all.id, web.id])
      assert ids.(:all) == Enum.sort([all.id, web.id, api.id])
    end

    test "a change for one person is for the people who may open their page" do
      at = ~N[2026-11-01 10:00:00]
      {:ok, org} = Annotations.create(@admin, attrs("", at))
      {:ok, ana} = Annotations.create(@admin, Map.put(attrs("", at), "person", "Ana@acme.com"))
      {:ok, _bo} = Annotations.create(@admin, Map.put(attrs("", at), "person", "bo@acme.com"))

      ids = fn access -> access |> Annotations.list() |> Enum.map(& &1.id) |> Enum.sort() end
      assert length(ids.(%{teams: :all, visible: :all})) == 3
      assert ids.(%{teams: :all, visible: ["ana@acme.com"]}) == Enum.sort([org.id, ana.id])

      assert [%{id: id}] = Annotations.for_person(%{teams: :all, visible: :all}, "ana@ACME.com")
      assert id == ana.id

      assert Annotations.for_person(%{teams: :all, visible: ["bo@acme.com"]}, "ana@acme.com") ==
               []

      # A member never gets the numbers of another person.
      member = %Scope{role: "member", user: %Geared.Accounts.User{email: "bo@acme.com"}}
      assert Annotations.filters(member, ana) == :error
      assert {:ok, %{person: nil}} = Annotations.filters(member, org)

      # The charts mark a change for one person only on the charts of that person.
      window = %{since: ~U[2026-10-30 00:00:00Z], until: ~U[2026-11-05 00:00:00Z], teams: :all}
      assert length(Annotations.markers(window, "day")) == 1
      assert length(Annotations.markers(Map.put(window, :person, "ana@acme.com"), "day")) == 2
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

  describe "status/4 for one person" do
    test "has no verdict, and names the overlaps first" do
      comparison = %{status: :ok, reach: nil}
      overlap = %{id: 9, title: "Other"}

      assert Annotations.status(comparison, [], %{status: :one_person}, :unknown) == :one_person

      assert Annotations.status(comparison, [overlap], %{status: :one_person}, :unknown) ==
               {:overlaps, [overlap]}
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
      assert [%{local_at: local}] = Annotations.list(%{teams: :all, visible: :all})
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

    test "a change for one person compares only the data of that person", ctx do
      # Ana works in web before and after the change, next to the 20 other
      # sessions of the team, and delivers one pull request on each side.
      session("ana-b", "web", 5.0, DateTime.add(ctx.annotation.at, -@day), "ana@acme.com")
      session("ana-a", "web", 3.0, DateTime.add(ctx.annotation.at, @day), "ana@acme.com")
      survival(delivery("ana-b", 50, DateTime.add(ctx.annotation.at, -@day)), 0, 80)
      survival(delivery("ana-a", 51, DateTime.add(ctx.annotation.at, @day)), 0, 70)

      {:ok, ana} = Annotations.update(@admin, ctx.annotation, %{"person" => "ana@acme.com"})
      {:ok, filters} = Annotations.filters(@admin, ana)
      rows = Comparison.compare(ana, filters, 7, ctx.now).rows |> Map.new(&{&1.key, &1})

      assert %{before: 5.0, after: 3.0} = rows.spend
      assert %{before: 5.0, after: 3.0, sample: {1, 1}} = rows.cost_per_session
      assert rows.people.before == 1 and rows.people.after == 1
      assert %{before: 0.8, after: 0.7, sample: {1, 1}} = rows.survival
      assert %{status: :one_person} = Geared.Annotations.Impact.estimate(ana, filters, [ana])
    end
  end

  describe "compare/4 tooling rows" do
    setup do
      now = DateTime.utc_now()
      at = DateTime.add(now, -10 * @day)
      session("old", "web", 1.0, DateTime.add(now, -20 * @day))
      b = &DateTime.add(at, -&1 * @day)
      a = &DateTime.add(at, &1 * @day)
      tool = fn at, ok -> {"tool_result", at, [{"tool_name", "Bash"}, {"success", "#{ok}"}]} end

      request = fn at, model, cost, type ->
        {"api_request", at,
         [{"request_id", "r-#{model}-#{cost}-#{type}"}, {"model", model}, {"cost_usd", "#{cost}"}] ++
           [{type, "1000"}]}
      end

      # Before: 2 sessions, 1 approval by hand, 1 of 2 tool calls failed,
      # no skill run, half of the spend in cache reads, $4 Opus and $4 Sonnet.
      records("b1", [
        request.(b.(1), "claude-opus-5-5", 4.0, "cache_read_tokens"),
        tool.(b.(1), false),
        tool.(b.(1), true),
        {"tool_decision", b.(1),
         [{"tool_name", "Bash"}, {"decision", "accept"}, {"source", "user_temporary"}]}
      ])

      records("b2", [request.(b.(2), "claude-sonnet-5-5", 4.0, "input_tokens")])

      # After: 2 sessions, no approval, 1 of 4 tool calls failed, 2 skill
      # runs, no cache read, $1 Opus and $3 Sonnet.
      records("a1", [
        request.(a.(1), "claude-opus-5-5", 1.0, "input_tokens"),
        {"skill_activated", a.(1), [{"skill.name", "review"}]}
        | for(ok <- [true, true, true, false], do: tool.(a.(1), ok))
      ])

      records("a2", [
        request.(a.(2), "claude-sonnet-5-5", 3.0, "input_tokens"),
        {"skill_activated", a.(2), [{"skill.name", "review"}]}
      ])

      annotation = %Annotation{id: 1, at: DateTime.truncate(at, :second), team: "web"}
      filters = %{teams: ["web"], person: nil, agent: nil}
      %{rows: Comparison.compare(annotation, filters, 7, now).rows |> Map.new(&{&1.key, &1})}
    end

    test "show the approvals, tool failures, skill runs and repeated context of both windows",
         %{rows: rows} do
      assert %{before: 0.5, after: +0.0, sample: {2, 2}} = rows.approvals_per_session
      assert %{before: 0.5, after: 0.25, sample: {2, 4}} = rows.tool_failures
      assert %{before: +0.0, after: 1.0} = rows.skill_runs
      assert %{before: 0.5, after: +0.0, change: {:points, -50.0}} = rows.context_share
    end

    test "the model mix shows the share of the spend of each model, the most spend first",
         %{rows: rows} do
      assert %{label: "Model mix: claude-sonnet-5-5", before: 0.5, after: 0.75} =
               rows[{:model, 0}]

      assert %{label: "Model mix: claude-opus-5-5", before: 0.5, after: 0.25} = rows[{:model, 1}]
      refute Map.has_key?(rows, {:model, 2})
    end
  end
end
