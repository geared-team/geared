defmodule Geared.Repo.Migrations.AddPriceFingerprint do
  use Ecto.Migration

  # Costs come from the stored tokens and the price list when the rollup
  # job builds the rows (`Geared.Activity.Prices`). `rollup_state.prices`
  # is the fingerprint of the prices of the last build. It is NULL here, so
  # the first run of `Geared.Rollups.reprice/0` builds the sessions with an
  # estimated or unpriced cost again, which also fills the new estimated
  # cost of `session_hour_models`.
  def change do
    alter table(:rollup_state) do
      add :prices, :text
    end

    alter table(:session_hour_models) do
      add :estimated_cost, :float
    end
  end
end
