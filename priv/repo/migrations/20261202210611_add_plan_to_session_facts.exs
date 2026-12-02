defmodule Geared.Repo.Migrations.AddPlanToSessionFacts do
  use Ecto.Migration

  # The subscription plan that Claude Code sends as `anthropic.plan`
  # (`Geared.Activity.SessionFacts`). Older rows have no plan, because
  # Geared dropped the attribute before this change.
  def change do
    alter table(:session_facts) do
      add :plan, :text
    end
  end
end
