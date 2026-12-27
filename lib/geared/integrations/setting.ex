defmodule Geared.Integrations.Setting do
  use Ecto.Schema

  @primary_key {:service, :string, autogenerate: false}
  schema "integration_settings" do
    field :ciphertext, :string, redact: true
  end
end
