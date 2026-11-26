defmodule Geared.Activity do
  @moduledoc """
  The normalized record of what coding agents did: events and metric points
  with a common `agent`, `kind` and `measure` for every agent.

  OpenTelemetry and agent hooks write here through `Geared.Ingest`, and the
  GitHub sync adds pull request links through `Geared.Outcomes`.
  `Geared.Analytics` reads from here.
  """

  import Ecto.Query
  alias Geared.Repo
  alias Geared.Activity.{Event, SessionFacts}

  @topic "telemetry"

  def topic, do: @topic

  @doc "Tells open pages that new rows arrived from `source`."
  def broadcast(source), do: Phoenix.PubSub.broadcast(Geared.PubSub, @topic, {:ingested, source})

  @doc """
  Inserts rows into `schema` and returns the number of inserted rows.
  Denylisted attributes are removed. A row with a known `source_key` is
  skipped, so a second insert of the same rows inserts nothing. The facts
  of the sessions of the rows (`Geared.Activity.SessionFacts`) follow.
  """
  def insert(schema, rows, payload_id \\ nil) do
    denylist = Application.fetch_env!(:geared, :attribute_denylist)

    count =
      rows
      |> Enum.map(fn row ->
        row
        |> Map.update!(:attributes, &Map.drop(&1, denylist))
        |> Map.put(:payload_id, payload_id)
      end)
      |> Enum.chunk_every(1000)
      |> Enum.reduce(0, fn chunk, total ->
        {count, _} = Repo.insert_all(schema, chunk, on_conflict: :nothing)
        total + count
      end)

    if count > 0,
      do: rows |> Enum.map(& &1[:session_id]) |> Enum.reject(&is_nil/1) |> SessionFacts.refresh()

    count
  end

  @doc "The team of a session, from any of its rows, or nil."
  def session_team(session_id) do
    from(e in Event,
      where:
        e.session_id == ^session_id and not is_nil(fragment("?->>'team.name'", e.attributes)),
      select: fragment("?->>'team.name'", e.attributes),
      limit: 1
    )
    |> Repo.one()
  end

  @doc "The time of the last row from each agent and source, as a map of `{agent, source}`."
  def last_seen do
    from(e in Event,
      where: not is_nil(e.agent),
      group_by: [e.agent, e.source],
      select: {{e.agent, e.source}, max(e.time)}
    )
    |> Repo.all()
    |> Map.new()
  end
end
