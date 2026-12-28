defmodule GearedWeb.HookControllerTest do
  use GearedWeb.ConnCase, async: true

  alias Geared.Activity.Event
  alias Geared.Repo

  test "stores the commit of a hook call and answers with an empty decision", %{conn: conn} do
    body = %{
      "session_id" => "s1",
      "tool_use_id" => "toolu_1",
      "tool_input" => %{"command" => "git commit -m x"},
      "tool_response" => %{"stdout" => "[main a07bb86] x"}
    }

    conn =
      conn
      |> put_req_header("content-type", "application/json")
      |> put_req_header("x-geared-agent", "claude_code")
      |> put_req_header("x-geared-repo", "https://github.com/acme/shop.git")
      |> post(~p"/v1/hooks", JSON.encode!(body))

    assert json_response(conn, 200) == %{}
    assert [%{data: %{"sha" => "a07bb86", "repo" => "acme/shop"}}] = Repo.all(Event)
  end

  defp event(id) do
    %{
      "id" => id,
      "headers" => %{
        "x-geared-agent" => "codex",
        "x-geared-time" => to_string(System.os_time(:millisecond)),
        "x-geared-team" => "claimed"
      },
      "body" => %{"session_id" => id, "hook_event_name" => "Stop"}
    }
  end

  defp batch(events, conn \\ build_conn()) do
    conn
    |> put_req_header("content-type", "application/json")
    |> post(~p"/v1/hooks/batch", JSON.encode!(%{"events" => events}))
  end

  test "only the request token authenticates and stamps a batch, including a replay" do
    team = Geared.AccountsFixtures.team_fixture("web")
    {:ok, token, _} = Geared.Accounts.create_ingest_token(team, %{name: "laptops"})
    conn = put_req_header(build_conn(), "authorization", "Bearer #{token}")
    context = %{"skills" => [%{"name" => "docs", "listed_bytes" => 12}], "mcp_servers" => []}
    stop = put_in(event("a/1"), ["body", "geared_context"], context)
    embedded = put_in(event("b"), ["headers", "Authorization"], "Bearer #{token}")
    assert batch([embedded]).status == 401

    for _ <- 1..2 do
      assert json_response(batch([stop, embedded], conn), 200) == %{
               "accepted" => ["a/1"],
               "rejected" => ["b"]
             }

      assert [%{session_id: "a/1", attributes: %{"team.name" => "web"}, time: time}] =
               Repo.all(Event)

      assert to_string(DateTime.to_unix(time, :millisecond)) == stop["headers"]["x-geared-time"]

      assert [[[%{"name" => "docs", "listed_bytes" => 12}]]] =
               Repo.query!("SELECT skills FROM session_contexts").rows
    end
  end

  test "a replay keeps one shell signal without claiming a size or a delivery" do
    call =
      put_in(event("shell"), ["body"], %{
        "session_id" => "s",
        "hook_event_name" => "PostToolUse",
        "tool_use_id" => "call_1",
        "tool_name" => "Bash",
        "commit_sha" => "abc1234"
      })

    for _ <- 1..2 do
      assert json_response(batch([call]), 200)["accepted"] == ["shell"]
    end

    assert [%{kind: "tool_metadata", data: %{"tool" => "Bash"}}] = Repo.all(Event)

    assert [%{first_at: nil, hooked: false, delivered: false}] =
             Repo.all(Geared.Activity.SessionFacts)
  end

  test "isolates preparation and database failures from valid neighbors" do
    events = [
      event("first"),
      put_in(event("sql"), ["body", "session_id"], String.duplicate("x", 300)),
      put_in(event("parse"), ["body"], %{
        "session_id" => "s",
        "hook_event_name" => "Usage",
        "message_id" => "m",
        "tokens" => 1
      }),
      put_in(event("time"), ["headers", "x-geared-time"], "invalid"),
      Map.put(event("empty"), "body", %{}),
      event("last")
    ]

    assert json_response(batch(events), 200) == %{
             "accepted" => ["first", "last"],
             "rejected" => ["sql", "parse", "time", "empty"]
           }

    assert Enum.sort(Enum.map(Repo.all(Event), & &1.session_id)) == ["first", "last"]
  end

  test "two events in the same millisecond remain distinct across replays" do
    first = put_in(event("one"), ["body", "hook_event_name"], "Notification")
    second = Map.put(first, "id", "two")

    for events <- [[first, second], [second], [first]] do
      assert json_response(batch(events), 200)["rejected"] == []
    end

    assert Repo.aggregate(Event, :count) == 2
  end

  test "validates the envelope before writing any events" do
    one = event("1")

    for invalid <- [nil, [], [one, %{}], [one, one], [one, event("")]] do
      assert batch(invalid).status == 400
    end

    events = Enum.map(1..101, &event(to_string(&1)))
    assert batch(events).status == 400
    assert Repo.aggregate(Event, :count) == 0
    [_ | hundred] = events
    assert json_response(batch(hundred), 200)["accepted"] == Enum.map(hundred, & &1["id"])
    assert Repo.aggregate(Event, :count) == 100
  end

  test "a delayed batch preserves the latest hostname and timestamp for the installation" do
    id = "abcdef0123456789abcdef0123456789"
    now = System.os_time(:millisecond) - 30_000

    send_event = fn key, offset, host, error ->
      e = event(key)

      headers =
        Map.merge(e["headers"], %{
          "x-geared-time" => to_string(now - offset),
          "x-geared-device-id" => id,
          "x-geared-hostname" => host,
          "x-geared-client-version" => "0.5.1",
          "x-geared-queue-pending" => to_string(offset + 1),
          "x-geared-queue-failed" => "2",
          "x-geared-queue-age-ms" => "invalid",
          "x-geared-last-error" => error,
          "x-geared-error-time" => to_string(now - 120_000)
        })

      e = put_in(e, ["body", "session_id"], "session-abc")
      assert json_response(batch([%{e | "headers" => headers}]), 200)["accepted"] == [key]
    end

    filters = %{
      since: DateTime.add(DateTime.utc_now(), -3600),
      until: DateTime.utc_now(),
      teams: ["claimed"]
    }

    send_event.("new", 0, "laptop", "HTTP 401")
    assert [first] = Geared.Activity.SessionDevices.health(filters)
    send_event.("old", 60_000, "old-name", "token=secret")
    assert [device] = Geared.Activity.SessionDevices.health(filters)
    assert device.id == id and device.hostname == "laptop"
    assert device.version == "0.5.1" and device.error == "HTTP 401"
    assert device.snapshot == %{"pending" => 60_001, "failed" => 2, "age_ms" => nil}
    assert [%{snapshot: snapshot}] = Geared.Operations.cli_queues()
    assert snapshot == device.snapshot
    assert device.time == first.time
    assert NaiveDateTime.compare(device.received, first.received) != :lt
    assert NaiveDateTime.compare(device.received, device.time) == :gt
    refute Enum.any?(Repo.all(Event), &(&1.data["send_error"] == "token=secret"))
    assert [] == Geared.Activity.SessionDevices.health(%{filters | teams: ["another"]})
    send_event.("old", 60_000, "old-name", "token=secret")
    assert [device] == Geared.Activity.SessionDevices.health(filters)
    send_event.("new", 0, "laptop", "HTTP 401")
    assert [%{snapshot: %{"pending" => 1}}] = Geared.Operations.cli_queues()
    assert Repo.aggregate(Event, :count) == 2
    assert %{session_devices: 1} = Geared.Retention.delete_before(DateTime.utc_now())
    assert Geared.Activity.SessionDevices.health(filters) == []
  end
end
