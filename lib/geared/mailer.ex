defmodule Geared.Mailer do
  @moduledoc "Sends the login emails."
  use Swoosh.Mailer, otp_app: :geared
end
