defmodule Geared.Notify.EncryptedWebhook do
  @moduledoc """
  An Ecto type that keeps a Slack webhook URL encrypted at rest.

  - Cipher: AES-256-GCM from Erlang `:crypto`, with a new 12-byte nonce for
    each write.
  - Key: 32 bytes from `SECRET_KEY_BASE` through
    `Plug.Crypto.KeyGenerator`, with the salt `"geared webhook v1"`.
  - Column value: base64 of the version byte (1), the nonce, the 16-byte
    tag and the ciphertext. The version byte is also the associated data.

  A value that starts with `https://` is a plain URL from before
  encryption. It loads as it is, and the next write of the setting stores
  it encrypted (`Geared.Notify.Setting.changeset/2`).

  A value that does not decrypt, for example after a change of
  `SECRET_KEY_BASE`, loads as `:unreadable`. Geared then sends nothing to
  it, and the settings page asks for the webhook again.
  """

  use Ecto.Type

  @version 1
  @salt "geared webhook v1"

  @impl true
  def type, do: :string

  @impl true
  def cast(url) when is_binary(url), do: {:ok, url}
  def cast(_value), do: :error

  @impl true
  def dump(url) when is_binary(url), do: {:ok, encrypt(url, secret())}
  def dump(_value), do: :error

  @impl true
  def load("https://" <> _ = url), do: {:ok, url}

  def load(value) when is_binary(value) do
    case decrypt(value, secret()) do
      {:ok, url} -> {:ok, url}
      :error -> {:ok, :unreadable}
    end
  end

  @doc "Encrypts `url` with a key from `secret`, as a column value."
  def encrypt(url, secret) do
    nonce = :crypto.strong_rand_bytes(12)

    {ciphertext, tag} =
      :crypto.crypto_one_time_aead(:aes_256_gcm, key(secret), nonce, url, <<@version>>, true)

    Base.encode64(<<@version, nonce::binary-12, tag::binary-16, ciphertext::binary>>)
  end

  @doc "Decrypts a column value with a key from `secret`: `{:ok, url}` or `:error`."
  def decrypt(value, secret) do
    with {:ok, <<@version, nonce::binary-12, tag::binary-16, ciphertext::binary>>} <-
           Base.decode64(value),
         url when is_binary(url) <-
           :crypto.crypto_one_time_aead(
             :aes_256_gcm,
             key(secret),
             nonce,
             ciphertext,
             <<@version>>,
             tag,
             false
           ) do
      {:ok, url}
    else
      _ -> :error
    end
  end

  defp key(secret), do: Plug.Crypto.KeyGenerator.generate(secret, @salt, length: 32)

  # From the application config, not from the endpoint: the scheduler can
  # read the settings before the endpoint starts.
  defp secret,
    do: :geared |> Application.fetch_env!(GearedWeb.Endpoint) |> Keyword.fetch!(:secret_key_base)
end
