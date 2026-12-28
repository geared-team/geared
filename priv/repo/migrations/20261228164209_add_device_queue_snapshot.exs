defmodule Geared.Repo.Migrations.AddDeviceQueueSnapshot do
  use Ecto.Migration

  def change do
    alter table(:session_devices) do
      add :queue_snapshot, :map
    end
  end
end
