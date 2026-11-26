defmodule GearedWeb.HookController do
  @moduledoc """
  Receives the JSON of Claude Code and Codex PostToolUse hooks. The response
  is an empty JSON object, which tells Claude Code that the hook makes no
  decision.
  """

  use GearedWeb, :controller

  def create(conn, _params) do
    Geared.Ingest.hook(conn.body_params, Map.new(conn.req_headers), conn.assigns.ingest_team)
    json(conn, %{})
  end
end
