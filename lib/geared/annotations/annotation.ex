defmodule Geared.Annotations.Annotation do
  @moduledoc """
  A change that a person marks on the timeline, for example a new default
  model. `team` is nil for all teams. `repo` is a label: the numbers of a
  comparison cover the whole team. `at` is in UTC. `local_at` is the same
  time in the dashboard time zone, for the form and the list.
  """

  use Ecto.Schema
  import Ecto.Changeset

  schema "annotations" do
    field :at, :utc_datetime
    field :local_at, :naive_datetime, virtual: true
    field :title, :string
    field :note, :string
    field :team, :string
    field :repo, :string
    belongs_to :user, Geared.Accounts.User

    timestamps(type: :utc_datetime)
  end

  def changeset(annotation, attrs) do
    annotation
    |> cast(attrs, [:local_at, :title, :note, :team, :repo], empty_values: [""])
    |> update_change(:title, &String.trim/1)
    |> update_change(:repo, &String.trim/1)
    |> validate_required([:local_at, :title])
    |> validate_length(:title, max: 80)
    |> validate_length(:note, max: 2000)
    |> validate_format(:repo, ~r"^[\w.-]+/[\w.-]+$", message: "use owner/name")
  end
end
