defmodule Geared.Analytics.Configs do
  @moduledoc """
  Compares sessions by configuration. The hook sends a fingerprint of the
  configuration files at the start of each session (hashes of CLAUDE.md
  and AGENTS.md, and a hash of the skill names). Sessions with the same
  fingerprint form a group.

  A group shows its numbers for any count of sessions. Below
  `min_sessions/0` sessions, the page marks the group as low confidence.
  The kind of task explains much of a difference, so the page states what
  Geared observed, not a cause.
  """

  import Ecto.Query
  import Geared.Analytics.Query
  alias Geared.Repo
  alias Geared.Activity.Event
  alias Geared.Outcomes.PullRequest

  @min_sessions 5

  def min_sessions, do: @min_sessions

  def configs(filters) do
    rows = rows(filters)

    ids = rows |> Enum.map(& &1.session_id) |> Enum.uniq()
    costs = session_costs(ids)
    merged = merged_by_session(ids)

    rows
    |> Enum.group_by(& &1.fingerprint)
    |> Enum.map(fn {fp, rs} ->
      sessions = rs |> Enum.map(& &1.session_id) |> Enum.uniq()
      prs = sessions |> Enum.flat_map(&Map.get(merged, &1, [])) |> Enum.uniq_by(& &1.url)
      spend = sessions |> Enum.map(&costs[&1]) |> Enum.reject(&is_nil/1)
      checked = Enum.filter(prs, &(&1.surviving_lines && &1.additions && &1.additions > 0))

      %{
        fingerprint: fp,
        parts: hd(rs).parts,
        first_seen: rs |> Enum.map(& &1.time) |> Enum.min(DateTime),
        sessions: length(sessions),
        merged: length(prs),
        spend_per_session: if(spend != [], do: Enum.sum(spend) / length(spend)),
        spend_per_change: if(spend != [] and prs != [], do: Enum.sum(spend) / length(prs)),
        survival:
          if(checked != [],
            do: Enum.sum_by(checked, & &1.surviving_lines) / Enum.sum_by(checked, & &1.additions)
          )
      }
    end)
    |> Enum.sort_by(& &1.first_seen, {:desc, DateTime})
  end

  @doc "The sessions of the group of `fingerprint` in `configs/1`."
  def session_ids(filters, fingerprint) do
    for r <- rows(filters), r.fingerprint == fingerprint, uniq: true, do: r.session_id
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
