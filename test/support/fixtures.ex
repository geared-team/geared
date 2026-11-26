defmodule Geared.Fixtures do
  @moduledoc """
  Real Claude Code and Codex OTLP payloads with identifiers redacted.

  `name.json` is the OTLP/JSON body. `name.pb` is the same body encoded with
  the official OpenTelemetry protobuf library, and `name.pb.json` is that
  library's decode of `name.pb`.

  `pull_request!/1` stores a pull request as the GitHub sync does.
  """

  @dir "test/support/fixtures"

  def otlp(name), do: "#{@dir}/#{name}.json" |> File.read!() |> Jason.decode!()
  def protobuf(name), do: File.read!("#{@dir}/#{name}.pb")
  def protobuf_reference(name), do: "#{@dir}/#{name}.pb.json" |> File.read!() |> Jason.decode!()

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
end
