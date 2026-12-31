defmodule Geared.Analytics.Fragments do
  @moduledoc "Ecto fragments for the normalized event and metric columns."

  @doc "The OTLP delta temporality, as a literal for queries."
  defmacro delta, do: 1

  defmacro tokens_sql(data) do
    quote do
      fragment(
        "coalesce((?->>'input_tokens')::bigint, 0) + coalesce((?->>'output_tokens')::bigint, 0) + coalesce((?->>'cache_read_tokens')::bigint, 0) + coalesce((?->>'cache_creation_tokens')::bigint, 0)",
        unquote(data),
        unquote(data),
        unquote(data),
        unquote(data)
      )
    end
  end

  defmacro team_sql(attrs), do: quote(do: fragment("?->>'team.name'", unquote(attrs)))

  @doc """
  The person of a row: `user.email`, else the account ID. Both agents send
  them in OpenTelemetry.
  """
  defmacro person_sql(attrs) do
    quote do
      fragment(
        "coalesce(?->>'user.email', ?->>'user.account_id', ?->>'user.id')",
        unquote(attrs),
        unquote(attrs),
        unquote(attrs)
      )
    end
  end
end
