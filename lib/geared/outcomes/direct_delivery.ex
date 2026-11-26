defmodule Geared.Outcomes.DirectDelivery do
  @moduledoc "An agent commit that reached the default branch of its repository without a pull request."
  use Ecto.Schema

  schema "direct_deliveries" do
    field :repo, :string
    field :sha, :string
    field :session_id, :string
    field :agent, :string
    field :committed_at, :utc_datetime
    field :checks, :string
    field :reverted_at, :utc_datetime
    field :revert_sha, :string
    field :synced_at, :utc_datetime
  end
end
