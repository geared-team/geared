defmodule GearedWeb.HookController do
  @moduledoc """
  Receives the JSON of Claude Code and Codex PostToolUse hooks. The response
  is an empty JSON object, which tells Claude Code that the hook makes no
  decision.
  """

  use GearedWeb, :controller

  def create(conn, _params) do
    case Geared.Ingest.accept_hook(
           conn.body_params,
           Map.new(conn.req_headers),
           conn.assigns.ingest_stamp
         ) do
      :ok ->
        json(conn, %{})

      # The buffer is full (`Geared.Ingest.Buffer`).
      {:error, :full} ->
        conn |> put_resp_header("retry-after", "2") |> send_resp(503, "")
    end
  end
end
