defmodule GearedWeb.HookController do
  @moduledoc """
  Receives the JSON of Claude Code and Codex PostToolUse hooks. The response
  is an empty JSON object, which tells Claude Code that the hook makes no
  decision.
  """

  use GearedWeb, :controller

  def action(conn, opts) do
    Geared.Tenant.run(conn.assigns.ingest_tenant, fn -> super(conn, opts) end)
  end

  def batch(conn, _params) do
    with %{"events" => events} when is_list(events) and length(events) in 1..100 <-
           conn.body_params,
         ids = for(%{"id" => id} <- events, is_binary(id) and id != "", do: id),
         true <- length(Enum.uniq(ids)) == length(events) do
      case Geared.Ingest.hook_batch(events, conn.assigns.ingest_stamp) do
        {:ok, accepted} -> json(conn, %{accepted: accepted, rejected: ids -- accepted})
        :retry -> conn |> put_resp_header("retry-after", "2") |> send_resp(503, "")
      end
    else
      _ ->
        conn
        |> put_status(400)
        |> json(%{error: "Send 1 to 100 events with unique nonempty string IDs."})
    end
  end

  def create(conn, _params) do
    case Geared.Ingest.accept_hook(
           conn.body_params,
           Map.new(conn.req_headers),
           conn.assigns.ingest_stamp
         ) do
      :ok ->
        json(conn, %{})

      {:error, reason} when reason in [:full, :unavailable] ->
        conn |> put_resp_header("retry-after", "2") |> send_resp(503, "")
    end
  end
end
