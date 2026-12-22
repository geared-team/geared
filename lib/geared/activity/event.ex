defmodule Geared.Activity.Event do
  @moduledoc """
  One row for each log event or hook call, with a common `kind`
  (`Geared.Ingest.Normalize`, `Geared.Ingest.Hook`).
  """

  use Ecto.Schema

  @signals ~w(permission_mode notification permission_request tool_metadata tool_failure session_end interrupt agent_response mcp_connection compaction_start compaction_end)

  @doc """
  The kinds of signal rows. A signal row says something about a session (a
  change of permission mode, a notification, the end of the session), but
  it is not agent work. Signal rows do not move the end of a turn, the
  first and last time of a session or the session counts. Only the turn
  rows read them, for the features of a turn
  (`Geared.Analytics.TurnClasses`). The connections of MCP servers are
  signal rows too: the toolset page reads their failures
  (`Geared.Analytics.Mcp.connection_failures/1`).
  """
  def signals, do: @signals

  schema "events" do
    field :payload_id, :id
    field :source, :string, default: "otel"
    field :source_key, :string
    field :record_hash, :integer
    field :agent, :string
    field :name, :string
    field :kind, :string
    field :session_id, :string
    field :time, :utc_datetime_usec
    field :data, :map, default: %{}
    field :attributes, :map
  end
end
