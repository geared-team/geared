defmodule Geared.Repo.Migrations.AddPersonToAnnotations do
  use Ecto.Migration

  def change do
    alter table(:annotations) do
      add :person, :text
    end
  end
end
