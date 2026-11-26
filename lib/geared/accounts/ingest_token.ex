defmodule Geared.Accounts.IngestToken do
  @moduledoc """
  A token that agents send in `Authorization: Bearer <token>`. The token
  decides the team of the data. Geared stores only a SHA-256 hash of it.
  """

  use Ecto.Schema
  import Ecto.Changeset

  schema "ingest_tokens" do
    field :name, :string
    field :token_hash, :binary, redact: true
    field :revoked_at, :utc_datetime
    belongs_to :team, Geared.Accounts.Team

    timestamps(type: :utc_datetime)
  end

  @doc "A new token for `team`. Returns the token in clear text and the changeset."
  def build(team, attrs) do
    token = "gt_" <> Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)

    changeset =
      %__MODULE__{team_id: team.id, token_hash: hash(token)}
      |> cast(attrs, [:name])
      |> update_change(:name, &String.trim/1)
      |> validate_required([:name])
      |> validate_length(:name, max: 80)

    {token, changeset}
  end

  def hash(token), do: :crypto.hash(:sha256, token)
end
