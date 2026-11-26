defmodule Geared.Notify.Slack do
  @moduledoc """
  Posts a message to a Slack incoming webhook. The webhook URL is a secret,
  so this module never logs it or puts it in an error.

  `classify/1` reads the answer of Slack, as the Slack docs for incoming
  webhooks describe it:

  - `:sent`: status 200, body `ok`.
  - `{:permanent, reason}`: the webhook does not work any more, for example
    404 `no_service` or 410 `channel_is_archived`. A new send fails too.
  - `{:retry, reason, seconds}`: 429 with the `Retry-After` header in
    seconds. Send again after that time.
  - `{:retry, reason, nil}`: any other answer, such as a 5xx, a 400, or a
    transport error. Send again on the next run.
  """

  @permanent_statuses [403, 404, 410]
  @permanent_bodies ~w(action_prohibited channel_is_archived channel_not_found invalid_token
                       no_active_hooks no_service no_team team_disabled)

  @doc "Posts the payload. Returns the result of `classify/1`."
  def post(webhook, payload) do
    case Req.post(url: webhook, json: payload, retry: false, receive_timeout: 10_000) do
      {:ok, response} -> classify(response)
      {:error, exception} -> classify(exception)
    end
  end

  @doc "The result of a send, from the response or the exception of Req."
  def classify(%Req.Response{status: 200}), do: :sent

  def classify(%Req.Response{status: 429} = response),
    do: {:retry, reason(response), retry_after(response)}

  def classify(%Req.Response{status: status, body: body} = response)
      when status in @permanent_statuses or body in @permanent_bodies,
      do: {:permanent, reason(response)}

  def classify(%Req.Response{} = response), do: {:retry, reason(response), nil}
  def classify(%Req.TransportError{reason: reason}), do: {:retry, inspect(reason), nil}
  def classify(exception), do: {:retry, inspect(exception.__struct__), nil}

  defp reason(%Req.Response{status: status, body: body}) when is_binary(body) and body != "",
    do: "HTTP #{status} #{String.slice(body, 0, 100)}"

  defp reason(%Req.Response{status: status}), do: "HTTP #{status}"

  defp retry_after(response) do
    with [value | _] <- Req.Response.get_header(response, "retry-after"),
         {seconds, ""} when seconds >= 0 <- Integer.parse(value) do
      seconds
    else
      _other -> nil
    end
  end
end
