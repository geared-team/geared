defmodule Geared.Analytics.Stages do
  @moduledoc """
  The adoption stage of each person, from their active days
  (`Geared.Analytics.People.active_days/2`) in the window that ends with
  the local date of the end of the range. The cut points and the window
  live in `config :geared, :adoption_stages`, with a version.

  - `daily`: 16 or more active days in the window.
  - `regular`: 8 to 15. `occasional`: 2 to 7. `tried`: 1.
  - `lapsed`: no active day in the window, and at least one active day at
    any time before it.
  - `not_started`: no active day at any time, for example a person on a
    team roster (`team_members`) without data. Raw rows can expire
    (`Geared.Retention`), so "never" means "never in the stored data".

  So every person has one stage. The people are those with an active day
  in the last 8 weeks, the people of the rosters and the people that the
  caller names.

  Holidays: when the install has a holiday region (`Geared.Holidays`), a
  public holiday without an active day of the person is not a counted
  day. The window is the last 28 counted days, so an idle holiday is not
  an inactive day: the window goes one day further back for each one. A
  holiday with an active day is a normal active day. Without a region,
  the window is 28 local dates.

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

  @doc """
  The window in words, in weeks when it is whole weeks ("4 weeks"), so it
  does not read as a typo next to a range of 30 days.
  """
  def window_text,
    do: if(rem(@window, 7) == 0, do: "#{div(@window, 7)} weeks", else: "#{@window} days")

  @doc "The fewest active days of each active stage, as `{stage, days}` from the fewest days."
  def cuts,
    do: @cuts |> Enum.map(fn {name, min} -> {Atom.to_string(name), min} end) |> Enum.reverse()

  @doc "The stages with active days in the window, from the fewest days, as strings."
  def active_stages, do: Enum.map(cuts(), &elem(&1, 0))

  @doc """
  The active days of each active stage in words, from the config, for
  example "tried (1), occasional (2 to 7) and daily (8 or more)".
  """
  def cuts_text do
    cuts = cuts()
    tops = cuts |> Enum.drop(1) |> Enum.map(&(elem(&1, 1) - 1))

    parts =
      Enum.zip_with(cuts, tops ++ [nil], fn
        {name, min}, nil -> "#{name} (#{min} or more)"
        {name, min}, min -> "#{name} (#{min})"
        {name, min}, top -> "#{name} (#{min} to #{top})"
      end)

    Enum.join(Enum.drop(parts, -1), ", ") <> " and " <> List.last(parts)
  end

  @doc "All stages in display order: not started, the active stages, lapsed."
  def stages, do: ["not_started" | active_stages()] ++ ["lapsed"]

  @doc """
  The place of a stage from no use to daily use, for a sort: not started,
  lapsed, then the active stages from the fewest days.
  """
  def rank(stage),
    do: Enum.find_index(["not_started", "lapsed" | active_stages()], &(&1 == stage))

  @doc "The name of a stage for the page."
  def label("not_started"), do: "Not started"
  def label(stage), do: String.capitalize(stage)

  @doc """
  The stage from the active days in the window (`current`), and whether
  the person had an active day at any time before the window.
  """
  def stage(current, _before) when current > 0,
    do: Enum.find_value(@cuts, fn {name, min} -> if current >= min, do: Atom.to_string(name) end)

  def stage(0, true), do: "lapsed"
  def stage(0, false), do: "not_started"

  @doc """
  The counted days of the window that ends with `last`, newest first: a
  list of #{@window} dates. A date in `holidays` without a date in
  `active` is not a counted day.
  """
  def window(active, holidays, last) do
    last
    |> Stream.iterate(&Date.add(&1, -1))
    |> Stream.reject(&(MapSet.member?(holidays, &1) and not MapSet.member?(active, &1)))
    |> Enum.take(@window)
  end

  @doc "The active days in each of the last 8 blocks of 7 dates that end with `last`, oldest first."
  def weekly(active, last) do
    for k <- (@weeks - 1)..0//-1 do
      Enum.count(0..6, &MapSet.member?(active, Date.add(last, -7 * k - &1)))
    end
  end

  # The first date that the window or the sparkline can reach: the walk
  # of `window/3` when no holiday has an active day.
  defp first_date(holidays, last) do
    oldest = MapSet.new() |> window(holidays, last) |> List.last()
    Enum.min([oldest, Date.add(last, -7 * @weeks + 1)], Date)
  end

  @doc """
  The stage of each person in the filters at the end of the window, by
  the lower case email. Each value has `person` (the email as the data
  has it, or as the roster has it), `stage`, `days` (the active days in
  the window), `weekly` (`weekly/2`) and `teams`: the teams with an
  active day in the window, or in the last 8 weeks for a lapsed person,
  and the teams with the person on their roster.

  `rosters` maps each team to the lower case emails of its roster.
  `extra` names more people as `{email, team}`, for example the people of
  a table with the team of their sessions. A person
  without an active day in the last 8 weeks is `lapsed` when the stored
  data has an active day of them before, else `not_started`.
  """
  def people(filters, rosters, extra \\ []) do
    tz = Geared.Analytics.timezone()
    last = last_date(filters.until, tz)
    holidays = Holidays.dates(Date.add(last, -365), last)
    since = midnight(first_date(holidays, last), tz)

    days = People.active_days(%{filters | since: since}, tz)
    by_person = Enum.group_by(days, &String.downcase(elem(&1, 1)))

    roster_teams =
      for {team, emails} <- rosters, email <- emails, reduce: %{} do
        acc -> Map.update(acc, email, [team], &[team | &1])
      end

    named = Enum.group_by(extra, &String.downcase(elem(&1, 0)), &elem(&1, 1))
    keys = Enum.uniq(Map.keys(by_person) ++ Map.keys(roster_teams) ++ Map.keys(named))

    before = keys |> Kernel.--(Map.keys(by_person)) |> active_before(%{filters | until: since})

    Map.new(keys, fn key ->
      rows = Map.get(by_person, key, [])
      active = MapSet.new(rows, &elem(&1, 2))
      window = MapSet.new(window(active, holidays, last))
      current = Enum.count(window, &MapSet.member?(active, &1))
      counted = if current > 0, do: window, else: active

      {key,
       %{
         person: display(rows, key),
         stage: stage(current, rows != [] or MapSet.member?(before, key)),
         days: current,
         weekly: weekly(active, last),
         teams:
           Enum.uniq(
             for({team, _, date} <- rows, MapSet.member?(counted, date), do: team) ++
               Map.get(roster_teams, key, []) ++ Map.get(named, key, [])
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

  # The set of the lower case emails of `emails` with an active day in the
  # filters before `until` of the filters, at any age: a human prompt in an
  # interactive session or a decision by hand.
  defp active_before([], _filters), do: MapSet.new()

  defp active_before(emails, filters) do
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

    MapSet.new(prompts ++ decisions, & &1.p)
  end
end
