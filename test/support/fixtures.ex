defmodule Geared.Fixtures do
  @moduledoc """
  Real Claude Code and Codex OTLP payloads with identifiers redacted.

  `name.json` is the OTLP/JSON body. `name.pb` is the same body encoded with
  the official OpenTelemetry protobuf library, and `name.pb.json` is that
  library's decode of `name.pb`.
  """

  @dir "test/support/fixtures"

  def otlp(name), do: "#{@dir}/#{name}.json" |> File.read!() |> Jason.decode!()
  def protobuf(name), do: File.read!("#{@dir}/#{name}.pb")
  def protobuf_reference(name), do: "#{@dir}/#{name}.pb.json" |> File.read!() |> Jason.decode!()
end
