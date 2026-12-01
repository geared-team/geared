defmodule Geared.Repo.Migrations.TrimTeamNames do
  use Ecto.Migration

  # Geared trims the team name at ingest (Geared.Ingest.Attributes.take/1).
  # This migration trims the names that it stored before, so "growth " and
  # "growth" are one team. A team name of only spaces becomes no team. Each
  # statement changes only the rows with spaces at the ends. On
  # geared_viz_scale (3.6 million events, no row to change) all statements
  # take about 2.5 seconds, mostly the scan of the events.

  @rollups ~w(session_hours session_days session_hour_models session_hour_tools
    session_hour_decisions session_turns session_spans session_savings)

  @trim_attribute """
  attributes = CASE WHEN btrim(attributes->>'team.name') = '' THEN attributes - 'team.name'
    ELSE jsonb_set(attributes, '{team.name}', to_jsonb(btrim(attributes->>'team.name'))) END
  WHERE attributes->>'team.name' <> btrim(attributes->>'team.name')
  """

  def up, do: Enum.each(statements(), &execute/1)

  def down, do: :ok

  @doc "The statements of the migration, also for the test."
  def statements do
    facts =
      for column <- ~w(team otel_team),
          do:
            "UPDATE session_facts SET #{column} = nullif(btrim(#{column}), '') WHERE #{column} <> btrim(#{column})"

    tables =
      for table <- @rollups ++ ~w(annotations budget_changes),
          do: "UPDATE #{table} SET team = nullif(btrim(team), '') WHERE team <> btrim(team)"

    # The settings have one row for each team, so a trimmed name that has a
    # row already keeps its old name.
    settings = """
    UPDATE notify_settings s SET team = btrim(s.team)
    WHERE s.team <> btrim(s.team) AND btrim(s.team) <> ''
      AND NOT EXISTS (SELECT 1 FROM notify_settings o WHERE o.team = btrim(s.team))
    """

    ["UPDATE events SET #{@trim_attribute}", "UPDATE metric_points SET #{@trim_attribute}"] ++
      facts ++ tables ++ [settings]
  end
end
