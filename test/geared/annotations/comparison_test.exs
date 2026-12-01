defmodule Geared.Annotations.ComparisonTest do
  use ExUnit.Case, async: true

  alias Geared.Annotations.Comparison

  @at ~U[2026-11-10 12:00:00Z]
  @day 86_400

  describe "windows/3" do
    test "gives two full windows of the chosen days when now is far enough" do
      w = Comparison.windows(@at, 14, DateTime.add(@at, 30 * @day))

      assert w.length == 14 * @day
      assert w.before == {DateTime.add(@at, -14 * @day), @at}
      assert w.after == {@at, DateTime.add(@at, 14 * @day)}
    end

    test "a window that ends exactly at now is complete" do
      assert Comparison.windows(@at, 7, DateTime.add(@at, 7 * @day)).length == 7 * @day
    end

    test "cuts both windows at now, so they stay equal" do
      now = DateTime.add(@at, 5 * @day + 3600)
      w = Comparison.windows(@at, 14, now)

      assert w.length == 5 * @day + 3600
      assert w.full == 14 * @day
      assert w.after == {@at, now}
      assert w.before == {DateTime.add(@at, -(5 * @day + 3600)), @at}
    end

    test "has no time for an annotation at now or in the future" do
      assert Comparison.windows(@at, 14, @at).length == 0
      assert Comparison.windows(@at, 14, DateTime.add(@at, -@day)).length == 0
    end
  end

  describe "row/4" do
    @spec_usd %{key: :cost, unit: :usd}

    test "a known row has its change for any sample" do
      assert %{status: :ok, before: 2.0, after: 1.0, change: {:percent, -50.0}} =
               Comparison.row(@spec_usd, {2.0, 1.0}, {1, 40})
    end

    test "a share changes in percentage points" do
      row = Comparison.row(%{unit: :share}, {0.1, 0.25}, {10, 10})
      assert {:points, points} = row.change
      assert_in_delta points, 15.0, 1.0e-9
    end

    test "a missing value is unknown, whatever the sample" do
      assert %{status: :unknown, change: nil} = Comparison.row(@spec_usd, {nil, 1.0}, {50, 50})
      assert %{status: :unknown} = Comparison.row(@spec_usd, {1.0, nil}, {50, 50})
    end

    test "a zero before value has no percent change" do
      assert %{status: :ok, change: nil} = Comparison.row(%{unit: :count}, {0, 3}, {10, 10})
    end
  end

  describe "overlaps/3" do
    defp a(id, team, at, repo \\ nil), do: %{id: id, team: team, repo: repo, at: at}

    setup do
      %{w: Comparison.windows(@at, 7, DateTime.add(@at, 30 * @day))}
    end

    test "an all-teams annotation meets a team annotation, in both directions", %{w: w} do
      team = a(1, "web", @at)
      all = a(2, nil, DateTime.add(@at, @day))

      assert Comparison.overlaps(team, [team, all], w) == [all]

      assert Comparison.overlaps(%{all | at: @at}, [%{team | at: DateTime.add(@at, @day)}], w) !=
               []
    end

    test "annotations of two teams do not meet, and the repository does not narrow", %{w: w} do
      selected = a(1, "web", @at, "acme/web")
      other_team = a(2, "api", DateTime.add(@at, @day))
      other_repo = a(3, "web", DateTime.add(@at, @day), "acme/other")

      assert Comparison.overlaps(selected, [other_team, other_repo], w) == [other_repo]
    end

    test "changes for two people do not meet, a change for everyone meets both", %{w: w} do
      ana = Map.put(a(1, nil, @at), :person, "ana@acme.com")
      bo = Map.put(a(2, nil, DateTime.add(@at, @day)), :person, "bo@acme.com")
      ana_again = Map.put(a(3, "web", DateTime.add(@at, @day)), :person, "Ana@acme.com")
      everyone = a(4, "web", DateTime.add(@at, @day))

      assert Comparison.overlaps(ana, [bo, ana_again, everyone], w) == [ana_again, everyone]

      # A change for one person does not hide the result of a change for everyone.
      assert Comparison.overlaps(%{everyone | at: @at}, [%{ana | at: DateTime.add(@at, @day)}], w) ==
               []
    end

    test "the start of the before window is inside, the end of the after window is not", %{w: w} do
      {since, _} = w.before
      {_, until} = w.after
      first = a(2, "web", since)
      last = a(3, "web", until)
      just_before = a(4, "web", DateTime.add(since, -1))

      assert Comparison.overlaps(a(1, "web", @at), [first, last, just_before], w) == [first]
    end
  end

  describe "survival_age/2" do
    test "takes the oldest age where both windows reach 5 pull requests" do
      assert Comparison.survival_age(%{0 => 9, 7 => 9}, %{0 => 9, 7 => 5}) == 7
      assert Comparison.survival_age(%{0 => 9, 7 => 9}, %{0 => 9, 7 => 4}) == 0
    end

    test "takes the age with the most pull requests when no age reaches the minimum" do
      assert Comparison.survival_age(%{0 => 4, 7 => 3}, %{0 => 3, 7 => 2}) == 0
    end

    test "is nil when the windows share no age" do
      assert Comparison.survival_age(%{7 => 9}, %{0 => 9}) == nil
      assert Comparison.survival_age(%{}, %{}) == nil
    end
  end
end
