defmodule Geared.Outcomes.Deployment do
  @moduledoc "A GitHub deployment to a production environment."
  use Ecto.Schema

  schema "deployments" do
    field :repo, :string
    field :github_id, :integer
    field :environment, :string
    field :sha, :string
    field :created_at, :utc_datetime
    field :state, :string
    field :succeeded_at, :utc_datetime
    field :synced_at, :utc_datetime
  end
end
