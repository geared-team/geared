defmodule GearedWeb.DeliveryVizTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest
  alias GearedWeb.DeliveryViz

  @t ~N[2026-11-10 12:00:00]

  defp change(n, person, agent \\ "claude_code", cost \\ 1.0, at \\ @t, team \\ nil) do
    %{
      url: "https://github.com/acme/api/pull/#{n}",
      team: team,
      number: n,
      title: "Change #{n}",
      person: person,
      agent: agent,
      cost: cost,
      local: at
    }
  end

  defp people(n), do: for(i <- 1..n, do: %{person: "p#{i}@acme.dev", spend: 1.0 * i})

  describe "lanes/3" do
    test "up to 25 people get a lane each, in groups by team, and a person who only spent keeps a lane" do
      people = people(25)
      team_of = Map.new(people, &{&1.person, if(&1.spend > 12, do: "web", else: "api")})

      changes = [
        change(1, "p1@acme.dev", "claude_code", 1.0, @t, "api"),
        change(2, "p1@acme.dev", "claude_code", 1.0, @t, "api"),
        change(3, "p20@acme.dev", "claude_code", 1.0, @t, "web")
      ]

      laid = DeliveryViz.lanes(people, changes, team_of)

      assert laid.kind == :people
      assert length(laid.lanes) == 25
      assert laid.groups?
      # api has 2 merges, web 1, so api comes first, its busiest person first.
      assert hd(laid.lanes).label == "p1@acme.dev"
      assert Enum.map(Enum.take(laid.lanes, 12), & &1.team) |> Enum.uniq() == ["api"]
      assert laid.idle == 23
      assert hd(laid.lanes).per_change == 0.5
    end

    test "above 25 people, a lane for each team when there are teams" do
      people = people(26)
      team_of = Map.new(people, &{&1.person, if(&1.spend > 13, do: "web", else: "api")})

      laid =
        DeliveryViz.lanes(people, [change(1, "p26@acme.dev", "codex", 1.0, @t, "web")], team_of)

      assert laid.kind == :teams
      assert Enum.map(laid.lanes, & &1.label) == ["web", "api"]
      assert Enum.map(laid.lanes, & &1.people) == [13, 13]
    end

    test "a change keeps the team of its session, also for a person without a session in the window" do
      # ana merged a platform change and has no row in team_of.
      people = people(26)
      team_of = Map.new(people, &{&1.person, if(&1.spend > 13, do: "web", else: "api")})
      changes = [change(1, "ana@acme.dev", "claude_code", 1.0, @t, "platform")]

      laid = DeliveryViz.lanes(people, changes, team_of)
      platform = Enum.find(laid.lanes, &(&1.key == "platform"))
      assert platform.merged == 1 and platform.people == 1
      refute Enum.any?(laid.lanes, &(&1.key == nil))

      small =
        DeliveryViz.lanes([%{person: "bo@acme.dev", spend: 1.0}], changes, %{
          "bo@acme.dev" => "web"
        })

      assert Enum.map(small.lanes, &{&1.label, &1.team}) == [
               {"ana@acme.dev", "platform"},
               {"bo@acme.dev", "web"}
             ]
    end

    test "above 25 people without teams, the 25 busiest people and the rest as more" do
      changes = [change(1, "p3@acme.dev", "claude_code", 1.0, @t, "web"), change(2, nil)]
      laid = DeliveryViz.lanes(people(26), changes, nil)

      assert laid.kind == :people
      assert length(laid.lanes) == 25
      # The rest is 2 people. The "No person" lane is shown, so it is not in `more`.
      assert laid.more == 2
      refute laid.groups?

      assert Enum.map(Enum.take(laid.lanes, 2), & &1.label) |> Enum.sort() == [
               "No person",
               "p3@acme.dev"
             ]
    end
  end

  test "weekly/2 averages each agent and week, and a week with fewer than 5 changes is thin" do
    week2 = ~N[2026-11-17 09:00:00]

    changes =
      for(i <- 1..5, do: change(i, "a@acme.dev", "claude_code", 1.0 * i)) ++
        [
          change(6, "a@acme.dev", "claude_code", 10.0, week2),
          change(7, "a@acme.dev", "codex", nil)
        ]

    assert %{"claude_code" => [first, second]} = DeliveryViz.weekly(changes, "week")
    assert first == %{bucket: ~N[2026-11-09 00:00:00], average: 3.0, count: 5, thin?: false}
    assert second.thin? and second.average == 10.0
  end

  test "index/1 gives each value as a share of the largest one" do
    assert DeliveryViz.index([2, 4, 0]) == [0.5, 1.0, 0.0]
    assert DeliveryViz.index([0, 0]) == [0.0, 0.0]
  end

  describe "headlines" do
    test "the cost headline names each agent with a price, the most changes first" do
      one = [change(1, "a", "claude_code", 20.0), change(2, "a", "codex", nil)]
      assert DeliveryViz.cost_text(one) == "A merged change costs $20.00 on average."

      two = one ++ [change(3, "a", "codex", 1.0), change(4, "a", "codex", 2.0)]

      assert DeliveryViz.cost_text(two) ==
               "A Codex change costs $1.50 on average, a Claude Code change $20.00."
    end

    test "the lanes headline says when spend and merges peaked" do
      [b1, b2] = [~N[2026-11-09 00:00:00], ~N[2026-11-16 00:00:00]]
      changes = [change(1, "ana@acme.dev"), change(2, "bo@acme.dev")]
      laid = DeliveryViz.lanes([%{person: "cy@acme.dev", spend: 3.0}], changes, nil)

      text =
        DeliveryViz.lanes_text(
          laid,
          changes,
          [b1, b2],
          %{b1 => 5.0, b2 => 1.0},
          %{b2 => 2},
          "week"
        )

      assert text.headline ==
               "2 changes merged by 2 people. Spend peaked in the week of Nov 9, merges in the week of Nov 16."

      assert text.takeaway ==
               "ana merged the most changes (1). 1 person spent money and merged nothing."

      same = DeliveryViz.lanes_text(laid, changes, [b1, b2], %{b2 => 5.0}, %{b2 => 2}, "week")
      assert same.headline =~ "Spend and merges both peaked in the week of Nov 16."

      nobody = [change(3, nil)]
      laid = DeliveryViz.lanes([], nobody, nil)
      text = DeliveryViz.lanes_text(laid, nobody, [b1], %{}, %{b1 => 1}, "week")
      assert text.headline == "1 change merged. Merges peaked in the week of Nov 9."
      assert text.takeaway == ""
    end
  end

  describe "cost_dots/1" do
    defp render_dots(n) do
      changes = for i <- 1..n, do: change(i, "a@acme.dev", "claude_code", 1.0 + rem(i, 7))

      render_component(&DeliveryViz.cost_dots/1,
        id: "dots",
        changes: changes,
        since: ~N[2026-11-01 00:00:00],
        until: ~N[2026-11-30 00:00:00],
        bucket: "week"
      )
      |> LazyHTML.from_fragment()
    end

    test "up to 600 changes, each change is a dot" do
      html = render_dots(600)
      assert html |> LazyHTML.query("circle[fill-opacity='0.8']") |> Enum.count() == 600
      assert html |> LazyHTML.query("path[stroke-linecap='round']") |> Enum.count() == 0
    end

    test "a change that cost nothing sits on the floor of the axis" do
      html =
        render_component(&DeliveryViz.cost_dots/1,
          id: "zero",
          changes: [change(1, "a@acme.dev", "claude_code", 0.0)],
          since: ~N[2026-11-01 00:00:00],
          until: ~N[2026-11-30 00:00:00],
          bucket: "week"
        )
        |> LazyHTML.from_fragment()

      assert html |> LazyHTML.query("circle[fill-opacity='0.8']") |> Enum.count() == 1
    end

    test "above 600 changes, the dots are paths" do
      html = render_dots(601)
      assert html |> LazyHTML.query("circle[fill-opacity='0.8']") |> Enum.count() == 0
      assert html |> LazyHTML.query("path[stroke-linecap='round']") |> Enum.count() > 0
    end
  end
end
