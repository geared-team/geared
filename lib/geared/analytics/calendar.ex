defmodule Geared.Analytics.Calendar do
  @moduledoc """
  Reporting periods in the organization's time zone. PostgreSQL supplies the
  time zone rules. Periods include the start and exclude the end.
  """
  import Ecto.Query
  alias Geared.{Instance, Repo}

  def local_times([]), do: []

  def local_times(times) do
    zone = Instance.timezone()

    Repo.all(
      from t in fragment("SELECT * FROM unnest(?::timestamptz[]) WITH ORDINALITY", ^times),
        order_by: t.ordinality,
        select: fragment("? AT TIME ZONE ?", t.unnest, ^zone)
    )
  end

  def dates(times) do
    Enum.map(local_times(times), fn time -> time && NaiveDateTime.to_date(time) end)
  end

  def utc_times(times) do
    zone = Instance.timezone()

    Repo.all(
      from t in fragment("SELECT * FROM unnest(?::timestamp[]) WITH ORDINALITY", ^times),
        order_by: t.ordinality,
        select: fragment("? AT TIME ZONE ?", t.unnest, ^zone)
    )
  end

  def midnights(dates) do
    dates |> Enum.map(&NaiveDateTime.new!(&1, ~T[00:00:00])) |> utc_times()
  end

  def previous_month(since, until) do
    [first, last] =
      [since, until]
      |> local_times()
      |> Enum.map(&NaiveDateTime.shift(&1, month: -1))
      |> utc_times()

    {first, last}
  end

  def buckets(%{since: since, until: until}, unit) do
    zone = Instance.timezone()

    Repo.all(
      from d in fragment(
             "SELECT generate_series(date_trunc(?, ?::timestamptz AT TIME ZONE ?), date_trunc(?, (?::timestamptz - interval '1 microsecond') AT TIME ZONE ?), ('1 ' || ?::text)::interval)",
             ^unit,
             ^since,
             ^zone,
             ^unit,
             ^until,
             ^zone,
             ^unit
           ),
           select: d.generate_series
    )
  end

  def weekday_seconds(since, until) do
    zone = Instance.timezone()

    Repo.one(
      from d in fragment(
             "SELECT generate_series(date_trunc('day', ?::timestamptz AT TIME ZONE ?), ?::timestamptz AT TIME ZONE ?, interval '1 day')",
             ^since,
             ^zone,
             ^until,
             ^zone
           ),
           where: fragment("extract(isodow FROM ?) < 6", d.generate_series),
           select:
             coalesce(
               sum(
                 fragment(
                   "extract(epoch FROM least((? + interval '1 day') AT TIME ZONE ?, ?::timestamptz) - greatest(? AT TIME ZONE ?, ?::timestamptz))::float",
                   d.generate_series,
                   ^zone,
                   ^until,
                   d.generate_series,
                   ^zone,
                   ^since
                 )
               ),
               0
             )
    )
  end

  def recent_weeks(%{since: since, until: until}, limit) do
    [first, last] = dates([since, DateTime.add(until, -1, :microsecond)])
    monday = Date.beginning_of_week(last)

    starts =
      for i <- 0..(limit - 1),
          date = Date.add(monday, -7 * i),
          Date.compare(date, Date.beginning_of_week(first)) != :lt,
          do: date

    boundaries = midnights([Date.add(monday, 7) | starts])

    Enum.zip_with([starts, tl(boundaries), boundaries], fn [date, a, b] ->
      %{
        since: Enum.max([a, since], DateTime),
        until: Enum.min([b, until], DateTime),
        from: Enum.max([date, first], Date),
        to: Enum.min([Date.add(date, 6), last], Date),
        full: DateTime.compare(a, since) != :lt and DateTime.compare(b, until) != :gt
      }
    end)
  end
end
