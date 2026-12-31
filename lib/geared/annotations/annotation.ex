defmodule Geared.Annotations.Annotation do
  @moduledoc """
  A change that a person marks on the timeline, for example a new default
  model. `team` is nil for all teams. `person` is nil for all people, else
  the person as the data names them (`user.email`, else the account ID),
  so the comparison reads only the data of that person. `repo` is a label:
  the numbers of a comparison cover the whole team. `at` is in UTC. `local_at` is the same
  time in the dashboard time zone, for the form and the list.

  A change can name what it rolls out (`Geared.Annotations.Reach`):

  - `skill`: `rollout_name` is the skill name.
  - `model`: `rollout_name` is the model name.
  - `rule`: a permission rule, `rollout_name` is the tool and
    `rollout_command` the command prefix (nil for all commands of the tool).
  - `config`: `rollout_name` is the configuration fingerprint.
  """

  use Ecto.Schema
  import Ecto.Changeset

  @kinds ~w(skill model rule config)

  def kinds, do: @kinds

  schema "annotations" do
    field :at, :utc_datetime
    field :local_at, :naive_datetime, virtual: true
    field :title, :string
    field :note, :string
    field :team, :string
    field :person, :string
    field :repo, :string
    field :rollout_kind, :string
    field :rollout_name, :string
    field :rollout_command, :string
    belongs_to :user, Geared.Accounts.User

    timestamps(type: :utc_datetime)
  end

  def changeset(annotation, attrs) do
    annotation
    |> cast(
      attrs,
      [
        :local_at,
        :title,
        :note,
        :team,
        :person,
        :repo,
        :rollout_kind,
        :rollout_name,
        :rollout_command
      ],
      empty_values: [""]
    )
    |> update_change(:title, &String.trim/1)
    |> update_change(:person, &String.trim/1)
    |> update_change(:repo, &String.trim/1)
    |> update_change(:rollout_name, &String.trim/1)
    |> update_change(:rollout_command, &String.trim/1)
    |> validate_required([:local_at, :title])
    |> validate_length(:title, max: 80, count: :graphemes)
    |> validate_length(:note, max: 2000, count: :graphemes)
    |> validate_length(:person, max: 200, count: :graphemes)
    |> validate_format(:repo, ~r"^[\w.-]+/[\w.-]+$", message: "use owner/name")
    |> validate_inclusion(:rollout_kind, @kinds)
    |> validate_length(:rollout_name, max: 200, count: :graphemes)
    |> validate_length(:rollout_command, max: 200, count: :graphemes)
    |> validate_rollout()
  end

  # A kind needs a name. Only a rule has a command. Without a kind, the
  # change rolls out nothing that Geared can see.
  defp validate_rollout(changeset) do
    case get_field(changeset, :rollout_kind) do
      nil ->
        changeset |> put_change(:rollout_name, nil) |> put_change(:rollout_command, nil)

      "rule" ->
        validate_required(changeset, :rollout_name, message: "name the tool")

      _kind ->
        changeset
        |> validate_required(:rollout_name, message: "choose a value")
        |> put_change(:rollout_command, nil)
    end
  end
end
