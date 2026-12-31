defmodule Geared.Integrations do
  @moduledoc "Encrypted organization credentials for GitHub, SMTP and cost reports."

  import Ecto.Query
  alias Geared.Accounts.User
  alias Geared.Integrations.Setting
  alias Geared.Notify.EncryptedWebhook
  alias Geared.{Instance, Mailer, Repo}

  if Application.compile_env(:geared, :cloud) do
    def github_configured? do
      not is_nil(GearedCloud.GitHubInstallations.current()) or
        is_binary(configured_github_token())
    end

    def github_token do
      case GearedCloud.GitHubInstallations.token() do
        {:ok, token} -> token
        :not_installed -> configured_github_token()
        :error -> nil
      end
    end
  else
    def github_configured?, do: is_binary(configured_github_token())
    def github_token, do: configured_github_token()
  end

  defp configured_github_token do
    case resolve(:github) do
      :environment -> Application.fetch_env!(:geared, :github)[:token]
      {:saved, token} -> token
      _ -> nil
    end
  end

  def smtp do
    case resolve(:smtp) do
      {:saved, settings} -> {:ok, settings["from"], smtp_options(settings)}
      :unreadable -> {:error, :unreadable}
      _ -> :default
    end
  end

  def status(service) do
    case resolve(service) do
      {:saved, _} -> :saved
      state -> state
    end
  end

  @providers [chatgpt: "ChatGPT Enterprise", claude: "Claude Enterprise"]
  @provider_ids Keyword.keys(@providers)
  @services [:github, :smtp] ++ @provider_ids

  def providers, do: @providers
  def services, do: @services

  def cost_report(%User{} = actor, provider, first, last)
      when provider in @provider_ids do
    with true <- Geared.Accounts.admin?(actor),
         {:saved, key} <- resolve(provider) do
      Geared.Billing.Client.fetch(provider, key, first, last)
    else
      false -> {:error, :forbidden}
      state -> {:error, state}
    end
  end

  defp overridden?(service) when service in @provider_ids, do: false

  defp overridden?(:github),
    do:
      is_nil(Geared.Tenant.id()) and
        Application.get_env(:geared, :github, [])[:token] not in [nil, ""]

  defp overridden?(:smtp), do: Application.get_env(:geared, Mailer, [])[:relay] not in [nil, ""]

  defp resolve(service) do
    cond do
      overridden?(service) -> :environment
      setting = Repo.get(Setting, Atom.to_string(service)) -> decrypt(service, setting)
      true -> :unset
    end
  end

  defp decrypt(service, setting) do
    with {:ok, json} <- EncryptedWebhook.decrypt(setting.ciphertext, secret(service)),
         {:ok, value} <- JSON.decode(json) do
      {:saved, value}
    else
      _ -> :unreadable
    end
  end

  defp secret(service) do
    base = Application.fetch_env!(:geared, GearedWeb.Endpoint) |> Keyword.fetch!(:secret_key_base)
    Plug.Crypto.KeyGenerator.generate(base, "geared integration #{service} v1")
  end

  def save(actor, service, params) when service in @services do
    with {:ok, value} <- validate(service, params) do
      write(actor, service, value)
    end
  end

  def clear(actor, service) when service in @services, do: write(actor, service, nil)

  defp write(%User{role: "admin", id: id}, service, value) when is_integer(id) do
    Repo.transact(fn ->
      actor =
        Repo.one(from u in User, where: u.id == ^id and u.role == "admin", lock: "FOR SHARE")

      cond do
        is_nil(actor) ->
          {:error, :forbidden}

        overridden?(service) ->
          {:error, :environment}

        true ->
          action = persist(service, value)
          :ok = Instance.audit(actor, action)
          {:ok, action}
      end
    end)
  end

  defp write(_, _, _), do: {:error, :forbidden}

  defp persist(service, nil) do
    Repo.delete_all(from s in Setting, where: s.service == ^Atom.to_string(service))
    action(service, "Removed")
  end

  defp persist(service, value) do
    ciphertext = EncryptedWebhook.encrypt(JSON.encode!(value), secret(service))

    Repo.insert!(%Setting{service: Atom.to_string(service), ciphertext: ciphertext},
      on_conflict: {:replace, [:ciphertext]},
      conflict_target: :service
    )

    action(service, "Saved")
  end

  defp action(:github, verb), do: "#{verb} the GitHub token"
  defp action(:smtp, verb), do: "#{verb} SMTP settings"
  defp action(provider, verb), do: "#{verb} the #{@providers[provider]} cost report key"

  defp validate(:chatgpt, %{"token" => key, "workspace_id" => id}) do
    if Geared.Billing.Client.valid_key?(:chatgpt, key) and
         Geared.Billing.Client.valid_workspace?(id),
       do: {:ok, %{"token" => key, "workspace_id" => id}},
       else: {:error, :invalid}
  end

  defp validate(:claude, %{"token" => key}) do
    if Geared.Billing.Client.valid_key?(:claude, key), do: {:ok, key}, else: {:error, :invalid}
  end

  defp validate(:github, %{"token" => token}) when is_binary(token) do
    if Regex.match?(~r/\A[A-Za-z0-9_.-]{1,512}\z/, token),
      do: {:ok, token},
      else: {:error, :invalid}
  end

  defp validate(:smtp, %{
         "host" => host,
         "port" => port,
         "username" => username,
         "password" => password,
         "from" => from
       }) do
    with true <- hostname?(host),
         true <- is_binary(port) and Regex.match?(~r/\A[0-9]{1,5}\z/, port),
         number when number in 1..65535 <- String.to_integer(port),
         true <- credential?(username) and credential?(password),
         true <- is_binary(from) and byte_size(from) <= 254,
         [local, domain] <- String.split(from, "@"),
         true <-
           Regex.match?(~r/\A[A-Za-z0-9_+%-]+(?:\.[A-Za-z0-9_+%-]+)*\z/, local) and
             hostname?(domain) do
      {:ok,
       %{
         "host" => host,
         "port" => number,
         "username" => username,
         "password" => password,
         "from" => from
       }}
    else
      _ -> {:error, :invalid}
    end
  end

  defp validate(_, _), do: {:error, :invalid}

  defp credential?(value) do
    is_binary(value) and byte_size(value) <= 1024 and String.trim(value) != "" and
      not Regex.match?(~r/[\x00-\x1f\x7f]/, value)
  end

  defp hostname?(host) do
    is_binary(host) and byte_size(host) <= 253 and
      Enum.all?(
        String.split(host, "."),
        &Regex.match?(~r/\A[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?\z/, &1)
      )
  end

  defp smtp_options(settings) do
    [
      adapter: Swoosh.Adapters.SMTP,
      relay: settings["host"],
      port: settings["port"],
      username: settings["username"],
      password: settings["password"],
      no_mx_lookups: true,
      auth: :always,
      tls: :always,
      tls_options: [
        verify: :verify_peer,
        cacerts: :public_key.cacerts_get(),
        server_name_indication: String.to_charlist(settings["host"]),
        depth: 99,
        customize_hostname_check: [match_fun: :public_key.pkix_verify_hostname_match_fun(:https)]
      ]
    ]
  end
end
