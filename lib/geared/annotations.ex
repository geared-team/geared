defmodule Geared.Annotations do
  @moduledoc """
  Changes that people mark on the timeline, such as a new default model or
  a new `CLAUDE.md`. `Geared.Annotations.Comparison` compares the numbers
  before and after each one.

  Rules:

  - A person sees an annotation for all teams (team nil) and the
    annotations of the teams in their filters (`teams: :all | [names]`).
  - An admin adds and removes annotations for all teams or any team. A lead
    adds and removes annotations only for one of their own teams. A member
    only reads them.
  - The person enters the time in the dashboard time zone. Postgres
    converts it, so Geared needs no time zone database.
  """

  import Ecto.Query
  import Ecto.Changeset, only: [get_field: 2, put_change: 3, add_error: 3]

  alias Geared.Accounts.Scope
  alias Geared.Analytics
  alias Geared.Annotations.Annotation
  alias Geared.Repo

  @doc """
  The annotations that the `teams` filter lets in, newest first, with
  `local_at`, the time in the dashboard time zone.
  """
  def list(teams) do
    from(a in visible(teams),
      order_by: [desc: a.at, desc: a.id],
      select_merge: %{
        local_at: fragment("(? AT TIME ZONE 'UTC') AT TIME ZONE ?", a.at, ^Analytics.timezone())
      }
    )
    |> Repo.all()
  end

  defp visible(:all), do: Annotation
  defp visible(teams), do: from(a in Annotation, where: is_nil(a.team) or a.team in ^teams)

  @doc "Whether the scope may add or remove an annotation for `team` (nil is all teams)."
  def can_manage?(%Scope{role: "admin"}, _team), do: true
  def can_manage?(%Scope{role: "lead", teams: teams}, team), do: team in teams
  def can_manage?(%Scope{}, _team), do: false

  @doc "Whether the scope may add annotations at all."
  def can_add?(%Scope{role: role}), do: role in ["admin", "lead"]

  def change(annotation \\ %Annotation{}, attrs \\ %{}),
    do: Annotation.changeset(annotation, attrs)

  @doc """
  Adds an annotation. `local_at` in `attrs` is the time in the dashboard
  time zone. A team that the scope may not manage gives an error on `team`.
  """
  def create(%Scope{} = scope, attrs) do
    changeset =
      %Annotation{user_id: scope.user && scope.user.id}
      |> Annotation.changeset(attrs)
      |> put_utc()

    if can_manage?(scope, get_field(changeset, :team)),
      do: Repo.insert(changeset),
      else: {:error, add_error(changeset, :team, "you can add changes only for your own teams")}
  end

  @doc """
  Changes an annotation. The scope must manage the team of the annotation
  before and after the change.
  """
  def update(%Scope{} = scope, %Annotation{} = annotation, attrs) do
    changeset = annotation |> Annotation.changeset(attrs) |> put_utc()

    if can_manage?(scope, annotation.team) and can_manage?(scope, get_field(changeset, :team)),
      do: Repo.update(changeset),
      else:
        {:error, add_error(changeset, :team, "you can change only the changes of your own teams")}
  end

  defp put_utc(changeset) do
    case get_field(changeset, :local_at) do
      nil -> changeset
      local -> put_change(changeset, :at, utc(local))
    end
  end

  defp utc(local) do
    %{rows: [[at]]} =
      Repo.query!("SELECT ($1::timestamp AT TIME ZONE $2)", [local, Analytics.timezone()])

    DateTime.truncate(at, :second)
  end

  @doc "Removes an annotation when the scope may manage its team."
  def delete(%Scope{} = scope, %Annotation{} = annotation) do
    if can_manage?(scope, annotation.team),
      do: Repo.delete(annotation),
      else: {:error, :forbidden}
  end

  @doc """
  The annotations in the window of `filters`, as `{bucket, title}` for the
  time charts. The title of a change that rolls out a skill or a model
  names it, for example "Review for all teams (skill: review)". The bucket is the same `date_trunc` in the dashboard time
  zone as `Geared.Analytics.series/2`, so it matches the chart buckets.
  """
  def markers(filters, bucket) when bucket in ["hour", "day", "week"] do
    from(a in visible(filters.teams),
      where: a.at >= ^filters.since and a.at < ^filters.until,
      order_by: a.at,
      select:
        {type(
           fragment(
             "date_trunc(?, (? AT TIME ZONE 'UTC') AT TIME ZONE ?)",
             ^bucket,
             a.at,
             ^Analytics.timezone()
           ),
           :naive_datetime_usec
         ), a.title, a.rollout_kind, a.rollout_name}
    )
    |> Repo.all()
    |> Enum.map(fn {bucket, title, kind, name} -> {bucket, marker_title(title, kind, name)} end)
  end

  defp marker_title(title, kind, name) when kind in ["skill", "model"],
    do: "#{title} (#{kind}: #{name})"

  defp marker_title(title, _kind, _name), do: title
end
