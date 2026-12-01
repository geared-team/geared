defmodule GearedWeb.CostVizTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias Geared.Analytics.CostQuality
  alias GearedWeb.CostViz

  test "a unit under the minimum of deliveries is a dot with the low confidence label" do
    pairs =
      for i <- 1..3 do
        row = %{url: "u#{i}", repo: "acme/api", agent: "codex", sessions: ["s#{i}"], cost: 2.0}
        {row, %{merged: true, escaped: i == 1}}
      end

    {rows, flows} = Enum.unzip(pairs)

    html =
      render_component(&CostViz.quadrant/1,
        id: "q",
        quadrant: CostQuality.quadrant(rows, flows, :agent),
        unit: :agent
      )
      |> LazyHTML.from_fragment()

    assert html |> LazyHTML.query("#q-dot-codex title") |> LazyHTML.text() =~
             "3 delivered changes, 1 reverted or failed (33.3%), $2.00 per change. Low confidence."

    table = html |> LazyHTML.query("#q-table") |> LazyHTML.text()
    assert table =~ "Low confidence: 3 changes"

    # One hollow dot gives no median.
    refute table =~ "Median"
  end
end
