defmodule Geared.Ingest.AttributesTest do
  use Geared.DataCase, async: true, group: :shared_keys

  import Geared.Fixtures

  alias Geared.Activity.{Event, MetricPoint}
  alias Geared.Ingest
  alias Geared.Ingest.{Attributes, Normalize, Otlp}

  @fixtures [
    {"logs", "claude_logs"},
    {"logs", "claude_interactive_logs"},
    {"logs", "claude_skill_logs"},
    {"logs", "codex_logs"},
    {"logs", "codex_tui_logs"},
    {"metrics", "claude_metrics"},
    {"metrics", "claude_interactive_metrics"},
    {"metrics", "codex_metrics"}
  ]

  # Attributes that the synthetic fixtures have and that Geared does not read.
  @dropped ~w(host.id host.arch os.type os.version terminal.type user.account_uuid organization.id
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

      stored = JSON.encode!(payload.body)
      for key <- @dropped, do: refute(stored =~ ~s("key":"#{key}"), "#{name} kept #{key}")
    end

    rows = Repo.all(Event) ++ Repo.all(MetricPoint)
    assert Enum.count_until(rows, 51) > 50
    row_keys = rows |> Enum.flat_map(&Map.keys(&1.attributes)) |> Enum.uniq()
    assert row_keys -- Attributes.keys() == []
    assert "host.name" in row_keys
    assert "team.name" in row_keys and "user.email" in row_keys
  end

  test "rows derived from the stored payload equal the rows from the request" do
    for {signal, name} <- @fixtures do
      body = otlp(name)
      scrubbed = Ingest.scrub(signal, body)

      assert Enum.map(rows(signal, scrubbed), &derived/1) ==
               Enum.map(rows(signal, body), &derived/1),
             name
    end
  end

  test "keeps only the known keys of a JSON body, in the payload and in the rows" do
    secret = %{"stringValue" => "secret-word"}

    nested = %{
      "key" => "trigger",
      "value" => %{
        "kvlistValue" => %{
          "values" => [
            %{"key" => "prompt", "value" => secret},
            %{"key" => "user.email", "value" => %{"stringValue" => "ana@acme.com"}}
          ]
        }
      }
    }

    %{"resourceLogs" => [rl | rest]} = otlp("claude_logs")
    %{"scopeLogs" => [sl | sls]} = rl
    %{"logRecords" => [record | records]} = sl

    record =
      record
      |> Map.put("unknownField", secret)
      |> Map.put("severityText", %{"text" => secret})
      |> Map.update!("attributes", &[nested | &1])

    sl = Map.merge(sl, %{"logRecords" => [record | records], "extra" => [secret]})

    rl =
      Map.merge(rl, %{"scopeLogs" => [sl | sls], "schemaUrl" => %{"url" => "secret-word"}})

    body = %{"resourceLogs" => [rl | rest], "debug" => %{"prompt" => "secret-word"}}
    payload = Ingest.ingest("logs", body)

    stored = JSON.encode!(Repo.get!(Geared.Ingest.Payload, payload.id).body)
    refute stored =~ "secret-word"
    refute stored =~ ~s("debug")
    refute stored =~ ~s("unknownField")
    assert stored =~ ~s("kvlistValue":{"values":[{"key":"user.email")

    rows = Repo.all(Event)
    assert length(rows) == length(Otlp.events(body))
    refute JSON.encode!(Enum.map(rows, &Map.take(&1, [:attributes, :data]))) =~ "secret-word"

    [row] = Enum.filter(rows, &is_map(&1.attributes["trigger"]))
    assert row.attributes["trigger"] == %{"user.email" => "ana@acme.com"}

    # The protobuf path skips unknown fields, so a clean body stays the same.
    clean = otlp("claude_logs")
    assert Ingest.scrub("logs", Ingest.scrub("logs", clean)) == Ingest.scrub("logs", clean)
  end

  test "drops a log body that is free text" do
    body = otlp("codex_logs")
    assert JSON.encode!(body) =~ "credential storage file fallback completed"

    refute JSON.encode!(Ingest.ingest("logs", body).body) =~ "credential storage"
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

    refute JSON.encode!(payload.body) =~ "secret-project"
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
      "UPDATE events SET attributes = attributes || '{\"host.id\": \"ana-mbp\"}'",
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
    assert Repo.get!(Geared.Ingest.Payload, payload.id).body == Ingest.scrub("logs", raw)

    assert Ingest.prune_stored(3) == %{events: 0, metric_points: 0, otlp_payloads: 0}
  end

  test "the host name survives OTLP logs and metrics without a hardware ID" do
    for {signal, fixture, key, schema} <- [
          {"logs", "claude_logs", "resourceLogs", Event},
          {"metrics", "claude_metrics", "resourceMetrics", MetricPoint}
        ] do
      attrs =
        for {k, v} <- [{"host.name", "laptop-01"}, {"host.id", "private-hardware"}],
            do: %{"key" => k, "value" => %{"stringValue" => v}}

      body =
        update_in(otlp(fixture), [key, Access.all(), "resource", "attributes"], &(&1 ++ attrs))

      payload = Ingest.ingest(signal, body)
      assert "host.name" in stored_keys(payload.body)
      refute JSON.encode!(payload.body) =~ "private-hardware"
      assert Enum.any?(Repo.all(schema), &(&1.attributes["host.name"] == "laptop-01"))
    end

    assert [["laptop-01", nil]] =
             Geared.Activity.SessionDevices.for_session(["00000000-0000-4000-8000-000000000001"])
  end
end
