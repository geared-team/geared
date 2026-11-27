defmodule GearedWeb.AnatomyTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  # A session of 10 hours with a burst of 100 one-second calls in its first
  # minutes: the calls would touch on the screen, so they merge, and every
  # bar keeps the minimum width.
  test "a long session fits the width, and dense marks merge with a readable width" do
    start = ~U[2026-11-20 08:00:00Z]
    at = &DateTime.add(start, &1)

    calls =
      for k <- 0..99, do: %{s: at.(k * 2), f: at.(k * 2 + 1), title: "Read, 1.0 s"}

    anatomy = %{
      start: start,
      finish: at.(36_000),
      later: [],
      lanes: [
        %{
          key: "running",
          label: "Agent running",
          kind: :bars,
          items: [%{s: start, f: at.(600), title: "a"}]
        },
        %{
          key: "tool:Read",
          label: "Read",
          kind: :bars,
          items: calls ++ [%{s: at.(30_000), f: at.(30_001), title: "Read, 1.0 s"}]
        }
      ]
    }

    doc =
      render_component(&GearedWeb.Anatomy.anatomy/1, id: "a", anatomy: anatomy)
      |> LazyHTML.from_fragment()

    bars = LazyHTML.query(doc, "[id='a-lane-tool:Read'] rect[rx]")

    # The burst is one mark, and the late call is another.
    assert Enum.count(bars) == 2
    assert Enum.all?(bars, &(String.to_float(hd(LazyHTML.attribute(&1, "width"))) >= 2.0))

    assert doc |> LazyHTML.query("[id='a-lane-tool:Read'] title") |> LazyHTML.text() =~
             "Read: 100 marks over"

    # The table view keeps every call.
    assert doc |> LazyHTML.query("#a-table tbody tr") |> Enum.count() == 102
  end
end
