defmodule Geared.Accounts.UserNotifier do
  @moduledoc """
  The login emails. Each email has an HTML part (`GearedWeb.Emails`) and a
  plain text part with the same content.
  """

  import Swoosh.Email

  require Ecto.Query
  alias Geared.{Analytics, Integrations, Mailer, Repo}
  alias Geared.Accounts.User
  alias GearedWeb.Emails

  def delivery do
    case Integrations.smtp() do
      :default ->
        options = Application.fetch_env!(:geared, Mailer)

        if options[:adapter],
          do: {:ok, Application.fetch_env!(:geared, :mail_from), options},
          else: {:error, :smtp_not_configured}

      result ->
        result
    end
  end

  def test_email(%User{email: email}) do
    with {:ok, from, options} <- delivery(),
         text = "Geared can send email from this server. You can now request a login link.",
         {:ok, _} <-
           deliver({from, options}, email, "Geared email test", nil, "<p>#{text}</p>", text) do
      :ok
    end
  end

  @doc """
  Delivers a magic link. The first email of a person is the invitation,
  which names the admin who sent it (`inviter`, an email) when it is known.
  """
  def deliver_login_instructions(%User{confirmed_at: nil} = user, url, inviter, delivery) do
    assigns = %{email: user.email, url: url, inviter: inviter}

    deliver(
      delivery,
      user.email,
      "Your invitation to Geared",
      inviter,
      Emails.render(&Emails.invitation/1, assigns),
      """
      #{inviter || "An admin"} added you to Geared at #{Emails.host()}. Geared shows what the AI coding agents shipped, what it cost and how much human time it took.

      Open this link to accept the invitation:

      #{url}

      The link works once, for 15 minutes. To get a new link, open #{Emails.base_url()}/users/log-in and enter your email.

      You got this email because an admin of Geared at #{Emails.host()} added #{user.email}.
      """
    )
  end

  def deliver_login_instructions(%User{} = user, url, _inviter, delivery) do
    assigns = %{email: user.email, url: url}

    deliver(
      delivery,
      user.email,
      "Log in to Geared (#{now()})",
      nil,
      Emails.render(&Emails.login/1, assigns),
      """
      Open this link to log in to #{Emails.host()} as #{user.email}:

      #{url}

      The link works once, for 15 minutes.

      If you did not ask for this email, ignore it. Nobody can log in without the link.
      """
    )
  end

  # Replies go to the admin who sent the invitation, else to the first admin
  # of the install, so they reach a person.
  defp deliver({sender, options}, recipient, subject, inviter, html, text) do
    email =
      new()
      |> from(sender)
      |> to(recipient)
      |> subject(subject)
      |> html_body(html)
      |> text_body(text)

    email =
      case inviter || Application.get_env(:geared, :admin_email) do
        nil -> email
        reply_to -> reply_to(email, reply_to)
      end

    # The generated mailer includes the message and per-call options in telemetry.
    case Geared.Operations.History.track("email", fn -> Swoosh.Mailer.deliver(email, options) end) do
      {:ok, _metadata} -> {:ok, email}
      {:error, _reason} -> {:error, :smtp_failed}
    end
  end

  # The time of the request in the dashboard time zone, with the zone, for
  # example "14:32 UTC". It is in the subject, so Gmail does not put two
  # login emails in one thread. Postgres converts the time, so Geared needs
  # no time zone database.
  defp now do
    Repo.one!(
      Ecto.Query.from(zone in "pg_timezone_names",
        where: zone.name == ^Analytics.timezone(),
        select:
          fragment("to_char(now() AT TIME ZONE ?, 'HH24:MI') || ' ' || ?", zone.name, zone.abbrev)
      )
    )
  end
end
