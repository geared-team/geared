defmodule Geared.Analytics.Configs do
  @moduledoc """
  Compares sessions by configuration. The hook sends a fingerprint of the
  configuration files at the start of each session (hashes of CLAUDE.md
  and AGENTS.md, and a hash of the skill names). Sessions with the same
  fingerprint form a group.

  An admin can name a set of fingerprints (`Geared.Analytics.Configs.Group`),
  for example "with the security MCP". The practices page compares the
  sessions of a group with the other sessions with a fingerprint
  (`Geared.Analytics.SessionDrivers.config_group/1`), with the gate and
  the interval of the practices.
  """

  import Ecto.Query
  import Geared.Analytics.Query
  alias Geared.Repo
  alias Geared.Activity.Event
  alias Geared.Analytics.Configs.Group
  alias Geared.Outcomes.PullRequest

  @doc """
  One row for each fingerprint of the filters, the newest first, with
  `fingerprint`, `parts`, `first_seen` and the numbers of its sessions.
  """
  def configs(filters) do
    rows = rows(filters)
    ids = rows |> Enum.map(& &1.session_id) |> Enum.uniq()
    data = %{costs: session_costs(ids), merged: merged_by_session(ids)}
    by_fingerprint = Enum.group_by(rows, & &1.fingerprint)
    sessions = Map.new(by_fingerprint, fn {fp, rs} -> {fp, Enum.map(rs, & &1.session_id)} end)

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
  end

  @doc """
  The fingerprints of each session in the filters, as a map from the
  session to its distinct fingerprints. A resumed session can have more
  than one.
  """
  def fingerprints(filters) do
    filters
    |> rows()
    |> Enum.group_by(& &1.session_id, & &1.fingerprint)
    |> Map.new(fn {id, fps} -> {id, Enum.uniq(fps)} end)
  end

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

  @doc "The sessions of the named group `name`."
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
