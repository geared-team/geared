defmodule GearedWeb.PeopleSectionsTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest
  alias GearedWeb.PeopleSections

  defp row(person, ratio, deliveries, hours) do
    %{
      person: person,
      ratio: ratio,
      deliveries: deliveries,
      autonomous_deliveries: 0,
      human_hours: hours,
      spend_per_delivery: nil,
      escape: nil,
      median_size: nil,
      sized: 0,
      stage: nil,
      stage_rank: nil,
      days: nil,
      weekly: nil,
      practices: nil
    }
  end

  test "a ratio from a small sample sorts after the stable ratios in both directions" do
    rows = [
      row("small@acme.dev", 0.9, 2, 3.0),
      row("high@acme.dev", 0.5, 20, 40.0),
      row("low@acme.dev", 0.2, 12, 60.0),
      row("none@acme.dev", nil, 0, 1.0),
      row(nil, 0.4, 5, 12.0)
    ]

    names = &Enum.map(&1, fn r -> r.person end)

    assert names.(PeopleSections.sort(rows, "leverage", "desc")) ==
             ["high@acme.dev", "low@acme.dev", "small@acme.dev", "none@acme.dev", nil]

    assert names.(PeopleSections.sort(rows, "leverage", "asc")) ==
             ["low@acme.dev", "high@acme.dev", "small@acme.dev", "none@acme.dev", nil]
  end

  test "a change of a count with fewer than 10 events in a period is within noise" do
    full = fn deliveries ->
      %{row("ana@acme.dev", 1.0, deliveries, 40.0) | spend_per_delivery: 2.0}
      |> Map.merge(%{spend: 2.0 * deliveries, sessions: 30})
    end

    cells = fn now, before ->
      html =
        render_component(&PeopleSections.numbers_table/1,
          rows: [Map.put(now, :previous, before)],
          teams: %{},
          sort: "person",
          dir: "asc",
          outcomes: true,
          href: fn _, _ -> "/people" end
        )

      html |> LazyHTML.from_fragment() |> LazyHTML.text()
    end

    assert cells.(full.(2), full.(1)) =~ "↑ 100%, within noise"
    refute cells.(full.(2), full.(1)) =~ "better"
    assert cells.(full.(24), full.(12)) =~ "↑ 100%, better"
  end
end
