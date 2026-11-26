defmodule Geared.Accounts.UserNotifier do
  @moduledoc "The login emails."

  import Swoosh.Email

  alias Geared.Mailer
  alias Geared.Accounts.User

  defp deliver(recipient, subject, body) do
    email =
      new()
      |> to(recipient)
      |> from(Application.fetch_env!(:geared, :mail_from))
      |> subject(subject)
      |> text_body(body)

    with {:ok, _metadata} <- Mailer.deliver(email) do
      {:ok, email}
    end
  end

  @doc "Delivers a magic link. The first email of a person is the invitation."
  def deliver_login_instructions(%User{confirmed_at: nil} = user, url) do
    deliver(user.email, "Your invitation to Geared", """
    Hi #{user.email},

    An admin added you to Geared. Open this link to log in:

    #{url}

    The link works once, for 15 minutes. To get a new link, open the login page and enter your email.
    """)
  end

  def deliver_login_instructions(%User{} = user, url) do
    deliver(user.email, "Log in to Geared", """
    Hi #{user.email},

    Open this link to log in to Geared:

    #{url}

    The link works once, for 15 minutes. If you did not ask for this email, ignore it.
    """)
  end
end
