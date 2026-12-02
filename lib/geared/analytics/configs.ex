defmodule Geared.Analytics.Configs do
  @moduledoc """
  The configuration of each session. The hook sends a fingerprint of the
  configuration files at the start of each session (hashes of CLAUDE.md
  and AGENTS.md, a hash of the skill names, and from Claude Code the MCP
  server and plugin names, `Geared.Ingest.Hook`).
  """

  import Ecto.Query
  import Geared.Analytics.Query
  alias Geared.Repo
  alias Geared.Activity.Event

  @doc """
  The configuration of each session start of the sessions `ids`, by
  `{session_id, fingerprint}`: `parts`, `mcp_servers` and `plugins` (the
  names) and `skills` (the names in the latest skill list of the session),
  each nil when the client sent no list.
  """
  def snapshots(ids) do
    ids = Enum.uniq(ids)

    skills =
      Repo.query!(
        """
        SELECT DISTINCT ON (session_id) session_id,
          ARRAY(SELECT s->>'name' FROM jsonb_array_elements(skills) s ORDER BY 1)
        FROM session_skills WHERE session_id = ANY($1) ORDER BY session_id, time DESC
        """,
        [ids]
      ).rows
      |> Map.new(fn [id, names] -> {id, names} end)

    names = fn
      nil -> nil
      list -> list |> Enum.map(&(&1["name"] || &1)) |> Enum.uniq() |> Enum.sort()
    end

    from(e in Event,
      where: e.kind == "session_config",
      select: %{
        session_id: e.session_id,
        fingerprint: fragment("?->>'fingerprint'", e.data),
        parts: fragment("?->'parts'", e.data),
        mcp_servers: fragment("?->'mcp_servers'", e.data),
        plugins: fragment("?->'plugins'", e.data)
      }
    )
    |> of_sessions(ids)
    |> Repo.all()
    |> Map.new(fn r ->
      {{r.session_id, r.fingerprint},
       %{
         parts: r.parts,
         skills: skills[r.session_id],
         mcp_servers: names.(r.mcp_servers),
         plugins: names.(r.plugins)
       }}
    end)
  end
end
