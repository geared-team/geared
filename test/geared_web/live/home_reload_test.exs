defmodule GearedWeb.HomeReloadTest do
  # The telemetry handler sees the queries of every test, so this module
  # runs alone.
  use GearedWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  # The query of the silent source rule (`Geared.Analytics.Alerts.sources/2`),
  # which reads the raw events.
  @sources "SELECT CASE WHEN $5 THEN team END, agent, source"

  test "an ingest loads the numbers again, but not the silent source check", %{conn: conn} do
    test = self()

    :telemetry.attach(
      "home-reload",
      [:geared, :repo, :query],
      fn _, _, meta, _ -> send(test, if(meta.query =~ @sources, do: :sources, else: :query)) end,
      nil
    )

    on_exit(fn -> :telemetry.detach("home-reload") end)

    {:ok, view, _html} = live(conn, ~p"/")
    assert_received :sources
    flush()

    send(view.pid, {:ingested, :logs})
    assert render(view) =~ "What did the agents deliver, at what cost and human time?"
    assert_received :query
    refute_received :sources
  end

  defp flush do
    receive do
      _ -> flush()
    after
      0 -> :ok
    end
  end
end
