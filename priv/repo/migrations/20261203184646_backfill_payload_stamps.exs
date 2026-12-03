defmodule Geared.Repo.Migrations.BackfillPayloadStamps do
  use Ecto.Migration

  # In its own migration, so the UPDATE takes only row locks. The
  # `otlp_payloads.team` column stays for now: the old machine writes it
  # during a deploy. The migration that drops it runs this backfill again
  # first, for rows with a team and the stamp `{}`.
  def up do
    execute "UPDATE otlp_payloads SET stamp = jsonb_build_object('team.name', team) WHERE team IS NOT NULL"
  end

  def down, do: :ok
end
