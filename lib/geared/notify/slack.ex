defmodule Geared.Notify.Slack do
  @moduledoc """
  Posts a message to a Slack incoming webhook. The webhook URL is a secret,
  so this module never logs it or puts it in an error.
  """

  @doc "Returns `:ok` or `{:error, reason}`."
  def post(webhook, payload) do
    options = Application.get_env(:geared, __MODULE__, [])[:req_options] || []

    [url: webhook, json: payload, retry: false, receive_timeout: 10_000]
    |> Keyword.merge(options)
    |> Req.post()
    |> case do
      {:ok, %Req.Response{status: 200}} -> :ok
      {:ok, %Req.Response{status: status}} -> {:error, {:http, status}}
      {:error, %Req.TransportError{reason: reason}} -> {:error, reason}
      {:error, exception} -> {:error, exception.__struct__}
    end
  end
end
