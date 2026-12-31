defmodule Geared.Repo.Migrations.AddPricedTokensToSessionRollups do
  use Ecto.Migration

  def change do
    for table <- [:session_hours, :session_days] do
      alter table(table) do
        add :priced_tokens, :bigint
      end
    end
  end
end
