defmodule GearedCloud.WorkOS do
  @moduledoc "AuthKit sign-in through WorkOS. Geared owns memberships and sessions."

  @api "https://api.workos.com/user_management"

  defp client_id, do: Application.get_env(:geared, :workos_client_id)

  def configured?, do: is_binary(client_id()) and client_id() != ""

  def require_local(conn, _) do
    if configured?(), do: conn |> Plug.Conn.send_resp(404, "") |> Plug.Conn.halt(), else: conn
  end

  def authorize(extra \\ []) do
    state = random()
    verifier = random()

    query =
      URI.encode_query(
        extra ++
          [
            client_id: client_id(),
            provider: "authkit",
            response_type: "code",
            redirect_uri: GearedWeb.Endpoint.url() <> "/cloud/workos/callback",
            state: state,
            code_challenge_method: "S256",
            code_challenge: Base.url_encode64(:crypto.hash(:sha256, verifier), padding: false)
          ]
      )

    {"#{@api}/authorize?#{query}", {state, verifier, System.system_time(:second) + 600}}
  end

  defp random, do: Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)

  def authenticate({expected, verifier, expires}, %{"code" => code, "state" => state} = params)
      when is_binary(code) and byte_size(code) in 1..4096 and is_binary(state) and
             not is_map_key(params, "error") do
    if configured?() and System.system_time(:second) < expires and
         Plug.Crypto.secure_compare(expected, state) do
      exchange(code, verifier)
    else
      :error
    end
  end

  def authenticate(_, _), do: :error

  def logout_url(sid) do
    query =
      URI.encode_query(session_id: sid, return_to: GearedWeb.Endpoint.url() <> "/cloud/login")

    "#{@api}/sessions/logout?#{query}"
  end

  defp exchange(code, verifier) do
    body = %{
      client_id: client_id(),
      grant_type: "authorization_code",
      code: code,
      code_verifier: verifier
    }

    with {:ok, %{status: 200, body: response}} <-
           Req.post("#{@api}/authenticate",
             json: body,
             redirect: false,
             retry: false,
             receive_timeout: 10_000
           ),
         %{
           "user" => %{"email_verified" => true, "email" => email, "id" => "user_" <> id},
           "access_token" => token
         }
         when is_binary(email) and id != "" and is_binary(token) <- response,
         [_, payload, _] <- String.split(token, "."),
         {:ok, claims} <- Base.url_decode64(payload, padding: false),
         {:ok, %{"sid" => "session_" <> sid, "sub" => "user_" <> ^id}} when sid != "" <-
           JSON.decode(claims) do
      {:ok, email, "session_" <> sid}
    else
      _ -> :error
    end
  end
end
