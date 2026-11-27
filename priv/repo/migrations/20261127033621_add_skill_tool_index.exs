defmodule Geared.Repo.Migrations.AddSkillToolIndex do
  use Ecto.Migration

  # The skills page reads the Skill rows of `session_hour_tools` for 13
  # weeks. They are about 3% of the rows, so a partial index on the hour
  # reads only them. The index builds without a lock on writes.
  @disable_ddl_transaction true
  @disable_migration_lock true

  def change do
    create index(:session_hour_tools, [:hour],
             name: :session_hour_tools_skill_hour_index,
             where: "tool = 'Skill'",
             concurrently: true
           )
  end
end
