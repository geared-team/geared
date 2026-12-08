defmodule Geared.Analytics.Timeline do
  @moduledoc """
  Sessions over time, with one row for each repository or team, for the
  dot rows (`GearedWeb.Charts.timeline/1`).

  Rules:

  - A session counts in each bucket in which it has an event, as in
    `Geared.Analytics.series/2`. The agent, team and person filters apply.
  - Repository rows: the repositories of a session by the rule of
    `Geared.Analytics.Delivery.session_repo_pairs/1`. A session in two
    repositories counts in both rows. A session without a repository
    counts in the row "No repository".
  - Team rows: the team of the session. A session without a team counts in
    the row "No team".
  - The rows are in the order of their first bucket, then by name, never by
    count. After 8 rows, the rest go into one row "Other", so the rows
    always add up to the top chart.
  - The bucket is an hour for a window up to 2 days, a day up to 31 days and
    a week after that, so that each bucket has room for one mark.

  Returns `%{bucket, buckets, rows}`. Each row has `key` (the repository or
  team, nil for "Other" and for the row without one), `label`, `counts`,
  the sessions by bucket, and `sessions` and `people`, the distinct
  sessions and people of the row in the window.
  """

  alias Geared.{Analytics, Rollups}
  alias Geared.Analytics.Delivery

  @rows 8

  def bucket(%{since: since, until: until}) do
    hours = DateTime.diff(until, since, :hour)

    cond do
      hours <= 48 -> "hour"
      hours <= 31 * 24 -> "day"
      true -> "week"
    end
  end

  def repos(filters) do
    bucket = bucket(filters)
    active = active(filters, bucket)

    repos =
      active
      |> Enum.map(& &1.root)
      |> Enum.uniq()
      |> Delivery.session_repo_pairs()
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    items = for a <- active, repo <- Map.get(repos, a.root, [nil]), do: Map.put(a, :key, repo)
    result(filters, bucket, items, "No repository")
  end

  def teams(filters) do
    bucket = bucket(filters)
    items = for a <- active(filters, bucket), do: Map.put(a, :key, a.team)
    result(filters, bucket, items, "No team")
  end

  # The sessions with an event in each bucket, with their team.
  defp active(filters, bucket) do
    Rollups.all(
      "session_hours",
      filters,
      """
      SELECT date_trunc($9, (hour AT TIME ZONE 'UTC') AT TIME ZONE $10) AS bucket, root,
        max(team) AS team, max(person) AS person
      FROM rows WHERE events > 0 GROUP BY 1, 2
      """,
      [bucket, Analytics.timezone()],
      hours: true
    )
  end

  defp result(filters, bucket, items, none) do
    counts = Enum.frequencies_by(items, &{&1.key, &1.bucket})

    first =
      Enum.reduce(counts, %{}, fn {{key, b}, _}, acc ->
        Map.update(acc, key, b, &Enum.min([&1, b], NaiveDateTime))
      end)

    {shown, rest} =
      first
      |> Map.delete(nil)
      |> Enum.sort_by(fn {key, b} -> {NaiveDateTime.to_iso8601(b), key} end)
      |> Enum.map(&elem(&1, 0))
      |> Enum.split(@rows)

    rest = MapSet.new(rest)

    rows =
      Enum.map(shown, fn key -> row(key, key, items, &(&1 == key)) end) ++
        if(MapSet.size(rest) > 0,
          do: [row(nil, "Other", items, &MapSet.member?(rest, &1))],
          else: []
        ) ++
        if(Map.has_key?(first, nil), do: [row(nil, none, items, &is_nil/1)], else: [])

    %{bucket: bucket, buckets: Analytics.buckets(filters, bucket), rows: rows}
  end

  defp row(key, label, items, member?) do
    items = Enum.filter(items, &member?.(&1.key))

    %{
      key: key,
      label: label,
      counts: Enum.frequencies_by(items, & &1.bucket),
      sessions: items |> Enum.uniq_by(& &1.root) |> length(),
      people: items |> Enum.map(& &1.person) |> Enum.reject(&is_nil/1) |> Enum.uniq() |> length()
    }
  end
end
