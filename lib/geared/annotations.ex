defmodule Geared.Annotations do
  @moduledoc """
  Changes that people mark on the timeline, such as a new default model or
  a new `CLAUDE.md`. `Geared.Annotations.Comparison` compares the numbers
  before and after each one.

  Rules:

  - A person sees an annotation for all teams (team nil) and the
    annotations of the teams in their filters (`teams: :all | [names]`).
  - A change for one person is visible to the people who may open the
    page of that person: admins, leads and the person
    (`visible: :all | [email]` of `Geared.Accounts.analytics_filters/3`).
    A time chart marks it only when the chart is for that person.
  - Admins and leads add, change and remove annotations, for all teams or
    for any team. A member only reads them.
  - The person enters the time in the dashboard time zone. Postgres
    converts it, so Geared needs no time zone database.
  """

  import Ecto.Query
  import Ecto.Changeset, only: [get_field: 2, put_change: 3, add_error: 3]

  alias Geared.Accounts
  alias Geared.Accounts.Scope
  alias Geared.Analytics
  alias Geared.Annotations.Annotation
  alias Geared.Repo

  @doc """
  The annotations that the access filters let in (`teams`, and `visible`
  for the changes for one person), newest first, with `local_at`, the
  time in the dashboard time zone.
  """
  def list(access) do
    access.teams
    |> visible()
    |> people(access.visible)
    |> local()
    |> Repo.all()
  end

  @doc """
  The changes for `person` (without case) that the access filters let in,
  newest first.
  """
  def for_person(access, person) do
    access.teams
    |> visible()
    |> people(access.visible)
    |> where([a], fragment("lower(?)", a.person) == ^String.downcase(person))
    |> local()
    |> Repo.all()
  end

  defp local(query) do
    from(a in query,
      order_by: [desc: a.at, desc: a.id],
      select_merge: %{
        local_at: fragment("(? AT TIME ZONE 'UTC') AT TIME ZONE ?", a.at, ^Analytics.timezone())
      }
    )
  end

  defp visible(:all), do: Annotation

  defp visible(teams) do
    keys = Analytics.Query.team_keys(%{teams: teams})
    from(a in Annotation, where: is_nil(a.team) or fragment("lower(?)", a.team) in ^keys)
  end

  defp people(query, :all), do: query

  defp people(query, emails) do
    emails = Enum.map(emails, &String.downcase/1)
    where(query, [a], is_nil(a.person) or fragment("lower(?)", a.person) in ^emails)
  end

  @doc """
  The analytics filters of the comparison of `annotation`: the scope of
  the viewer with the team and the person of the annotation, by the rule
  of every page (`Geared.Accounts.analytics_filters/3`). `:error` when the
  viewer may not see the data of that person.
  """
  def filters(%Scope{} = scope, annotation) do
    params = %{"team" => annotation.team, "person" => annotation.person}
    Accounts.analytics_filters(scope, params, if(annotation.person, do: :person, else: :team))
  end

  @doc """
  The comparison of `annotation` for the viewer (`Comparison.compare/4`
  with `filters/2`), or nil when the viewer may not see its data. `now` is
  the data end (`GearedWeb.DateRange.data_end/2`), so the days after the
  newest event do not count as zero.
  """
  def compare(%Scope{} = scope, annotation, days, now) do
    case filters(scope, annotation) do
      {:ok, filters} -> Geared.Annotations.Comparison.compare(annotation, filters, days, now)
      :error -> nil
    end
  end

  @doc """
  The annotation as the numbers read it. Without teams
  (`Geared.Accounts.teams?/0` false), every change is for the whole org,
  so the team is nil. The stored team does not change, so it comes back
  when teams come back.
  """
  def scoped(annotation, true = _teams?), do: annotation
  def scoped(annotation, false), do: %{annotation | team: nil}

  @doc "Whether the scope may add, change and remove annotations."
  def can_manage?(%Scope{role: role}), do: role in ["admin", "lead"]

  def change(annotation \\ %Annotation{}, attrs \\ %{}),
    do: Annotation.changeset(annotation, attrs)

  @doc """
  Adds an annotation. `local_at` in `attrs` is the time in the dashboard
  time zone. A member gets an error on `title`.
  """
  def create(%Scope{} = scope, attrs) do
    changeset =
      %Annotation{user_id: scope.user && scope.user.id}
      |> Annotation.changeset(attrs)
      |> put_utc()

    if can_manage?(scope),
      do: Repo.insert(changeset),
      else: {:error, add_error(changeset, :title, "only admins and leads can add changes")}
  end

  @doc "Changes an annotation. A member gets an error on `title`."
  def update(%Scope{} = scope, %Annotation{} = annotation, attrs) do
    changeset = annotation |> Annotation.changeset(attrs) |> put_utc()

    if can_manage?(scope),
      do: Repo.update(changeset),
      else: {:error, add_error(changeset, :title, "only admins and leads can edit changes")}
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

  @doc """
  The one status of the result of a change: the first state that applies,
  in order of severity.

  1. `:not_started`: the after window has no time yet.
  2. `:no_before`: the data does not cover the before window of the table
     or a week before the change.
  3. `{:reach_below, %{users, active}}`: reach in the after window is below
     the gate (`Geared.Annotations.Reach.gate/1`).
  4. `{:overlaps, annotations}` for a change for one person, when other
     changes for the same scope fall inside the windows of the table.
  5. `:one_person`: a change for one person has no weekly impact
     (`Geared.Annotations.Impact`), so no row has a verdict.
  6. `:few_weeks`: no complete week after the change, or no metric of the
     weekly impact has enough team weeks.
  7. `{:overlaps, annotations}`: other changes for the same teams fall
     inside the windows of the table or the weeks of the impact.
  8. `{:verdict, metrics, gate}`: the metrics of the weekly impact, and
     the gate, `:open` or `:unknown` for a change without a reach.

  `comparison` comes from `Geared.Annotations.Comparison.compare/4`,
  `overlaps` from `Geared.Annotations.Comparison.overlaps/3` and `impact`
  from `Geared.Annotations.Impact.estimate/4`.
  """
  def status(comparison, overlaps, impact, gate) do
    overlaps = Enum.uniq_by(overlaps ++ Map.get(impact, :overlaps, []), & &1.id)

    cond do
      comparison.status == :not_started -> :not_started
      :no_before in [comparison.status, impact.status] -> :no_before
      gate == :waits -> {:reach_below, comparison.reach.after}
      impact.status == :one_person and overlaps != [] -> {:overlaps, overlaps}
      impact.status == :one_person -> :one_person
      impact.status != :ok or Enum.all?(impact.metrics, &(&1.status == :small)) -> :few_weeks
      overlaps != [] -> {:overlaps, overlaps}
      true -> {:verdict, impact.metrics, gate}
    end
  end

  @doc "Removes an annotation when the scope may manage annotations."
  def delete(%Scope{} = scope, %Annotation{} = annotation) do
    if can_manage?(scope),
      do: Repo.delete(annotation),
      else: {:error, :forbidden}
  end

  @doc """
  The annotations in the window of `filters`, as `{bucket, title}` for the
  time charts. The title of a change that rolls out a skill or a model
  names it, for example "Review for all teams (skill: review)". A change
  for one person shows only when `filters` are for that person. The
  bucket is the same `date_trunc` in the dashboard time zone as
  `Geared.Analytics.series/2`, so it matches the chart buckets.
  """
  def markers(filters, bucket) when bucket in ["hour", "day", "week"] do
    query = filters.teams |> visible() |> charted(filters[:person])

    from(a in query,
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

  # A change for one person marks only the charts of that person.
  defp charted(query, nil), do: where(query, [a], is_nil(a.person))

  defp charted(query, person),
    do:
      where(
        query,
        [a],
        is_nil(a.person) or fragment("lower(?)", a.person) == ^String.downcase(person)
      )

  defp marker_title(title, kind, name) when kind in ["skill", "model"],
    do: "#{title} (#{kind}: #{name})"

  defp marker_title(title, _kind, _name), do: title
end
