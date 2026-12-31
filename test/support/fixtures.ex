defmodule Geared.Fixtures do
  @moduledoc """
  Synthetic OTLP payloads for Claude Code and Codex.

  `name.json` is the OTLP/JSON body. `name.pb` is the same body encoded with
  the official OpenTelemetry protobuf library, and `name.pb.json` is that
  library's decode of `name.pb`.

  `request_log/1` is a logs body with one model request.
  `pull_request!/1` stores a pull request as the GitHub sync does.
  `week_of_work/4` stores one team week for the change impact.
  """

  @dir "test/support/fixtures"

  def otlp(name), do: "#{@dir}/#{name}.json" |> File.read!() |> JSON.decode!()
  def protobuf(name), do: File.read!("#{@dir}/#{name}.pb")
  def protobuf_reference(name), do: "#{@dir}/#{name}.pb.json" |> File.read!() |> JSON.decode!()

  @doc "An OTLP/JSON logs body with one Claude Code model request, for the request id."
  def request_log(request) do
    %{
      "resourceLogs" => [
        %{
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => "#{System.os_time(:nanosecond)}",
                  "body" => %{"stringValue" => "claude_code.api_request"},
                  "attributes" => [attr("session.id", request), attr("request_id", request)]
                }
              ]
            }
          ]
        }
      ]
    }
  end

  @doc "Stores one priced request per {session, email, cost} for the team in a single payload."
  def sessions(team, rows, at \\ DateTime.add(DateTime.utc_now(), -3600)) do
    records =
      for {id, email, cost} <- rows do
        %{
          "timeUnixNano" => "#{DateTime.to_unix(at, :nanosecond)}",
          "body" => %{"stringValue" => "claude_code.api_request"},
          "attributes" => [
            attr("session.id", id),
            attr("user.email", email),
            attr("request_id", "r-#{id}"),
            attr("cost_usd", "#{cost}")
          ]
        }
      end

    Geared.Ingest.ingest(
      "logs",
      %{"resourceLogs" => [%{"scopeLogs" => [%{"logRecords" => records}]}]},
      %{"team.name" => team}
    )
  end

  def log(name, session, at, attrs) do
    record = %{
      "timeUnixNano" => "#{DateTime.to_unix(at, :nanosecond)}",
      "body" => %{"stringValue" => name},
      "attributes" => [attr("session.id", session) | Enum.map(attrs, fn {k, v} -> attr(k, v) end)]
    }

    Geared.Ingest.ingest("logs", %{
      "resourceLogs" => [%{"scopeLogs" => [%{"logRecords" => [record]}]}]
    })
  end

  # Tool results of one session: `{tool, success, error_type}` for each
  # call. An MCP tool comes as Claude Code sends it with
  # OTEL_LOG_TOOL_DETAILS=1.
  def tool_session(id, team, email, calls) do
    at = DateTime.add(DateTime.utc_now(), -3600)

    records =
      for {{tool, success, error_type}, i} <- Enum.with_index(calls) do
        name =
          case Geared.Analytics.Mcp.parse(tool) do
            {server, name} ->
              [
                attr("tool_name", "mcp_tool"),
                attr(
                  "tool_parameters",
                  JSON.encode!(%{"mcp_server_name" => server, "mcp_tool_name" => name})
                )
              ]

            _ ->
              [attr("tool_name", tool)]
          end

        error = if error_type, do: [attr("error_type", error_type)], else: []

        %{
          "timeUnixNano" => "#{DateTime.to_unix(DateTime.add(at, i), :nanosecond)}",
          "body" => %{"stringValue" => "claude_code.tool_result"},
          "attributes" =>
            [
              attr("session.id", id),
              attr("user.email", email),
              attr("tool_use_id", "#{id}-#{i}"),
              attr("success", success)
            ] ++ name ++ error
        }
      end

    Geared.Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", team)]},
          "scopeLogs" => [%{"logRecords" => records}]
        }
      ]
    })
  end

  @doc "Stores a pull request through `Geared.Outcomes.upsert/1` and returns it."
  def pull_request!(attrs) do
    row =
      %Geared.Outcomes.PullRequest{}
      |> struct!(attrs)
      |> Map.from_struct()
      |> Map.drop([:__meta__, :id, :first_session_id, :first_agent, :first_linked_at])

    Geared.Outcomes.upsert([row])
    Geared.Repo.get_by!(Geared.Outcomes.PullRequest, url: row.url)
  end

  @week 7 * 86_400

  defp attr(k, v), do: %{"key" => to_string(k), "value" => %{"stringValue" => to_string(v)}}
  defp nanos(t), do: "#{DateTime.to_unix(t, :nanosecond)}"

  @doc """
  One team week of the change impact (`Geared.Analytics.TeamWeeks`): one
  session with 5 minutes of human time, and a second session of the same
  team with `merged` agent pull requests that merge in the same week. The
  hook keeps a time only within 30 days, so the links are in a session
  without a prompt: their time does not change the human time.
  """
  def week_of_work(team, week, merged, anchor) do
    at = DateTime.add(anchor, week * @week + 7200)
    id = "#{team}-#{week}"

    record = fn session, name, time, extra ->
      %{
        "timeUnixNano" => nanos(time),
        "body" => %{"stringValue" => "claude_code.#{name}"},
        "attributes" =>
          [attr("session.id", session), attr("user.email", "#{team}@acme.com")] ++ extra
      }
    end

    Geared.Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", team)]},
          "scopeLogs" => [
            %{
              "logRecords" => [
                record.(id, "user_prompt", at, [attr("prompt_length", "40")]),
                record.(id, "api_request", DateTime.add(at, 900), [
                  attr("request_id", "r-#{id}"),
                  attr("cost_usd", "6.0")
                ]),
                record.("#{id}-pr", "api_request", DateTime.add(at, 60), [
                  attr("request_id", "r-#{id}-pr"),
                  attr("cost_usd", "0.0")
                ])
              ]
            }
          ]
        }
      ]
    })

    for n <- 1..merged//1 do
      number = 100 * (week + 10) + n
      url = "https://github.com/acme/#{team}/pull/#{number}"

      Geared.Ingest.hook(
        %{
          "session_id" => "#{id}-pr",
          "tool_use_id" => "t-#{id}-#{n}",
          "tool_input" => %{"command" => "gh pr create --fill"},
          "tool_response" => %{"stdout" => url}
        },
        %{"x-geared-agent" => "claude_code"}
      )

      pull_request!(%{
        url: url,
        repo: "acme/#{team}",
        number: number,
        state: "merged",
        opened_at: DateTime.add(at, 3600),
        merged_at: DateTime.add(at, 7200),
        closed_at: DateTime.add(at, 7200),
        synced_at: DateTime.utc_now(:second)
      })
    end
  end
end
