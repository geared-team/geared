defmodule Geared.Repo.Migrations.AddOrganizationSnapshots do
  use Ecto.Migration

  def up do
    create table(:organization_teams, primary_key: false) do
      add :org_id, references(:organizations), primary_key: true
      add :name, :citext, primary_key: true
    end

    create table(:organization_sessions, primary_key: false) do
      add :org_id, references(:organizations), primary_key: true
      add :session_id, :text, primary_key: true
      add :team, :citext
      add :agent, :text
      add :first_at, :naive_datetime
    end

    execute """
    ALTER TABLE organization_sessions ADD CONSTRAINT session_team
    FOREIGN KEY (org_id, team) REFERENCES organization_teams (org_id, name)
    """

    create index(:organization_sessions, [:org_id, :team])

    execute """
    INSERT INTO organization_teams (org_id, name)
    SELECT o.id, t.name FROM organizations o CROSS JOIN (
       SELECT name::citext FROM teams UNION SELECT team::citext FROM session_facts WHERE team IS NOT NULL
    ) t WHERE o.slug = 'original'
    """

    execute """
    INSERT INTO organization_sessions (org_id, session_id, team, agent, first_at)
    SELECT o.id, s.session_id, s.team, s.agent, s.first_at FROM organizations o
    CROSS JOIN session_facts s WHERE o.slug = 'original'
    """

    for table <- ~w(organization_teams organization_sessions) do
      execute "ALTER TABLE #{table} ENABLE ROW LEVEL SECURITY"
      execute "ALTER TABLE #{table} FORCE ROW LEVEL SECURITY"

      execute """
      CREATE POLICY organization_boundary ON #{table}
      USING (org_id = NULLIF(current_setting('geared.org_id', true), '')::bigint)
      WITH CHECK (org_id = NULLIF(current_setting('geared.org_id', true), '')::bigint)
      """
    end
  end

  def down do
    drop table(:organization_sessions)
    drop table(:organization_teams)
  end
end
