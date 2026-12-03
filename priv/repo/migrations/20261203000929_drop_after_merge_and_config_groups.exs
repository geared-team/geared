defmodule Geared.Repo.Migrations.DropAfterMergeAndConfigGroups do
  use Ecto.Migration

  def up do
    drop_if_exists table(:delivery_production)
    drop_if_exists table(:deployments)
    drop_if_exists table(:pull_request_survival)
    drop_if_exists table(:config_groups)

    alter table(:pull_requests) do
      remove_if_exists :surviving_lines
      remove_if_exists :survival_checked_at
      remove_if_exists :merge_checks
      remove_if_exists :reverted_at
      remove_if_exists :revert_sha
    end

    alter table(:direct_deliveries) do
      remove_if_exists :checks
      remove_if_exists :reverted_at
      remove_if_exists :revert_sha
    end
  end

  def down do
    raise Ecto.MigrationError,
          "the after-merge tables and the configuration groups are dropped with their data"
  end
end
