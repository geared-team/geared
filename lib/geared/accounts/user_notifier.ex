defmodule Geared.Accounts.UserNotifier do
  @moduledoc """
  The login emails. Each email has an HTML part (`GearedWeb.Emails`) and a
  plain text part with the same content.
  """

  import Swoosh.Email

  alias Geared.{Analytics, Mailer, Repo}
  alias Geared.Accounts.User
  alias GearedWeb.Emails

  @doc """
  Delivers a magic link. The first email of a person is the invitation,
  which names the admin who sent it (`inviter`, an email) when it is known.
  """
  def deliver_login_instructions(user, url, inviter \\ nil)

  def deliver_login_instructions(%User{confirmed_at: nil} = user, url, inviter) do
    assigns = %{email: user.email, url: url, inviter: inviter}

    deliver(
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

  def deliver_login_instructions(%User{} = user, url, _inviter) do
    assigns = %{email: user.email, url: url}

    deliver(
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
  defp deliver(recipient, subject, inviter, html, text) do
    email =
      new()
      |> to(recipient)
      |> from(Application.fetch_env!(:geared, :mail_from))
      |> subject(subject)
      |> html_body(html)
      |> text_body(text)

    email =
      case inviter || Application.get_env(:geared, :admin_email) do
        nil -> email
        reply_to -> reply_to(email, reply_to)
      end

    with {:ok, _metadata} <- Mailer.deliver(email) do
      {:ok, email}
    end
  end

  # The time of the request in the dashboard time zone, with the zone, for
  # example "14:32 UTC". It is in the subject, so Gmail does not put two
  # login emails in one thread. Postgres converts the time, so Geared needs
  # no time zone database.
  defp now do
    {:ok, time} =
      Repo.transact(fn ->
        Repo.query!("SELECT set_config('TimeZone', $1, true)", [Analytics.timezone()])
        %{rows: [[time]]} = Repo.query!("SELECT to_char(now(), 'HH24:MI TZ')")
        {:ok, time}
      end)

    time
  end
end
