defmodule Geared.PersonDataTest do
  use Geared.DataCase, async: false

  alias Geared.{Ingest, PersonData, Repo, Retention, Rollups}

  @email "one@example.org"
  @other "two@example.org"
  @time ~U[2026-12-10 10:00:00.000000Z]

  defp record(session, email) do
    %{
      "timeUnixNano" => "#{DateTime.to_unix(@time, :nanosecond)}",
      "body" => %{"stringValue" => "claude_code.user_prompt"},
      "attributes" =>
        for {key, value} <- [{"session.id", session}, {"user.email", email}], value do
          %{"key" => key, "value" => %{"stringValue" => value}}
        end
    }
  end

  defp body(records), do: %{"resourceLogs" => [%{"scopeLogs" => [%{"logRecords" => records}]}]}
  defp send_log(session, email), do: Ingest.ingest("logs", body([record(session, email)]))

  test "export and confirmed deletion cover threads, sessionless rows, devices, queued work and rollups" do
    send_log("main", @email)
    send_log("other", @other)
    send_log("thread", nil)
    send_log(nil, @email)
    Repo.insert_all("session_facts", [%{session_id: "thread", root: "main"}])

    Repo.insert_all(
      "session_devices",
      for id <- ["thread", "other"] do
        %{
          session_id: id,
          agent: "codex",
          source: "hook",
          device_key: id,
          time: @time,
          received_at: @time
        }
      end
    )

    Repo.insert_all("metric_points", [
      %{name: "seconds", value: 1.0, time: @time, attributes: %{"user.email" => @email}}
    ])

    Rollups.refresh(["main", "thread", "other"])
    Repo.insert_all("rollup_queue", [%{session_id: "main"}])

    assert {:ok, %{counts: counts, confirmation: token}} = PersonData.preview(@email)
    assert counts["events"] == 3
    assert counts["metric_points"] == 1
    assert counts["otlp_payloads"] == 3
    assert counts["session_hours"] > 0
    assert counts["rollup_queue"] > 0
    assert {:ok, %{tables: tables}} = PersonData.export(@email)

    assert [%{email: nil, action: "Server command prepared a person export"} | _] =
             Geared.Instance.recent()

    assert [%{"device_key" => "thread"}] = tables["session_devices"]
    refute JSON.encode!(tables) =~ @other
    assert Map.new(tables, fn {table, rows} -> {table, length(rows)} end) == counts
    assert {:error, :invalid_confirmation} = PersonData.delete(@other, token)
    assert {:error, :invalid_confirmation} = PersonData.delete(@email, nil)
    Repo.query!("UPDATE session_devices SET hostname = 'changed' WHERE session_id = 'thread'")
    assert {:error, :invalid_confirmation} = PersonData.delete(@email, token)

    assert {:ok, preview} = PersonData.preview(@email)
    assert {:ok, %{counts: ^counts}} = PersonData.delete(@email, preview.confirmation)
    assert {:ok, %{counts: empty}} = PersonData.preview(@email)
    assert Enum.all?(empty, fn {_, count} -> count == 0 end)
    assert [["other"]] = Repo.query!("SELECT session_id FROM session_devices").rows
    assert [["other"]] = Repo.query!("SELECT session_id FROM events").rows
    assert [[1]] = Repo.query!("SELECT count(*) FROM otlp_payloads").rows
    assert [["other"]] = Repo.query!("SELECT DISTINCT session_id FROM session_hours").rows
  end

  test "pruned owners and duplicate payloads remain in scope after raw rows expire" do
    send_log("old", @email)
    Rollups.refresh(["old"])
    Repo.query!("UPDATE otlp_payloads SET inserted_at = $1", [DateTime.add(@time, 60)])
    Retention.delete_before(DateTime.add(@time, 1))
    Repo.insert!(%Ingest.Payload{signal: "logs", body: body([record(nil, @email)])})
    Repo.insert!(%Ingest.Payload{signal: "logs", body: %{}, stamp: %{"user.email" => @email}})
    assert {:ok, preview} = PersonData.preview(@email)
    assert preview.counts["pruned_session_owners"] == 1
    assert preview.counts["otlp_payloads"] == 3
    assert preview.counts["session_days"] > 0
    assert {:ok, _} = PersonData.delete(@email, preview.confirmation)

    for table <- ~w(pruned_session_owners session_facts session_days otlp_payloads) do
      assert [[0]] == Repo.query!("SELECT count(*) FROM #{table}").rows
    end
  end

  test "deletion restores the earliest surviving pull request link" do
    url = "https://github.com/example/test/pull/1"

    Repo.insert_all("pull_requests", [
      %{url: url, repo: "example/test", number: 1, state: "open", synced_at: @time}
    ])

    for {id, email, offset} <- [{"first", @email, 0}, {"second", @other, 60}] do
      Repo.insert_all("events", [
        %{
          session_id: id,
          name: "link",
          kind: "pull_request",
          attributes: %{"user.email" => email},
          time: DateTime.add(@time, offset),
          data: %{"url" => url}
        }
      ])
    end

    Geared.Outcomes.refresh_first_links([url])
    assert {:ok, preview} = PersonData.preview(@email)
    assert preview.counts["pull_requests"] == 1
    assert {:ok, _} = PersonData.delete(@email, preview.confirmation)
    assert [["second"]] = Repo.query!("SELECT first_session_id FROM pull_requests").rows
  end

  test "a conflicting owner after preview blocks export and deletion" do
    send_log("shared", @email)
    {:ok, preview} = PersonData.preview(@email)
    send_log("shared", @other)
    Retention.delete_before(DateTime.add(@time, 1))
    assert {:error, :conflicting_owners} = PersonData.export(@email)
    assert {:error, :conflicting_owners} = PersonData.delete(@email, preview.confirmation)
    assert [[nil]] = Repo.query!("SELECT email_digest FROM pruned_session_owners").rows
  end

  test "a retained digest alone identifies the device of a metrics-only session" do
    Repo.insert_all("metric_points", [
      %{
        session_id: "metrics",
        name: "seconds",
        value: 1.0,
        time: @time,
        attributes: %{"user.email" => @email}
      }
    ])

    Retention.delete_before(DateTime.add(@time, 1))

    Repo.insert_all("session_devices", [
      %{
        session_id: "metrics",
        agent: "codex",
        source: "hook",
        device_key: "device",
        time: @time,
        received_at: @time
      }
    ])

    assert {:ok, preview} = PersonData.preview(@email)
    assert preview.counts["session_devices"] == 1
    assert {:ok, _} = PersonData.delete(@email, preview.confirmation)
    assert [[0]] = Repo.query!("SELECT count(*) FROM session_devices").rows
  end

  test "a batch with no derived rows still blocks export of another person's data" do
    Repo.insert!(%Ingest.Payload{
      signal: "logs",
      body: body([record(nil, @email), record(nil, @other)])
    })

    assert {:error, :conflicting_owners} = PersonData.export(@email)
  end

  test "a shared batch cannot expose or cascade to another person's session" do
    Ingest.ingest("logs", body([record("one", @email), record("two", @other)]))
    assert {:error, :conflicting_owners} = PersonData.preview(@email)
    assert {:error, :conflicting_owners} = PersonData.export(@email)
    assert [[2]] = Repo.query!("SELECT count(*) FROM events").rows
  end
end
