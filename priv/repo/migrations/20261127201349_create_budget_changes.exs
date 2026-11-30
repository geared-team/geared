defmodule Geared.Repo.Migrations.CreateBudgetChanges do
  use Ecto.Migration

  def change do
    # Each change of the budget of a team (team NULL for all teams). A NULL
    # budget removes the budget. The budget of a past month is the last
    # change before its end (`Geared.Notify.budget_months/2`).
    create table(:budget_changes) do
      add :team, :text
      add :budget_usd, :float
      add :changed_at, :utc_datetime, null: false
    end

    create index(:budget_changes, [:team, :changed_at])

    # The budgets of today start the history.
    execute(
      """
      INSERT INTO budget_changes (team, budget_usd, changed_at)
      SELECT team, budget_usd, date_trunc('second', now()) FROM notify_settings
      WHERE budget_usd IS NOT NULL
      """,
      ""
    )
  end
end
