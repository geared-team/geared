defmodule Geared.IntegrationsTest do
  use Geared.DataCase, async: false

  alias Geared.Accounts.User
  alias Geared.Integrations.Setting
  alias Geared.Outcomes.GitHub
  alias Geared.{Instance, Integrations, Mailer}

  @smtp %{
    "host" => "smtp.example.com",
    "port" => "587",
    "username" => "private-user",
    "password" => "private-password",
    "from" => "login@example.com"
  }

  setup do
    github = Application.fetch_env!(:geared, :github)
    mail = Application.fetch_env!(:geared, Mailer)

    on_exit(fn ->
      Application.put_env(:geared, :github, github)
      Application.put_env(:geared, Mailer, mail)
    end)

    Application.put_env(:geared, :github, token: nil)
    %{admin: Repo.insert!(%User{email: "admin@example.com", role: "admin"})}
  end

  test "a token takes effect immediately and the environment takes priority", %{admin: admin} do
    assert is_nil(GitHub.token())
    assert {:ok, _} = Integrations.save(admin, :github, %{"token" => "private-token"})
    refute Repo.get!(Setting, "github").ciphertext =~ "private-token"
    assert GitHub.token() == "private-token"
    assert {:error, :invalid} = Integrations.save(admin, :github, %{"token" => "bad\r\nheader"})
    Application.put_env(:geared, :github, token: "env-token")
    assert GitHub.token() == "env-token"
    assert {:error, :environment} = Integrations.clear(admin, :github)
    Application.put_env(:geared, :github, token: nil)
    assert {:ok, _} = Integrations.clear(admin, :github)
    assert is_nil(GitHub.token())

    assert [
             %{action: "Removed the GitHub token"},
             %{action: "Saved the GitHub token", email: "admin@example.com"}
           ] = Instance.recent()
  end

  test "SMTP uses verified STARTTLS and authentication, and unreadable settings never fall back to logging",
       %{admin: admin} do
    assert :default = Integrations.smtp()
    assert {:ok, _} = Integrations.save(admin, :smtp, @smtp)
    row = Repo.get!(Setting, "smtp")
    Repo.insert!(%Setting{service: "github", ciphertext: row.ciphertext})
    assert Integrations.status(:github) == :unreadable
    assert is_nil(GitHub.token())
    assert {:ok, "login@example.com", opts} = Integrations.smtp()
    assert opts[:password] == @smtp["password"]
    assert opts[:auth] == :always
    assert opts[:tls] == :always
    assert opts[:tls_options][:verify] == :verify_peer
    assert opts[:tls_options][:server_name_indication] == ~c"smtp.example.com"
    Repo.update!(Ecto.Changeset.change(row, ciphertext: "https://plaintext"))
    assert {:error, :unreadable} = Integrations.smtp()
    Application.put_env(:geared, Mailer, relay: "env.example.com")
    assert :default = Integrations.smtp()
    assert {:error, :environment} = Integrations.save(admin, :smtp, @smtp)
  end

  test "rejects unsafe values and stale admin access", %{admin: admin} do
    for {key, value} <- [
          {"host", "https://host"},
          {"port", "65536"},
          {"port", "0"},
          {"username", ""},
          {"password", " "},
          {"from", "mail@example.org\nBcc:test"}
        ] do
      assert {:error, :invalid} = Integrations.save(admin, :smtp, Map.put(@smtp, key, value))
    end

    Repo.update!(User.role_changeset(admin, "member"))
    assert {:error, :forbidden} = Integrations.save(admin, :smtp, @smtp)
    assert {:error, :forbidden} = Integrations.clear(nil, :smtp)
    assert :default = Integrations.smtp()
    assert [] == Instance.recent()
  end
end
