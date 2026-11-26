defmodule Geared.Analytics.TurnLabels do
  @moduledoc """
  Opt-in labels for the turn classes (`Geared.Analytics.TurnClasses`).
  No study validates the rules, so a person can give the class that they
  meant to some of their own turns. Geared compares the labels with the
  rules, in aggregate only.

  The rules:

  - A person labels only their own turns of the last 14 days: turns of
    interactive sessions whose `person` is the email of the person. The
    check reads `session_turns`, so a forged session or time fails.
  - A label keeps the class of the rules and the version of the rules at
    that time. The page shows the class of the rules only after the label,
    so the rules do not steer the label.
  - A person can delete all their labels.
  - The agreement shows for each class of the rules, never for one person.
    A class needs `Geared.Analytics.Privacy.min_group_size/0` people and
    `Privacy.min_group_turns/0` labels, else it shows no numbers. The
    page shows no total, so a hidden class cannot come from a subtraction.
  """

  import Ecto.Query

  alias Geared.{Repo, Rollups}
  alias Geared.Analytics.{Privacy, TurnClasses}

  @days 14
  @limit 40

  @doc "The number of days back that a person can label."
  def days, do: @days

  @doc """
  The last #{@limit} turns of `person` in the last #{@days} days, newest
  first: the session, the start (also in the dashboard time zone as
  `local`), the features, and the `label` and the `rule_class` of the
  label when the person gave one.
  """
  def recent(person) when is_binary(person) do
    now = DateTime.utc_now()

    turns =
      Rollups.all(
        "session_turns",
        own(person, DateTime.add(now, -@days * 86_400), now),
        """
        SELECT session_id, started_at, (started_at AT TIME ZONE 'UTC') AT TIME ZONE $9 AS local,
          #{Enum.join(TurnClasses.features(), ", ")}
        FROM rows WHERE interactive AND started_at >= $1
        ORDER BY started_at DESC LIMIT #{@limit}
        """,
        [Geared.Analytics.timezone()]
      )

    labels =
      from(l in "turn_labels",
        where: l.person == ^person and l.session_id in ^Enum.map(turns, & &1.session_id),
        select: {{l.session_id, l.started_at}, %{label: l.label, rule_class: l.rule_class}}
      )
      |> Repo.all()
      |> Map.new()

    for t <- turns do
      Map.merge(t, Map.get(labels, {t.session_id, t.started_at}, %{label: nil, rule_class: nil}))
    end
  end

  @doc """
  Stores the class `label` that `person` gives to their turn of
  `session_id` that started at `started_at` (a `NaiveDateTime` in UTC).
  Returns `{:ok, rule_class}`, `{:error, :not_own}` when the turn is not
  a recent turn of the person, or `{:error, :unknown_class}`.
  """
  def label(person, session_id, %NaiveDateTime{} = started_at, label) when is_binary(person) do
    at = DateTime.from_naive!(started_at, "Etc/UTC")
    since = DateTime.add(DateTime.utc_now(), -@days * 86_400)

    turn =
      if DateTime.compare(at, since) != :lt do
        "session_turns"
        |> Rollups.all(
          own(person, at, DateTime.add(at, 1, :second)),
          """
          SELECT #{Enum.join(TurnClasses.features(), ", ")} FROM rows
          WHERE interactive AND session_id = $9 AND started_at = $10
          """,
          [session_id, started_at]
        )
        |> List.first()
      end

    cond do
      label not in Enum.map(TurnClasses.classes(), &elem(&1, 0)) ->
        {:error, :unknown_class}

      turn == nil ->
        {:error, :not_own}

      true ->
        rule_class = TurnClasses.classify(turn)
        now = DateTime.utc_now()

        Repo.insert_all(
          "turn_labels",
          [
            %{
              session_id: session_id,
              started_at: started_at,
              person: person,
              label: label,
              rule_class: rule_class,
              version: TurnClasses.version(),
              inserted_at: now,
              updated_at: now
            }
          ],
          on_conflict: {:replace, [:label, :rule_class, :version, :updated_at]},
          conflict_target: [:session_id, :started_at]
        )

        {:ok, rule_class}
    end
  end

  @doc "Deletes all labels of `person`. Returns the number of labels."
  def delete_all(person) when is_binary(person) do
    {count, _} = Repo.delete_all(from(l in "turn_labels", where: l.person == ^person))
    count
  end

  @doc """
  The agreement of the rules with the labels of the current version, for
  the turns in the filters. One row for each class of the rules with
  labels, in the order of `TurnClasses.classes/0`: the labels, the share
  where the label is the class of the rules, and nil or the reason that
  the minimum group withholds the class.
  """
  def agreement(filters) do
    rows =
      Rollups.all(
        "session_turns",
        filters,
        """
        SELECT l.rule_class, count(*) AS labels, count(*) FILTER (WHERE l.label = l.rule_class) AS agreed,
          count(DISTINCT l.person) AS people
        FROM rows r JOIN turn_labels l ON l.session_id = r.session_id AND l.started_at = r.started_at
        WHERE r.interactive AND r.started_at >= $1 AND l.version = $9
        GROUP BY l.rule_class
        """,
        [TurnClasses.version()]
      )
      |> Map.new(&{&1.rule_class, &1})

    for {class, name, _} <- TurnClasses.classes(), row = rows[class] do
      withheld = Privacy.withheld(row.people, row.labels)

      %{
        class: class,
        name: name,
        withheld: withheld,
        labels: if(is_nil(withheld), do: row.labels),
        agreement: if(is_nil(withheld), do: row.agreed / row.labels)
      }
    end
  end

  defp own(person, since, until),
    do: %{since: since, until: until, teams: :all, person: person, agent: nil}
end
