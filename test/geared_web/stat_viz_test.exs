defmodule GearedWeb.StatVizTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias GearedWeb.StatViz

  defp metric(status) do
    %{
      key: :leverage,
      label: "Leverage",
      status: status,
      method: if(status == :ok, do: :comparison),
      effect: if(status == :ok, do: 0.4),
      low: if(status == :ok, do: 0.1),
      high: if(status == :ok, do: 0.7),
      series:
        for k <- -3..2 do
          %{week: k, treated: 1.0 + max(k, -1) * 0.1, control: 0.8, expected: 1.0}
        end
    }
  end

  defp impact(status) do
    render_component(&StatViz.impact/1,
      id: "c",
      metric: metric(status),
      format: &Float.to_string/1,
      tick: &Float.to_string/1,
      effect_format: &Float.to_string/1
    )
    |> LazyHTML.from_fragment()
  end

  test "the impact chart draws the effect band only for an estimate" do
    ok = impact(:ok)
    assert ok |> LazyHTML.query("svg[aria-label^='Estimated effect 0.4']") |> Enum.count() == 1
    assert ok |> LazyHTML.query("#c-table tbody tr") |> Enum.count() == 6

    assert impact(:small) |> LazyHTML.query("svg[aria-label^='Estimated effect']") |> Enum.count() ==
             0
  end
end
