defmodule Geared.Repo.Migrations.CreatePersonPageViews do
  use Ecto.Migration

  # Each view of a person page by someone other than the person: the
  # person (lower case email), the viewer and the time.
  def change do
    create table(:person_page_views) do
      add :person, :text, null: false
      add :viewer_id, references(:users, on_delete: :delete_all), null: false
      add :viewed_at, :utc_datetime, null: false
    end

    create index(:person_page_views, [:person, :viewed_at])
  end
end
