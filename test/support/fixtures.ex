defmodule Geared.Fixtures do
  @moduledoc "Real Claude Code OTLP/JSON payloads with identifiers redacted."

  def otlp(name), do: "test/support/fixtures/#{name}.json" |> File.read!() |> Jason.decode!()
end
