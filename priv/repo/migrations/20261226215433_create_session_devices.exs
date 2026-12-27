defmodule Geared.Repo.Migrations.CreateSessionDevices do
  use Ecto.Migration

  def change do
    create table(:session_devices) do
      add :session_id, :text, null: false
      add :agent, :text, null: false
      add :source, :text, null: false
      add :device_key, :text, null: false
      add :hostname, :text
      add :client_version, :text
      add :time, :utc_datetime_usec, null: false
      add :received_at, :utc_datetime_usec, null: false
      add :error_code, :text
      add :error_at, :utc_datetime_usec
    end

    create unique_index(:session_devices, [:session_id, :agent, :source, :device_key],
             name: :session_device_key
           )

    create index(:session_devices, [:time])
  end
end
