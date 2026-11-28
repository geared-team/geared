defmodule Geared.Analytics.Configs do
  @moduledoc """
  Compares sessions by configuration. The hook sends a fingerprint of the
  configuration files at the start of each session (hashes of CLAUDE.md
  and AGENTS.md, and a hash of the skill names). Sessions with the same
  fingerprint form a group.

  An admin can name a set of fingerprints (`Geared.Analytics.Configs.Group`),
  for example "with the security MCP". A named group has the sessions of
  all its fingerprints, each session once, and its numbers come from the
  same rule as a fingerprint: sums over the sessions and the pull requests
  of the group, not a mean of the fingerprint values.

  A row shows its numbers for any count of sessions. Below
  `min_sessions/0` sessions, the page marks the row as low confidence.
  The kind of task explains much of a difference, so the page states what
  Geared observed, not a cause.
  """

  import Ecto.Query
  import Geared.Analytics.Query
  alias Geared.Repo
  alias Geared.Activity.Event
  alias Geared.Analytics.Configs.Group
  alias Geared.Outcomes.PullRequest

  @min_sessions 5

  def min_sessions, do: @min_sessions

  @doc "One row for each fingerprint of the filters, the newest first."
  def configs(filters), do: page(filters, []).configs

  @doc """
  The rows of the fingerprints (`configs`) and of the named `groups` in
  the filters. A group row has `group`, `fingerprints` (its fingerprints
  with sessions in the filters) and the numbers of its sessions. The last
  group row (`group: nil`) has the sessions in no named group, when there
  are groups and such sessions.
  """
  def page(filters, groups) do
    rows = rows(filters)
    ids = rows |> Enum.map(& &1.session_id) |> Enum.uniq()
    data = %{costs: session_costs(ids), merged: merged_by_session(ids)}
    by_fingerprint = Enum.group_by(rows, & &1.fingerprint)
    sessions = Map.new(by_fingerprint, fn {fp, rs} -> {fp, Enum.map(rs, & &1.session_id)} end)

    configs =
      by_fingerprint
      |> Enum.map(fn {fp, rs} ->
        Map.merge(
          %{
            fingerprint: fp,
            parts: hd(rs).parts,
            first_seen: rs |> Enum.map(& &1.time) |> Enum.min(DateTime)
          },
          numbers(sessions[fp], data)
        )
      end)
      |> Enum.sort_by(& &1.first_seen, {:desc, DateTime})

    %{configs: configs, groups: group_rows(groups, sessions, data)}
  end

  defp group_rows([], _sessions, _data), do: []

  defp group_rows(groups, sessions, data) do
    named =
      for g <- groups do
        present = Enum.filter(g.fingerprints, &Map.has_key?(sessions, &1))

        Map.merge(
          %{group: g, fingerprints: present},
          numbers(group_sessions(sessions, present), data)
        )
      end

    grouped = groups |> Enum.flat_map(& &1.fingerprints) |> MapSet.new()
    rest = sessions |> Map.keys() |> Enum.reject(&MapSet.member?(grouped, &1))

    case group_sessions(sessions, rest) do
      [] -> named
      ids -> named ++ [Map.merge(%{group: nil, fingerprints: rest}, numbers(ids, data))]
    end
  end

  defp group_sessions(sessions, fingerprints),
    do: fingerprints |> Enum.flat_map(&Map.get(sessions, &1, [])) |> Enum.uniq()

  # The numbers of a set of sessions: each session and each pull request
  # counts once.
  defp numbers(ids, %{costs: costs, merged: merged}) do
    ids = Enum.uniq(ids)
    prs = ids |> Enum.flat_map(&Map.get(merged, &1, [])) |> Enum.uniq_by(& &1.url)
    spend = ids |> Enum.map(&costs[&1]) |> Enum.reject(&is_nil/1)
    checked = Enum.filter(prs, &(&1.surviving_lines && &1.additions && &1.additions > 0))

    %{
      sessions: length(ids),
      merged: length(prs),
      spend_per_session: if(spend != [], do: Enum.sum(spend) / length(spend)),
      spend_per_change: if(spend != [] and prs != [], do: Enum.sum(spend) / length(prs)),
      survival:
        if(checked != [],
          do: Enum.sum_by(checked, & &1.surviving_lines) / Enum.sum_by(checked, & &1.additions)
        )
    }
  end

  @doc "The sessions of the group of `fingerprint` in `configs/1`."
  def session_ids(filters, fingerprint) do
    for r <- rows(filters), r.fingerprint == fingerprint, uniq: true, do: r.session_id
  end

  @doc "The sessions of the named group `name` in `page/2`."
  def group_session_ids(filters, name) do
    case Repo.get_by(Group, name: name) do
      nil -> []
      g -> for r <- rows(filters), r.fingerprint in g.fingerprints, uniq: true, do: r.session_id
    end
  end

  ## Named groups

  def list_groups, do: Repo.all(from g in Group, order_by: g.name)

  def change_group(attrs \\ %{}), do: Group.changeset(%Group{}, attrs)

  def create_group(attrs), do: %Group{} |> Group.changeset(attrs) |> Repo.insert()

  def delete_group(id) do
    case Repo.get(Group, id) do
      nil -> {:error, :not_found}
      g -> Repo.delete(g)
    end
  end

  defp rows(filters) do
    from(e in Event,
      where: e.kind == "session_config",
      select: %{
        session_id: e.session_id,
        fingerprint: fragment("?->>'fingerprint'", e.data),
        parts: fragment("?->'parts'", e.data),
        time: e.time
      }
    )
    |> scope(Map.delete(filters, :person))
    |> person_sessions(filters)
    |> Repo.all()
  end

  defp merged_by_session(ids) do
    from(e in Event,
      join: p in PullRequest,
      on: p.url == fragment("?->>'url'", e.data),
      where: e.kind == "pull_request" and p.state == "merged",
      select: {e.session_id, p}
    )
    |> of_sessions(ids)
    |> Repo.all()
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end
end
