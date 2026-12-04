defmodule Geared.Fixtures do
  @moduledoc """
  Real Claude Code and Codex OTLP payloads with identifiers redacted.

  `name.json` is the OTLP/JSON body. `name.pb` is the same body encoded with
  the official OpenTelemetry protobuf library, and `name.pb.json` is that
  library's decode of `name.pb`.

  `request_log/1` is a logs body with one model request.
  `pull_request!/1` stores a pull request as the GitHub sync does.
  `week_of_work/4` stores one team week for the change impact.
  """

  @dir "test/support/fixtures"

  def otlp(name), do: "#{@dir}/#{name}.json" |> File.read!() |> Jason.decode!()
  def protobuf(name), do: File.read!("#{@dir}/#{name}.pb")
  def protobuf_reference(name), do: "#{@dir}/#{name}.pb.json" |> File.read!() |> Jason.decode!()

  @doc "An OTLP/JSON logs body with one Claude Code model request, for the request id."
  def request_log(request) do
    attr = fn k, v -> %{"key" => k, "value" => %{"stringValue" => v}} end

    %{
      "resourceLogs" => [
        %{
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => "#{System.os_time(:nanosecond)}",
                  "body" => %{"stringValue" => "claude_code.api_request"},
                  "attributes" => [attr.("session.id", request), attr.("request_id", request)]
                }
              ]
            }
          ]
        }
      ]
    }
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

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => v}}
  defp nanos(t), do: "#{DateTime.to_unix(t, :nanosecond)}"

  @doc """
  One team week of the change impact (`Geared.Analytics.TeamWeeks`): one
  session with 15 minutes of human time, and a second session of the same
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
