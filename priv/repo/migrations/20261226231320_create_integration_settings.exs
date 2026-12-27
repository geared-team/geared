defmodule Geared.Repo.Migrations.CreateIntegrationSettings do
  use Ecto.Migration

  def change do
    create table(:integration_settings, primary_key: false) do
      add :service, :string, primary_key: true
      add :ciphertext, :text, null: false
    end
  end
end
