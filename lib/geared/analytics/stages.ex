defmodule Geared.Analytics.Stages do
  @moduledoc """
  The adoption stage of each person, from their active days
  (`Geared.Analytics.People.active_days/2`) in the window that ends with
  the local date of the end of the range. The cut points and the window
  live in `config :geared, :adoption_stages`, with a version.

  - `daily`: 16 or more active days in the window.
  - `regular`: 8 to 15. `occasional`: 2 to 7. `tried`: 1.
  - `lapsed`: no active day in the window, and at least one in the
    window before it.
  - `not_started`: on a team roster (`team_members`) and no active day in
    the data of the filters at any age. Raw rows can expire
    (`Geared.Retention`), so "never" means "never in the stored data".
  - `none`: no active day in the two windows, and not "not started". For
    example a person who was active three months ago, or a person with
    only agent work. These people have no stage.

  Holidays: when the install has a holiday region (`Geared.Holidays`), a
  public holiday without an active day of the person is not a counted
  day. The window is the last 28 counted days, and the window before it
  is the 28 counted days before that. So an idle holiday is not an
  inactive day: the window goes one day further back for each one. A
  holiday with an active day is a normal active day. Without a region,
  each window is 28 local dates.

  The sparkline counts the active days of each of the last 8 blocks of 7
  local dates, oldest first, with no holiday rule: it shows what
  happened.
  """

  alias Geared.{Holidays, Repo, Rollups}
  alias Geared.Analytics.People

  @config Application.compile_env!(:geared, :adoption_stages)
  @window @config[:window_days]
  @cuts @config[:stages]
  @weeks 8

  def version, do: @config[:version]
  def window_days, do: @window

  @doc "The stages with active days in the window, from the fewest days, as strings."
  def active_stages, do: @cuts |> Enum.map(&Atom.to_string(elem(&1, 0))) |> Enum.reverse()

  @doc "All stages in display order: not started, the active stages, lapsed."
  def stages, do: ["not_started" | active_stages()] ++ ["lapsed"]

  @doc "The name of a stage for the page."
  def label("not_started"), do: "Not started"
  def label("none"), do: "–"
  def label(stage), do: String.capitalize(stage)

  @doc """
  The stage from the active days in the window (`current`) and in the
  window before it (`previous`). `never_active` is true for a person on a
  roster with no active day in the stored data.
  """
  def stage(current, previous, never_active \\ false)

  def stage(current, _previous, _never) when current > 0,
    do: Enum.find_value(@cuts, fn {name, min} -> if current >= min, do: Atom.to_string(name) end)

  def stage(0, previous, _never) when previous > 0, do: "lapsed"
  def stage(0, 0, true), do: "not_started"
  def stage(0, 0, false), do: "none"

  @doc """
  The counted days of the two windows that end with `last`, newest first,
  as `{current, previous}`: lists of `@window` dates each. A date in
  `holidays` without a date in `active` is not a counted day.
  """
  def windows(active, holidays, last) do
    last
    |> Stream.iterate(&Date.add(&1, -1))
    |> Stream.reject(&(MapSet.member?(holidays, &1) and not MapSet.member?(active, &1)))
    |> Enum.take(2 * @window)
    |> Enum.split(@window)
  end

  @doc "The active days in each of the last 8 blocks of 7 dates that end with `last`, oldest first."
  def weekly(active, last) do
    for k <- (@weeks - 1)..0//-1 do
      Enum.count(0..6, &MapSet.member?(active, Date.add(last, -7 * k - &1)))
    end
  end

  # The first date that the windows or the sparkline can reach: the walk
  # of `windows/3` when no holiday has an active day.
  defp first_date(holidays, last) do
    {_, previous} = windows(MapSet.new(), holidays, last)
    Enum.min([List.last(previous), Date.add(last, -7 * @weeks + 1)], Date)
  end

  @doc """
  The stage of each person in the filters at the end of the window, by
  the lower case email. Each value has `person` (the email as the data
  has it, or as the roster has it), `stage`, `days` (the active days in
  the window), `weekly` (`weekly/2`) and `teams`: the teams with an
  active day in the window, or in the window before it for a lapsed
  person, and the teams with the person on their roster.

  `rosters` maps each team to the lower case emails of its roster. A
  roster person without an active day in the two windows is
  `not_started` when the stored data has no active day of them.
  """
  def people(filters, rosters) do
    tz = Geared.Analytics.timezone()
    last = last_date(filters.until, tz)
    holidays = Holidays.dates(Date.add(last, -365), last)
    first = first_date(holidays, last)

    days = People.active_days(%{filters | since: midnight(first, tz)}, tz)
    by_person = Enum.group_by(days, &String.downcase(elem(&1, 1)))

    roster_teams =
      for {team, emails} <- rosters, email <- emails, reduce: %{} do
        acc -> Map.update(acc, email, [team], &[team | &1])
      end

    idle = Map.keys(roster_teams) -- Map.keys(by_person)
    never = MapSet.new(idle -- ever_active(idle, filters))

    Map.new(Enum.uniq(Map.keys(by_person) ++ Map.keys(roster_teams)), fn key ->
      rows = Map.get(by_person, key, [])
      active = MapSet.new(rows, &elem(&1, 2))
      {current_dates, previous_dates} = windows(active, holidays, last)
      current = Enum.count(current_dates, &MapSet.member?(active, &1))
      previous = Enum.count(previous_dates, &MapSet.member?(active, &1))
      window = MapSet.new(if current > 0, do: current_dates, else: previous_dates)

      {key,
       %{
         person: display(rows, key),
         stage: stage(current, previous, MapSet.member?(never, key)),
         days: current,
         weekly: weekly(active, last),
         teams:
           Enum.uniq(
             for({team, _, date} <- rows, MapSet.member?(window, date), do: team) ++
               Map.get(roster_teams, key, [])
           )
       }}
    end)
  end

  defp display([{_team, person, _date} | _], _key), do: person
  defp display([], key), do: key

  defp last_date(until, tz) do
    %{rows: [[date]]} =
      Repo.query!("SELECT (($1::timestamptz - interval '1 microsecond') AT TIME ZONE $2)::date", [
        until,
        tz
      ])

    date
  end

  defp midnight(date, tz) do
    %{rows: [[t]]} = Repo.query!("SELECT ($1::date::timestamp AT TIME ZONE $2)", [date, tz])
    t
  end

  # The lower case emails of `emails` with an active day in the filters
  # before the end of the window, at any age: a human prompt in an
  # interactive session or a decision by hand.
  defp ever_active([], _filters), do: []

  defp ever_active(emails, filters) do
    all = %{filters | since: ~U[2000-01-01 00:00:00Z]}

    prompts =
      Rollups.all(
        "session_turns",
        all,
        "SELECT DISTINCT lower(person) AS p FROM rows WHERE interactive AND lower(person) = ANY($9) AND started_at < $2",
        [emails]
      )

    decisions =
      Rollups.all(
        "session_hour_decisions",
        all,
        "SELECT DISTINCT lower(person) AS p FROM rows WHERE lower(person) = ANY($9) AND by_user + rejected_by_user > 0",
        [emails]
      )

    Enum.map(prompts ++ decisions, & &1.p)
  end
end
