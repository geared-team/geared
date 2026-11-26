defmodule Geared.Ingest.AttributesTest do
  use Geared.DataCase, async: true

  import Geared.Fixtures

  alias Geared.Activity.{Event, MetricPoint}
  alias Geared.Ingest
  alias Geared.Ingest.{Attributes, Normalize, Otlp}

  @fixtures [
    {"logs", "claude_logs"},
    {"logs", "claude_interactive_logs"},
    {"logs", "codex_logs"},
    {"logs", "codex_tui_logs"},
    {"metrics", "claude_metrics"},
    {"metrics", "claude_interactive_metrics"},
    {"metrics", "codex_metrics"}
  ]

  # Attributes that the real captures have and that Geared does not read.
  @dropped ~w(host.name host.arch os.type os.version terminal.type user.account_uuid organization.id
              prompt prompt_text response arguments output)

  defp stored_keys(%{} = map) do
    Enum.flat_map(map, fn
      {k, list} when k in ["attributes", "filteredAttributes", "metadata"] ->
        Enum.map(list, & &1["key"]) ++ stored_keys(list)

      {_k, v} ->
        stored_keys(v)
    end)
  end

  defp stored_keys(list) when is_list(list), do: Enum.flat_map(list, &stored_keys/1)
  defp stored_keys(_value), do: []

  defp rows("logs", body), do: body |> Otlp.events() |> Enum.map(&Normalize.event/1)
  defp rows("metrics", body), do: body |> Otlp.metric_points() |> Enum.map(&Normalize.metric/1)

  # The values that the pages read. The command prefix and the skill come
  # from tool arguments, which only the request body has.
  defp derived(row) do
    row
    |> Map.take([:name, :session_id, :time, :agent, :kind, :measure, :value, :count])
    |> Map.put(:data, Map.drop(row[:data] || %{}, ["command", "skill"]))
  end

  test "stores only the attributes on the allowlist, in the payload and in the rows" do
    for {signal, name} <- @fixtures do
      payload = Ingest.ingest(signal, otlp(name))
      keys = payload.body |> stored_keys() |> Enum.uniq()

      assert keys != []
      assert keys -- Attributes.keys() == [], "#{name}: #{inspect(keys -- Attributes.keys())}"

      stored = Jason.encode!(payload.body)
      for key <- @dropped, do: refute(stored =~ ~s("key":"#{key}"), "#{name} kept #{key}")
    end

    rows = Repo.all(Event) ++ Repo.all(MetricPoint)
    assert length(rows) > 50
    row_keys = rows |> Enum.flat_map(&Map.keys(&1.attributes)) |> Enum.uniq()
    assert row_keys -- Attributes.keys() == []
    assert "team.name" in row_keys and "user.email" in row_keys
  end

  test "rows derived from the stored payload equal the rows from the request" do
    for {signal, name} <- @fixtures do
      body = otlp(name)
      scrubbed = Ingest.scrub(body)

      assert Enum.map(rows(signal, scrubbed), &derived/1) ==
               Enum.map(rows(signal, body), &derived/1),
             name
    end
  end

  test "drops a log body that is free text" do
    body = otlp("codex_logs")
    assert Jason.encode!(body) =~ "credential storage file fallback completed"

    refute Jason.encode!(Ingest.ingest("logs", body).body) =~ "credential storage"
  end

  test "keeps the status code of an API error and never the message" do
    attr = fn k, v -> %{"key" => k, "value" => %{"stringValue" => v}} end

    record = %{
      "timeUnixNano" => "1764151200000000000",
      "body" => %{"stringValue" => "claude_code.api_error"},
      "attributes" => [
        attr.("session.id", "s1"),
        attr.("status_code", "529"),
        attr.("error", "Overloaded: the request for /home/ana/secret-project failed")
      ]
    }

    body = %{"resourceLogs" => [%{"scopeLogs" => [%{"logRecords" => [record]}]}]}
    payload = Ingest.ingest("logs", body)

    refute Jason.encode!(payload.body) =~ "secret-project"
    [event] = Repo.all(Event)
    assert event.kind == "api_error"
    assert event.data == %{"status_code" => "529"}
    assert event.attributes == %{"session.id" => "s1", "status_code" => "529"}
  end

  test "prune_stored removes what older versions stored" do
    raw = otlp("claude_logs")
    payload = Ingest.ingest("logs", raw)
    Ingest.ingest("metrics", otlp("codex_metrics"))

    # The shapes from before the allowlist: the whole body, every
    # attribute, and the error message of an API error.
    Repo.query!("UPDATE otlp_payloads SET body = $2 WHERE id = $1", [payload.id, raw])

    Repo.query!(
      "UPDATE events SET attributes = attributes || '{\"host.name\": \"ana-mbp\"}'",
      []
    )

    Repo.query!("UPDATE metric_points SET attributes = attributes || '{\"os\": \"macos\"}'", [])
    [first | _] = Repo.all(from e in Event, order_by: e.id)

    Repo.query!(
      "UPDATE events SET kind = 'api_error', data = '{\"status_code\": \"500\", \"error\": \"x\"}' WHERE id = $1",
      [first.id]
    )

    counts = Ingest.prune_stored(3)
    events = Repo.all(Event)
    points = Repo.all(MetricPoint)

    assert counts == %{
             events: length(events),
             metric_points: length(points),
             otlp_payloads: 1
           }

    assert Enum.all?(events ++ points, &(Map.keys(&1.attributes) -- Attributes.keys() == []))
    assert Repo.get!(Event, first.id).data == %{"status_code" => "500"}
    assert Repo.get!(Geared.Ingest.Payload, payload.id).body == Ingest.scrub(raw)

    assert Ingest.prune_stored(3) == %{events: 0, metric_points: 0, otlp_payloads: 0}
  end
end
