defmodule GearedCloud.GitHubInstallation do
  use Ecto.Schema
  import Ecto.Changeset

  @schema_prefix "public"
  schema "github_installations" do
    field :org_id, :integer
    field :installation_id, :integer
    field :account, :string
  end

  def changeset(org_id, installation_id, account) do
    %__MODULE__{org_id: org_id}
    |> change(installation_id: installation_id, account: account)
    |> validate_required([:installation_id, :account])
    |> validate_number(:installation_id, greater_than: 0, less_than: 9_223_372_036_854_775_808)
    |> validate_length(:account, max: 255, count: :graphemes)
    |> unique_constraint(:org_id)
    |> unique_constraint(:installation_id)
  end
end
