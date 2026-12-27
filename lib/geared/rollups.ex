defmodule Geared.Rollups do
  @moduledoc """
  Values that Geared computes once from the raw rows, so pages do not scan
  every event of a range (docs/rollups.md).

  Each rollup row belongs to one session. One SQL builder for each table
  makes the rows of a table from the raw rows that match a filter:

  - `refresh/1` builds the rows of whole sessions again: it deletes their
    stored rows and inserts new rows in one transaction.
  - `run/0` refreshes full sessions in `rollup_queue` and hours in `rollup_changes`. `Geared.Activity.insert/2`
    adds the sessions of each insert to the queue, in the insert
    transaction. The insert adds rows only, so it locks no rollup row.
  - `backfill/0` refreshes the sessions of one day of history, from now
    back to the oldest row. `rollup_state.backfill_before` is the time
    before which the history is not built yet.
  - `session_days` merges the `session_hours` rows of each session and UTC
    day. `refresh/1` writes them after the hour rows.
  - Pages use completed summaries during an ordinary refresh. Partial
    hours, new sessions, changes to session facts and unbuilt history
    use raw data. The worker publishes a batch in one transaction.

  Only one process refreshes at a time (`Geared.Rollups.Worker`), so two
  refreshes of one session never meet.

  The cost of a request comes from the cost rule of
  `Geared.Activity.Prices` when a builder runs: the reported cost, else
  the tokens times the price at the time of the request. `reprice/0`
  builds the sessions with an estimated or unpriced cost again after a
  price change.

  The team, person and agent of a rollup row are those of its session
  (`Geared.Activity.SessionFacts`): the OpenTelemetry team and person when
  the session has them. A Codex subagent thread keeps its own session ID
  and has its main session in `root`. The mode and the commits are those of
  the main session.
  """

  alias Geared.Repo
  alias Geared.Activity.{Prices, SessionFacts}
  alias Geared.Analytics.{Alerts, Attention, Health, Query, Savings}

  @session ~w(session_id root agent team person)
  @measures ~w(commits human_seconds agent_seconds)
  @hour_tables ~w(session_hours session_hour_models session_hour_tools session_hour_decisions session_hour_prompts)

  # {column, SQL over the events of one session hour, value without events}.
  # `cost` and `estimated` come from the cost rule (`Geared.Activity.Prices`).
  defp event_sums do
    {edit, shell, web, web_prefix} = Attention.categories()

    [
      {"project", "max(attributes->>'project') FILTER (WHERE kind = 'request')", nil},
      {"events", "count(*)", 0},
      {"first", "min(time)", nil},
      {"last", "max(time)", nil},
      {"requests", "count(*) FILTER (WHERE kind = 'request')", 0},
      {"priced", "count(cost) FILTER (WHERE kind = 'request')", 0},
      {"cost", "sum(cost) FILTER (WHERE kind = 'request')", nil},
      {"estimated_cost", "sum(cost) FILTER (WHERE kind = 'request' AND estimated)", nil}
    ] ++
      for(
        t <- ~w(input_tokens output_tokens cache_read_tokens cache_creation_tokens),
        do: {t, "coalesce(sum((data->>'#{t}')::bigint) FILTER (WHERE kind = 'request'), 0)", 0}
      ) ++
      [
        {"api_errors", "count(*) FILTER (WHERE kind = 'api_error')", 0},
        {"tool_calls", "count(*) FILTER (WHERE kind = 'tool_result')", 0},
        {"tool_failures",
         "count(*) FILTER (WHERE kind = 'tool_result' AND (data->>'success')::boolean = false)",
         0},
        {"edit_calls", tool_count(edit), 0},
        {"shell_calls", tool_count(shell), 0},
        {"web_calls",
         "count(*) FILTER (WHERE kind = 'tool_result' AND (data->>'tool' IN (#{quote_list(web)}) OR data->>'tool' LIKE '#{web_prefix}%'))",
         0},
        {"approvals",
         "count(*) FILTER (WHERE kind = 'tool_decision' AND data->>'decided_by' = 'user' AND data->>'decision' = 'accept')",
         0},
        {"commits", "count(*) FILTER (WHERE kind = 'commit')", 0}
      ]
  end

  defp tool_count(tools),
    do: "count(*) FILTER (WHERE kind = 'tool_result' AND data->>'tool' IN (#{quote_list(tools)}))"

  defp quote_list(values), do: Enum.map_join(values, ", ", &quote_text/1)
  defp quote_text(nil), do: "NULL"
  defp quote_text(v), do: "'" <> String.replace(v, "'", "''") <> "'"

  defp point_sums do
    [{"points", "count(*)", 0}] ++
      for m <- @measures,
          do:
            {"m_#{m}",
             "coalesce(sum(value) FILTER (WHERE measure = '#{m}' AND temporality = 1), 0)", 0}
  end

  # The columns of `session_hours` after the hour. `session_days` has them
  # after the day.
  defp hour_values,
    do:
      ~w(interactive committed delivered) ++
        Enum.map(event_sums(), &elem(&1, 0)) ++ Enum.map(point_sums(), &elem(&1, 0))

  @doc "The columns of a rollup table, in the order of its builder."
  def columns("session_hours"), do: @session ++ ["hour" | hour_values()]
  def columns("session_days"), do: @session ++ ["day" | hour_values()]

  def columns("session_hour_models"),
    do:
      @session ++
        ~w(hour model thread agent_type age requests priced cost input_tokens output_tokens cache_read_tokens cache_creation_tokens split_input split_cache_read split_cache_write split_output unpriced estimated_cost)

  def columns("session_hour_tools"),
    do:
      @session ++
        ~w(hour hooked tool skill calls failures result_calls result_bytes size_calls size_bytes exec_calls)

  def columns("session_hour_decisions"),
    do:
      @session ++
        ~w(hour tool command decisions by_user automatic rejected_by_user rejected_by_rule)

  def columns("session_hour_prompts"),
    do: @session ++ ~w(hour tool command decision wait)

  def columns("session_turns"),
    do:
      @session ++
        ~w(interactive started_at ended_at next_at human_end short origin permission_mode command_name command_source own_length paste_ratio paste_estimated structure ack agent_prompts end_status ended_with_question approvals rejections plan_approvals plan_rejections interrupts permission_waits crons previous_status after_question after_rejection after_plan after_crons gap agent_started first_action last_action answer_at idle_prompt)

  def columns("session_spans"), do: @session ++ ~w(started_at ended_at)

  def columns("session_savings"), do: @session ++ ~w(hour rule label usd entries)

  # The session columns of a row of session `s`, with the own facts `f`.
  defp session_select(s) do
    "#{s}.session_id, coalesce(f.root, #{s}.session_id) AS root, f.agent, " <>
      "coalesce(f.otel_team, f.team) AS team, coalesce(f.otel_person, f.person) AS person"
  end

  # The facts `f` of the sessions in `ids`, and `r` of their main sessions.
  defp facts(ids) do
    """
    f AS (#{SessionFacts.merged_sql(ids)}),
    r AS (#{SessionFacts.merged_sql("SELECT unnest(ARRAY(SELECT coalesce(root, session_id) FROM f))")})
    """
  end

  defp facts_join(s),
    do:
      "LEFT JOIN f ON f.session_id = #{s}.session_id LEFT JOIN r ON r.session_id = coalesce(f.root, #{s}.session_id)"

  # The rows of `kinds`, of every kind with `:all`, or of every kind that
  # is not a signal (`Geared.Activity.Event.signals/0`).
  defp events(filter, kinds \\ nil) do
    kinds =
      case kinds do
        nil -> "kind NOT IN (#{quote_list(Geared.Activity.Event.signals())})"
        :all -> "kind IS NOT NULL"
        kinds -> "kind IN (#{quote_list(kinds)})"
      end

    """
    e AS MATERIALIZED (
      SELECT id, session_id, time, kind, data, attributes, agent FROM events
      WHERE #{kinds} AND session_id IS NOT NULL AND (#{filter})
    )
    """
  end

  # The events `e` with the cost of each request by the cost rule, as `ec`.
  defp priced_events do
    """
    pr AS (#{Prices.sql()}),
    ec AS (
      SELECT e.*, #{Prices.cost_sql("e", "pr")} AS cost, #{Prices.estimated_sql("e", "pr")} AS estimated
      FROM e #{Prices.join_sql("e", "pr")}
    )
    """
  end

  @doc """
  The SQL that builds the rows of `table` from the raw rows that match
  `filter`, a condition on `time` and `session_id` of events and metric
  points. The rows come in the order of `columns/1`.
  """
  def build("session_hours", filter) do
    sums = event_sums()
    points = point_sums()

    """
    WITH #{events(filter)},
    #{priced_events()},
    p AS MATERIALIZED (
      SELECT session_id, time, measure, value, temporality FROM metric_points
      WHERE measure IS NOT NULL AND session_id IS NOT NULL AND (#{filter})
    ),
    ge AS (
      SELECT session_id, date_trunc('hour', time) AS hour,
        #{Enum.map_join(sums, ",\n    ", fn {c, sql, _} -> "#{sql} AS #{c}" end)}
      FROM ec GROUP BY 1, 2
    ),
    gp AS (
      SELECT session_id, date_trunc('hour', time) AS hour,
        #{Enum.map_join(points, ",\n    ", fn {c, sql, _} -> "#{sql} AS #{c}" end)}
      FROM p GROUP BY 1, 2
    ),
    g AS (SELECT * FROM ge FULL JOIN gp USING (session_id, hour)),
    #{facts("SELECT session_id FROM g")}
    SELECT #{session_select("g")}, g.hour,
      coalesce(r.acted, false) OR NOT coalesce(r.headless, false),
      coalesce(r.committed, false), coalesce(r.delivered, false),
      #{Enum.map_join(sums ++ points, ", ", fn
      {c, _, nil} -> "g.#{c}"
      {c, _, d} -> "coalesce(g.#{c}, #{d})"
    end)}
    FROM g #{facts_join("g")}
    """
  end

  # The split of the cost by token type shares out the cost of each request
  # by the list prices of its model at its time: an estimate splits exactly,
  # a reported cost in the shares of the list prices. A model without a
  # price keeps its reported cost as `unpriced`.
  def build("session_hour_models", filter) do
    parts = ~w(input cache_read cache_write output)
    tokens = ~w(input_tokens output_tokens cache_read_tokens cache_creation_tokens)
    estimates = Prices.parts_sql("e", "pr")

    """
    WITH #{events(filter, ["request"])},
    #{facts("SELECT DISTINCT session_id FROM e")},
    pr AS (#{Prices.sql()}),
    x AS (
      SELECT #{session_select("e")}, date_trunc('hour', e.time) AS hour, e.data->>'model' AS model,
        CASE WHEN f.root IS NOT NULL THEN 'subagent' ELSE coalesce(e.data->>'thread', 'main') END AS thread,
        coalesce(e.data->>'agent_type', f.thread_type) AS agent_type,
        width_bucket(extract(epoch FROM e.time - f.first_at)::float8 / 3600, ARRAY[0, 1, 2, 4, 8]::float8[]) AS age,
        #{Prices.cost_sql("e", "pr")} AS cost, #{Prices.estimated_sql("e", "pr")} AS estimated,
        pr.model IS NOT NULL AS listed,
        #{Enum.map_join(tokens, ", ", &"(e.data->>'#{&1}')::bigint AS #{&1}")},
        #{Enum.map_join(parts, ", ", &"#{estimates[&1]} AS p_#{&1}")}
      FROM e #{facts_join("e")} #{Prices.join_sql("e", "pr")}
    ),
    y AS (SELECT x.*, #{Enum.map_join(parts, " + ", &"p_#{&1}")} AS estimate FROM x)
    SELECT session_id, root, agent, team, person, hour, model, thread, agent_type, age,
      count(*), count(cost), sum(cost),
      #{Enum.map_join(tokens, ", ", &"coalesce(sum(#{&1}), 0)")},
      #{Enum.map_join(parts, ", ", &"coalesce(sum(CASE WHEN listed AND estimate > 0 THEN p_#{&1} * cost / estimate END), 0)")},
      coalesce(sum(CASE WHEN NOT listed OR estimate <= 0 THEN cost END), 0),
      sum(cost) FILTER (WHERE estimated)
    FROM y
    GROUP BY session_id, root, agent, team, person, hour, model, thread, agent_type, age
    """
  end

  # A skill run (`skill`, from Claude Code `skill_activated`) is a row of the
  # tool `Skill` with 0 calls, so it marks the use of the skill without a
  # change of the call counts. The MCP rows of a Codex exec call have no
  # sizes, so they count in `exec_calls`, not in `size_calls`
  # (`Geared.Ingest.Hook`).
  def build("session_hour_tools", filter) do
    """
    WITH #{events(filter, ["tool_result", "tool_size", "skill"])},
    #{facts("SELECT DISTINCT session_id FROM e")}
    SELECT #{session_select("e")}, date_trunc('hour', e.time) AS hour,
      coalesce(f.hooked, false), CASE WHEN kind = 'skill' THEN 'Skill' ELSE e.data->>'tool' END AS tool,
      e.data->>'skill' AS skill,
      count(*) FILTER (WHERE kind = 'tool_result'),
      count(*) FILTER (WHERE kind = 'tool_result' AND (e.data->>'success')::boolean = false),
      count(*) FILTER (WHERE kind = 'tool_result' AND e.data->>'result_bytes' IS NOT NULL),
      coalesce(sum((e.data->>'result_bytes')::bigint) FILTER (WHERE kind = 'tool_result'), 0),
      count(*) FILTER (WHERE kind = 'tool_size' AND NOT e.data ? 'exec_call'),
      coalesce(sum((e.data->>'result_bytes')::bigint) FILTER (WHERE kind = 'tool_size'), 0),
      count(*) FILTER (WHERE kind = 'tool_size' AND e.data ? 'exec_call')
    FROM e #{facts_join("e")}
    GROUP BY 1, 2, 3, 4, 5, 6, 7, 8, 9
    """
  end

  # The command of a decision comes from the tool result with the same
  # call ID, at any time in the session. Each decision is an approval or a
  # reject, by a person or by a rule: a decision that a person did not make
  # (`decided_by` is not `user`) came from a rule.
  def build("session_hour_decisions", filter) do
    """
    WITH #{events(filter, ["tool_decision"])},
    #{facts("SELECT DISTINCT session_id FROM e")}
    SELECT #{session_select("e")}, date_trunc('hour', e.time) AS hour, e.data->>'tool' AS tool,
      coalesce(e.data->>'command', c.command) AS command,
      count(*),
      count(*) FILTER (WHERE e.data->>'decided_by' = 'user' AND e.data->>'decision' = 'accept'),
      count(*) FILTER (WHERE e.data->>'decided_by' IS DISTINCT FROM 'user' AND e.data->>'decision' = 'accept'),
      count(*) FILTER (WHERE e.data->>'decided_by' = 'user' AND e.data->>'decision' = 'reject'),
      count(*) FILTER (WHERE e.data->>'decided_by' IS DISTINCT FROM 'user' AND e.data->>'decision' = 'reject')
    FROM e #{facts_join("e")}
    LEFT JOIN LATERAL (
      SELECT max(t.data->>'command') AS command FROM events t
      WHERE t.kind = 'tool_result' AND t.session_id = e.session_id
        AND t.data->>'call_id' = e.data->>'call_id'
    ) c ON true
    GROUP BY 1, 2, 3, 4, 5, 6, 7, 8
    """
  end

  # One row for each permission prompt of `prompts/1`, in the hour of its
  # decision, or of its open when it has no decision.
  def build("session_hour_prompts", filter) do
    """
    WITH #{prompts(filter)},
    #{facts("SELECT DISTINCT session_id FROM p")}
    SELECT #{session_select("p")}, date_trunc('hour', p.time), p.tool, p.command, p.decision, p.wait
    FROM p #{facts_join("p")}
    """
  end

  # One row for each turn of a main session (`Geared.Analytics.Timing`),
  # from all its rows that match `filter`. The filter must take whole
  # sessions. A turn end and a prompt at the same time keep that order,
  # because older clients send hook times in whole seconds.
  #
  # A turn also has the facts of its human segments, without a threshold,
  # so `Timing.segments/1` can apply any threshold at read time:
  #
  # - `agent_started`: an agent started the prompt (`prompt_origin` `agent`,
  #   `cross_session` or `task`), or the turn before ended with a session
  #   cron. `Geared.Analytics.TurnClasses` reads it too.
  # - `first_action` and `last_action`: the first and the last human action
  #   of the turn. The human actions are the prompt when a person started
  #   it, the decisions by hand and the interrupts. NULL when the turn has
  #   none.
  # - `answer_at`: the human action that ends the wait after the turn: the
  #   next prompt when a person started it, or a session end after the turn
  #   end, whichever comes first. NULL when there is none.
  # - `idle_prompt`: a Claude Code `idle_prompt` notification came after the
  #   turn end, so the person did not type for about 60 s. NULL for a
  #   session that is not Claude Code with hooks.
  # - `human_end`: the last time that the turn can give human time at the
  #   largest threshold of `Timing.band/0`. Pages select the turns of a
  #   window with it.
  #
  # A turn also has the features that `Geared.Analytics.TurnClasses` reads.
  # A feature is NULL when the rows do not say, never a default:
  #
  # - The prompt: the fixed values of the hook prompt of the turn. When the
  #   human prompt is an OpenTelemetry prompt (Codex, older clients), a
  #   hook prompt less than 2 s before it belongs to it, because hook times
  #   are whole seconds. The slash command comes from the OpenTelemetry
  #   prompt with the same prompt ID.
  # - Inside the turn: decisions by hand (`ExitPlanMode` is a plan
  #   decision), interrupts, permission waits and prompts that an agent
  #   started. Signal rows are in the turn of their time, but they do not
  #   move its end. An interrupt row sorts before a prompt of the same
  #   second, as a turn end does.
  # - An explicit Claude interrupt takes precedence over tool cancellations.
  #   System and session stops do not count as human activity. StopFailure
  #   ends a failed turn even when an API error also appears in telemetry.
  # - The end: `interrupted` after an interrupt signal, a Cursor `aborted`
  #   status or a tool failure by interrupt, else `completed` after a turn
  #   end with no running task. Claude Code runs no Stop hook after an
  #   interrupt, so a Claude Code turn with no turn end at all, no API
  #   error and a next prompt is interrupted, but only in a session that
  #   has a turn end, so the Stop hook runs. Else NULL. The question flag
  #   and the crons come from the last turn end or response of the turn.
  # - The turn before: its end, question flag, rejections, plan exit and
  #   crons, and the gap in seconds from its end to this prompt.
  def build("session_turns", filter) do
    by_hand = "kind = 'tool_decision' AND data->>'decided_by' = 'user'"
    plan = "data->>'tool' = 'ExitPlanMode'"
    other = "data->>'tool' IS DISTINCT FROM 'ExitPlanMode'"
    human_origin = "coalesce(data->>'prompt_origin', 'human') = 'human'"

    reach = "interval '#{Enum.max(Geared.Analytics.Timing.band())} seconds'"

    """
    WITH #{events(filter, :all)},
    #{facts("SELECT DISTINCT session_id FROM e")},
    h AS (
      SELECT session_id, time, kind, data,
        kind IN (#{quote_list(Geared.Activity.Event.signals())}) AS signal,
        (data->>'prompt_length')::int < #{Geared.Analytics.Timing.short_threshold()} AS short,
        kind = 'turn_end' AND coalesce((data->>'background_tasks')::int, 0) = 0 AS stop,
        CASE
          WHEN bool_or(kind = 'turn_start' AND data->>'prompt_id' IS NOT NULL) OVER w
            THEN kind = 'turn_start' AND #{human_origin}
          WHEN bool_or(kind = 'prompt') OVER w THEN kind = 'prompt'
          ELSE kind = 'turn_start'
        END AS human,
        bool_or(kind = 'turn_end') OVER w AS stop_hook,
        (kind = 'tool_decision' AND data->>'decided_by' = 'user')
          OR (kind = 'interrupt' AND coalesce(data->>'source', 'user') = 'user')
          OR (kind = 'turn_end' AND data->>'status' = 'aborted') AS act
      FROM e
      WINDOW w AS (PARTITION BY session_id)
    ),
    n AS (
      SELECT *,
        count(*) FILTER (WHERE human) OVER (o ROWS UNBOUNDED PRECEDING) AS cycle
      FROM h
      WINDOW o AS (PARTITION BY session_id ORDER BY time, stop DESC, kind = 'interrupt' DESC, human DESC)
    ),
    c AS (
      SELECT session_id, cycle, min(time) FILTER (WHERE human) AS prompt,
        min(time) FILTER (WHERE stop) AS stop, max(time) FILTER (WHERE NOT signal) AS last,
        bool_or(human AND short) AS short,
        (array_agg(data ORDER BY time) FILTER (WHERE human))[1] AS p,
        count(*) FILTER (WHERE kind = 'turn_start' AND NOT human AND NOT #{human_origin}) AS agent_prompts,
        bool_or(stop AND coalesce(data->>'status', 'completed') = 'completed') AS completed,
        bool_or(kind = 'turn_end') AS ended,
        bool_or(kind = 'api_error') AS failed,
        bool_or(kind = 'turn_end' AND data->>'status' = 'failed') AS terminal_failure,
        bool_or(kind = 'interrupt') AS explicit_interrupt,
        bool_or(kind = 'interrupt' AND data->>'source' IN ('system','session')) AS external_interrupt,
        min(time) FILTER (WHERE kind = 'tool_failure' AND data->>'is_interrupt' = 'true') AS tool_interrupt,
        bool_or(stop_hook) AS stop_hook,
        (array_agg((data->>'ended_with_question')::boolean ORDER BY time DESC)
          FILTER (WHERE kind IN ('turn_end', 'agent_response') AND data ? 'ended_with_question'))[1] AS question,
        (array_agg((data->>'session_crons')::int ORDER BY time DESC)
          FILTER (WHERE kind = 'turn_end' AND data ? 'session_crons'))[1] AS crons,
        count(*) FILTER (WHERE #{by_hand} AND data->>'decision' = 'accept' AND #{other}) AS approvals,
        count(*) FILTER (WHERE #{by_hand} AND data->>'decision' = 'reject' AND #{other}) AS rejections,
        count(*) FILTER (WHERE #{by_hand} AND data->>'decision' = 'accept' AND #{plan}) AS plan_approvals,
        count(*) FILTER (WHERE #{by_hand} AND data->>'decision' = 'reject' AND #{plan}) AS plan_rejections,
        bool_or(kind = 'interrupt' OR (kind = 'turn_end' AND data->>'status' = 'aborted')) AS interrupted,
        min(time) FILTER (WHERE act) AS act_first, max(time) FILTER (WHERE act) AS act_last,
        min(time) FILTER (WHERE kind = 'session_end') AS closed,
        max(time) FILTER (WHERE kind = 'notification' AND data->>'notification_type' = 'idle_prompt') AS idle,
        count(*) FILTER (WHERE kind = 'permission_request'
          OR (kind = 'notification' AND data->>'notification_type' = 'ToolPermission')) AS permission_waits,
        bool_or(kind = 'permission_mode' AND data->>'trigger' = 'exit_plan_mode') AS plan_exit
      FROM n GROUP BY session_id, cycle
    ),
    hp AS MATERIALIZED (
      SELECT session_id,
        CASE WHEN NOT human AND next_prompt - time < interval '2 seconds'
          THEN cycle + 1 ELSE cycle END AS cycle,
        (array_agg(data ORDER BY time))[1] AS d
      FROM (
        SELECT session_id, cycle, human, time, data, kind,
          min(time) FILTER (WHERE human) OVER (PARTITION BY session_id ORDER BY cycle
            GROUPS BETWEEN 1 FOLLOWING AND 1 FOLLOWING) AS next_prompt
        FROM n WHERE human OR kind = 'turn_start'
      ) starts
      WHERE kind = 'turn_start' AND #{human_origin}
      GROUP BY 1, 2
    ),
    k AS (
      SELECT session_id, data->>'prompt_id' AS prompt_id, max(data->>'command_name') AS command_name,
        max(data->>'command_source') AS command_source
      FROM e WHERE kind = 'prompt' AND data->>'prompt_id' IS NOT NULL AND data->>'command_source' IS NOT NULL
      GROUP BY 1, 2
    ),
    t AS (
      SELECT c.*, hp.d, coalesce(c.stop, c.last) AS finish,
        CASE WHEN NOT c.explicit_interrupt THEN c.tool_interrupt END AS fallback_act,
        CASE WHEN c.external_interrupt THEN 0 WHEN c.interrupted OR c.tool_interrupt IS NOT NULL THEN 1 ELSE 0 END AS interrupts,
        lead(c.prompt) OVER (PARTITION BY c.session_id ORDER BY c.cycle) AS next
      FROM c LEFT JOIN hp ON hp.session_id = c.session_id AND hp.cycle = c.cycle
      WHERE c.cycle > 0
    ),
    u AS (
      SELECT t.*,
        CASE
          WHEN t.terminal_failure THEN 'failed'
          WHEN t.external_interrupt THEN 'stopped'
          WHEN t.interrupts > 0 THEN 'interrupted'
          WHEN t.completed THEN 'completed'
          WHEN f.agent = 'claude_code' AND t.stop_hook AND NOT t.ended AND NOT t.failed
            AND t.next IS NOT NULL THEN 'interrupted'
        END AS status
      FROM t LEFT JOIN f ON f.session_id = t.session_id
    ),
    v AS (
      SELECT u.*,
        coalesce(u.p->>'prompt_origin' IN ('agent', 'cross_session', 'task'), false)
          OR coalesce(lag(u.crons > 0) OVER s, false) AS agent_started
      FROM u WINDOW s AS (PARTITION BY u.session_id ORDER BY u.cycle)
    ),
    a AS (
      SELECT v.*,
        CASE WHEN v.agent_started THEN least(v.act_first, v.fallback_act) ELSE v.prompt END AS first_action,
        greatest(CASE WHEN NOT v.agent_started THEN v.prompt END, v.act_last, v.fallback_act) AS last_action,
        least(CASE WHEN NOT lead(v.agent_started) OVER s THEN v.next END,
          CASE WHEN v.closed >= v.finish THEN v.closed END) AS answer
      FROM v WINDOW s AS (PARTITION BY v.session_id ORDER BY v.cycle)
    )
    SELECT #{session_select("u")}, coalesce(f.acted, false) OR NOT coalesce(f.headless, false),
      u.prompt, u.finish, u.next,
      CASE WHEN u.answer - u.finish <= #{reach} THEN u.answer ELSE u.finish END,
      coalesce(u.short, false),
      u.p->>'prompt_origin', u.d->>'permission_mode',
      coalesce(u.p->>'command_name', k.command_name), coalesce(u.p->>'command_source', k.command_source),
      u.d->>'own_length', u.d->>'paste_ratio', (u.d->>'paste_estimated')::boolean,
      CASE WHEN jsonb_typeof(u.d->'structure') = 'array'
        THEN ARRAY(SELECT jsonb_array_elements_text(u.d->'structure')) END,
      u.d->>'ack', u.agent_prompts, u.status, u.question,
      u.approvals, u.rejections, u.plan_approvals, u.plan_rejections, u.interrupts, u.permission_waits, u.crons,
      lag(u.status) OVER s, lag(u.question) OVER s,
      lag(u.rejections + u.plan_rejections > 0) OVER s,
      lag(u.plan_exit OR u.plan_approvals > 0) OVER s,
      lag(u.crons > 0) OVER s,
      extract(epoch FROM u.prompt - lag(u.finish) OVER s)::float8,
      u.agent_started, u.first_action, u.last_action, u.answer,
      CASE WHEN f.agent = 'claude_code' AND u.stop_hook THEN coalesce(u.idle >= u.finish, false) END
    FROM a u #{facts_join("u")}
    LEFT JOIN k ON k.session_id = u.session_id AND k.prompt_id = coalesce(u.d->>'prompt_id', u.p->>'prompt_id')
    WHERE f.root IS NULL
    WINDOW s AS (PARTITION BY u.session_id ORDER BY u.cycle)
    """
  end

  # The human segments of each interactive main session at the default
  # threshold (`Geared.Analytics.Timing.segments/1`), merged: the engaged
  # spans.
  def build("session_spans", filter) do
    cols = Enum.join(columns("session_turns"), ", ")
    spans("SELECT * FROM (#{build("session_turns", filter)}) t(#{cols})")
  end

  defp spans(turns) do
    """
    SELECT session_id, root, agent, team, person, min(s), max(f) FROM (
      SELECT *, count(*) FILTER (WHERE prev IS NULL OR s > prev)
        OVER (PARTITION BY session_id ORDER BY s, f ROWS UNBOUNDED PRECEDING) AS grp
      FROM (
        SELECT *, max(f) OVER (PARTITION BY session_id ORDER BY s, f
          ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING) AS prev
        FROM (#{Geared.Analytics.Timing.segments(turns)}) x
      ) p
    ) g
    GROUP BY session_id, root, agent, team, person, grp
    """
  end

  # The day rows of the sessions in `$1` from their stored hour rows from
  # `$2`. A day row merges each column by the rule of its hour column. The
  # facts of the session are in the key, so the rows of hours with other
  # facts stay apart.
  @day_key ~w(interactive committed delivered)

  @doc """
  SQL for the query `p` of the permission prompts in the raw rows that
  match `filter` (`Geared.Analytics.Permissions`), to follow a `WITH`:
  one row for each decision by hand, and for each prompt that opened and
  got no decision, with `session_id`, `time`, `tool`, `command`,
  `decision` (NULL without a decision) and `wait` in seconds.

  The hook `PermissionRequest` gives the time when a prompt opens. Today
  it sends no call ID, so the open of a decision by hand is the latest
  open of the same session and tool before it, when no other decision by
  hand of that tool came between them. `wait` is NULL when the decision
  has no open. An open without a decision by hand before the next open of
  its tool is a row with no decision and no wait. The lookups read the
  raw rows of the whole session, so a window edge does not cut a pair.
  """
  def prompts(filter) do
    same = fn a, b ->
      "#{a}.session_id = #{b}.session_id AND #{a}.data->>'tool' IS NOT DISTINCT FROM #{b}.data->>'tool'"
    end

    by_hand = fn a -> "#{a}.kind = 'tool_decision' AND #{a}.data->>'decided_by' = 'user'" end

    """
    #{events(filter, ["tool_decision", "permission_request"])},
    p AS (
      SELECT e.session_id, e.time, e.data->>'tool' AS tool,
        coalesce(e.data->>'command', c.command) AS command, e.data->>'decision' AS decision,
        extract(epoch FROM e.time - o.time)::float8 AS wait
      FROM e
      LEFT JOIN LATERAL (
        SELECT max(t.data->>'command') AS command FROM events t
        WHERE t.kind = 'tool_result' AND t.session_id = e.session_id
          AND t.data->>'call_id' = e.data->>'call_id'
      ) c ON true
      LEFT JOIN LATERAL (
        SELECT r.time FROM events r
        WHERE r.kind = 'permission_request' AND #{same.("r", "e")} AND r.time <= e.time
        ORDER BY r.time DESC LIMIT 1
      ) o ON NOT EXISTS (
        SELECT 1 FROM events d
        WHERE #{by_hand.("d")} AND #{same.("d", "e")} AND d.time >= o.time AND (d.time, d.id) < (e.time, e.id)
      )
      WHERE #{by_hand.("e")}
      UNION ALL
      SELECT e.session_id, e.time, e.data->>'tool', NULL, NULL, NULL FROM e
      WHERE e.kind = 'permission_request' AND NOT EXISTS (
        SELECT 1 FROM events d
        WHERE #{by_hand.("d")} AND #{same.("d", "e")} AND d.time >= e.time
          AND NOT EXISTS (
            SELECT 1 FROM events n
            WHERE n.kind = 'permission_request' AND #{same.("n", "e")} AND n.time > e.time AND n.time <= d.time
          )
      )
    )
    """
  end

  defp days_sql do
    values =
      Enum.map_join(hour_values(), ", ", fn
        c when c in @day_key -> c
        "first" -> "min(first)"
        c when c in ~w(last project) -> "max(#{c})"
        c -> "sum(#{c})"
      end)

    keys = Enum.join(@session ++ @day_key, ", ")

    """
    SELECT #{Enum.join(@session, ", ")}, hour::date, #{values}
    FROM session_hours WHERE session_id = ANY($1) AND hour >= $2 AND hour < coalesce($3::timestamp, 'infinity')
    GROUP BY #{keys}, hour::date
    """
  end

  ## Refresh

  @doc """
  Builds the rows of these sessions again in every table, with the subagent
  threads of these sessions, from their raw rows. Rows older than the
  retention limit stay as they are, because their raw rows are gone.
  """
  def refresh([]), do: :ok

  def refresh(session_ids) do
    Repo.transaction(
      fn ->
        refresh_batch(Enum.map(session_ids, &[&1, nil, nil]))
      end,
      timeout: :infinity
    )

    :ok
  end

  defp refresh_batch([]), do: :ok

  defp refresh_batch(rows) do
    days = Geared.Retention.raw_days()
    limit = retention_limit(days)
    # An ordinary append does not change the facts on child rows.
    full = for [id, nil, _] <- rows, do: id

    ids = with_children(full)

    full_ids = MapSet.new(ids)

    updates =
      for [id, %NaiveDateTime{} = at, kinds] <- rows,
          not MapSet.member?(full_ids, id),
          do: {id, DateTime.from_naive!(at, "Etc/UTC"), kinds}

    # An older result can still supply a command to a retained decision.
    retained = Enum.reject(updates, fn {_, hour, _} -> DateTime.before?(hour, limit) end)

    if ids != [] do
      refresh_hours(ids, limit, nil)
      refresh_days(ids, floor_day(limit), nil)
      if days, do: refresh_retained_owners(ids)
    end

    for {hour, sessions} <- Enum.group_by(retained, &elem(&1, 1), &elem(&1, 0)) do
      refresh_hours(sessions, hour, DateTime.add(hour, 1, :hour))
    end

    for {day, sessions} <- Enum.group_by(retained, &floor_day(elem(&1, 1)), &elem(&1, 0)) do
      refresh_days(Enum.uniq(sessions), day, DateTime.add(day, 1, :day))
    end

    affected = fn kinds ->
      changed = for {id, _, events} <- updates, Enum.any?(events, &(&1 in kinds)), do: id
      ids ++ Enum.uniq(changed)
    end

    turn_hours =
      for {id, hour, events} <- updates, Enum.any?(events, &(&1 != "skill_list")), reduce: %{} do
        acc -> Map.update(acc, id, hour, &min_time(&1, hour))
      end

    refresh_permissions(affected.(~w(tool_result tool_decision permission_request)), limit)
    # Expiry can change the prompt and stop evidence for the entire retained history.
    boundaries = if days, do: %{}, else: checkpoints(turn_hours)
    refresh_turns(ids ++ Map.keys(turn_hours), boundaries, limit)
    refresh_savings(affected.(~w(request tool_result tool_size skill_list)), limit)

    Repo.query!(
      "UPDATE rollup_state SET refreshed_at = clock_timestamp() AT TIME ZONE 'UTC' WHERE id = 1"
    )
  end

  defp with_children([]), do: []

  defp with_children(ids) do
    Repo.query!(
      "SELECT DISTINCT unnest($1::text[]) UNION SELECT session_id FROM session_facts WHERE root = ANY($1)",
      [ids]
    ).rows
    |> List.flatten()
  end

  defp refresh_hours(ids, since, until) do
    refresh_signals(ids, since, until)
    params = [ids, since, until]
    filter = "session_id = ANY($1) AND time >= $2 AND time < coalesce($3::timestamp, 'infinity')"

    for table <- ~w(session_hours session_hour_models session_hour_tools) do
      Repo.query!(
        "DELETE FROM #{table} WHERE session_id = ANY($1) AND hour >= $2 AND hour < coalesce($3::timestamp, 'infinity')",
        params
      )

      insert(table, filter, params)
    end
  end

  # Always merge the complete day, including any hours before the retention limit.
  defp refresh_days(ids, since, until) do
    Repo.query!(
      "DELETE FROM session_days WHERE session_id = ANY($1) AND day >= $2 AND day < coalesce($3::date, 'infinity')",
      [ids, DateTime.to_date(since), until && DateTime.to_date(until)]
    )

    Repo.query!(
      "INSERT INTO session_days (#{Enum.join(columns("session_days"), ", ")}) #{days_sql()}",
      [ids, since, until]
    )
  end

  # Retention keeps the summaries but removes their raw rows. A later
  # change of owner must also move those older rows to the new owner.
  defp refresh_retained_owners(ids) do
    for table <- @hour_tables ++ ~w(session_days session_turns session_spans session_savings) do
      Repo.query!(
        """
        WITH f AS (#{SessionFacts.merged_sql("SELECT unnest($1::text[])")})
        UPDATE #{table} s SET person = coalesce(f.otel_person, f.person), team = coalesce(f.otel_team, f.team)
        FROM f WHERE f.session_id = s.session_id AND (s.person, s.team) IS DISTINCT FROM
          (coalesce(f.otel_person, f.person), coalesce(f.otel_team, f.team))
        """,
        [ids]
      )
    end
  end

  defp refresh_signals(ids, since, until) do
    Alerts.refresh(ids, since, until)
    Health.refresh(ids, since, until)
  end

  # A late result can supply a command to an earlier decision. A decision
  # can close an earlier prompt. Turns and savings also cross hour boundaries.
  defp refresh_permissions([], _limit), do: :ok

  defp refresh_permissions(ids, limit) do
    filter = "session_id = ANY($1) AND time >= $2"

    for table <- ~w(session_hour_decisions session_hour_prompts) do
      Repo.query!("DELETE FROM #{table} WHERE session_id = ANY($1) AND hour >= $2", [ids, limit])
      insert(table, filter, [ids, limit])
    end
  end

  # A late event can change the last turn before its hour. Read two more
  # turns for the previous status and cron state. Only resume when the
  # suffix has the same prompt and stop rules as the complete session.
  # Separate prompt records can attach commands to any earlier turn.
  defp checkpoints(hours) when map_size(hours) == 0, do: %{}

  defp checkpoints(hours) do
    {ids, times} = Enum.unzip(hours)

    Repo.query!(
      """
      SELECT q.id, min(t.started_at), max(t.started_at)
      FROM unnest($1::text[], $2::timestamp[]) q(id, dirty)
      CROSS JOIN LATERAL (
        SELECT DISTINCT started_at FROM session_turns
        WHERE session_id = q.id AND started_at < q.dirty
        ORDER BY started_at DESC LIMIT 3
      ) t
      WHERE NOT EXISTS (SELECT FROM events WHERE session_id = q.id AND kind = 'prompt')
      GROUP BY q.id, q.dirty
      HAVING count(*) = 3
        AND EXISTS (SELECT FROM events WHERE session_id = q.id AND kind = 'turn_end'
          AND time >= min(t.started_at) AND time < q.dirty)
        AND (EXISTS (SELECT FROM events WHERE session_id = q.id AND kind = 'turn_start'
          AND data->>'prompt_id' IS NOT NULL AND time >= min(t.started_at) AND time < q.dirty)
          OR NOT EXISTS (SELECT FROM events WHERE session_id = q.id AND kind = 'turn_start'
            AND data->>'prompt_id' IS NOT NULL))
      """,
      [ids, times]
    ).rows
    |> Map.new(fn [id, first, changed] -> {id, {first, changed}} end)
  end

  defp refresh_turns([], _, _), do: :ok

  defp refresh_turns(ids, checkpoints, limit) do
    cols = Enum.join(columns("session_turns"), ", ")
    filter = "session_id = ANY($1) AND time >= $2"

    for {{first, changed}, batch} <- Enum.group_by(ids, &Map.get(checkpoints, &1, {limit, limit})) do
      Repo.query!("DELETE FROM session_turns WHERE session_id = ANY($1) AND started_at >= $2", [
        batch,
        changed
      ])

      Repo.query!(
        """
        INSERT INTO session_turns (#{cols})
        SELECT * FROM (#{build("session_turns", filter)}) t(#{cols}) WHERE started_at >= $3
        """,
        [batch, first, changed],
        timeout: :infinity
      )
    end

    refresh_spans(ids, limit)
  end

  defp refresh_spans(ids, limit) do
    # The limit cuts the spans: the stored part before it stays, and
    # the part from it comes again from the raw rows, so a span over
    # the limit does not overlap its new part.
    Repo.query!(
      "UPDATE session_spans SET ended_at = $2 WHERE session_id = ANY($1) AND started_at < $2 AND ended_at > $2",
      [ids, limit]
    )

    Repo.query!("DELETE FROM session_spans WHERE session_id = ANY($1) AND started_at >= $2", [
      ids,
      limit
    ])

    cols = columns("session_spans")

    Repo.query!(
      """
      INSERT INTO session_spans (#{Enum.join(cols, ", ")})
      SELECT #{Enum.join(@session, ", ")}, greatest(started_at, $2), ended_at
      FROM (#{spans("SELECT * FROM session_turns WHERE session_id = ANY($1) AND started_at >= $2")}) b(#{Enum.join(cols, ", ")})
      WHERE ended_at > $2
      """,
      [ids, limit],
      timeout: :infinity
    )
  end

  defp refresh_savings([], _limit), do: :ok

  defp refresh_savings(ids, limit) do
    Repo.query!("DELETE FROM session_savings WHERE session_id = ANY($1) AND hour >= $2", [
      ids,
      limit
    ])

    insert_savings(Savings.rows(ids, limit))
  end

  defp insert(table, filter, params) do
    Repo.query!(
      "INSERT INTO #{table} (#{Enum.join(columns(table), ", ")}) #{build(table, filter)}",
      params,
      timeout: :infinity
    )
  end

  defp insert_savings(rows) do
    rows
    |> Enum.chunk_every(2000)
    |> Enum.each(&Repo.insert_all("session_savings", &1))
  end

  @doc """
  The hour from which raw rows are complete: the retention limit, rounded
  up to an hour.
  """
  def retention_limit, do: retention_limit(Geared.Retention.raw_days())

  defp retention_limit(days) do
    case days do
      nil ->
        ~U[1970-01-01 00:00:00.000000Z]

      days ->
        DateTime.utc_now() |> DateTime.add(-days * 86_400) |> ceil_hour()
    end
  end

  @doc """
  Refresh the oldest queued sessions. The two deletes see the same snapshot.
  An insert that commits later stays for the next batch.
  """
  def run(limit \\ 16) when is_integer(limit) and limit > 0 do
    locked(fn ->
      # Older workers compact several hours into one dirty_since value. Treat
      # their remaining entries as full refreshes during a rolling upgrade.
      %{rows: rows} =
        Repo.query!(
          """
          WITH pending AS (
            SELECT session_id, min(id) AS first_id,
              CASE WHEN bool_and(dirty_since IS NOT NULL) THEN min(dirty_since) END AS since
            FROM rollup_queue GROUP BY session_id
          ), batch AS (
            SELECT session_id FROM (
              SELECT session_id, first_id FROM pending
              UNION ALL
              (SELECT c.session_id, c.id FROM rollup_changes c
               WHERE NOT EXISTS (SELECT FROM rollup_changes earlier
                 WHERE earlier.session_id = c.session_id AND earlier.id < c.id)
               ORDER BY c.id LIMIT $1)
            ) q GROUP BY session_id ORDER BY min(first_id) LIMIT $1
          ), compact AS (
            UPDATE rollup_queue q SET dirty_since = p.since FROM pending p
            WHERE q.id = p.first_id AND q.dirty_since IS DISTINCT FROM p.since
              AND q.session_id NOT IN (SELECT session_id FROM batch)
          ), full_rows AS (
            DELETE FROM rollup_queue q USING pending p
            WHERE q.session_id = p.session_id
              AND (q.id <> p.first_id OR q.session_id IN (SELECT session_id FROM batch))
            RETURNING q.session_id
          ), changes AS (
            DELETE FROM rollup_changes WHERE session_id IN (SELECT session_id FROM batch)
            RETURNING session_id, hour, kinds
          )
          SELECT DISTINCT session_id, NULL::timestamp, NULL::text[] FROM full_rows JOIN batch USING (session_id)
          UNION ALL
          SELECT session_id, hour, coalesce(array_agg(DISTINCT kind) FILTER (WHERE kind IS NOT NULL), ARRAY[]::text[])
          FROM changes LEFT JOIN LATERAL unnest(kinds) kind ON true GROUP BY session_id, hour
          """,
          [limit]
        )

      refresh_batch(rows)
      rows |> Enum.uniq_by(&hd/1) |> length()
    end) || 0
  end

  @doc """
  Queue sessions with estimated or unpriced requests after a price change.
  Save the fingerprint in the same transaction. Pages use raw data for pending sessions.
  """
  def reprice do
    locked(fn ->
      fingerprint = Prices.fingerprint()

      case Repo.query!("SELECT prices FROM rollup_state WHERE id = 1").rows do
        [[^fingerprint]] ->
          0

        _ ->
          %{num_rows: count} =
            Repo.query!(
              """
              INSERT INTO rollup_queue (session_id)
              SELECT DISTINCT session_id FROM session_hours
              WHERE estimated_cost > 0 OR priced < requests
              """,
              [],
              timeout: :infinity
            )

          Repo.query!("UPDATE rollup_state SET prices = $1 WHERE id = 1", [fingerprint])
          count
      end
    end)
  end

  @version 2

  @doc """
  The version of the rollup definitions: the builders, the tool categories,
  the timing limits and the savings rules. Increase it in the change that
  changes the stored rows.
  """
  def version, do: @version

  def ready_for_reports? do
    Repo.query!("SELECT version, backfill_before FROM rollup_state WHERE id = 1").rows == [
      [@version, nil]
    ]
  end

  @doc """
  Upgrades the stored definitions once under the rollup lock. Returns true
  after an upgrade, false for a current or newer version, or nil if busy.
  """
  def upgrade do
    locked(fn ->
      %{rows: [[stored]]} = Repo.query!("SELECT version FROM rollup_state WHERE id = 1")

      if stored < @version do
        rebuild(stored, @version)
        Repo.query!("UPDATE rollup_state SET version = $1 WHERE id = 1", [@version])
        true
      else
        false
      end
    end)
  end

  # Stored turns retain the actions and waits even after raw events expire.
  defp rebuild(1, 2) do
    cols = Enum.join(columns("session_spans"), ", ")
    Repo.query!("DELETE FROM session_spans", [], timeout: :infinity)

    Repo.query!(
      "INSERT INTO session_spans (#{cols}) #{spans("SELECT * FROM session_turns")}",
      [],
      timeout: :infinity
    )
  end

  defp rebuild(_, _) do
    Repo.query!("""
    UPDATE rollup_state SET backfill_before = date_trunc('hour', now() AT TIME ZONE 'UTC') + interval '1 hour'
    WHERE id = 1 AND (EXISTS (SELECT 1 FROM events) OR EXISTS (SELECT 1 FROM metric_points))
    """)
  end

  # Runs `fun` in a transaction that holds the rollup lock, so only one
  # process writes rollup rows, also with more than one node. Returns nil
  # when another process holds the lock.
  defp locked(fun) do
    {:ok, result} =
      Repo.transaction(
        fn ->
          %{rows: [[locked]]} = Repo.query!("SELECT pg_try_advisory_xact_lock(4242001)")
          if locked, do: fun.()
        end,
        timeout: :infinity
      )

    result
  end

  # Old installs can have metric points without a row in session_facts.
  @signal_sessions """
  SELECT DISTINCT session_id FROM events WHERE session_id IS NOT NULL
  UNION SELECT DISTINCT session_id FROM metric_points WHERE session_id IS NOT NULL
  """

  @doc "Build the hourly signals once for installations that already have data."
  def initialize_signals do
    locked(fn ->
      if Repo.query!("SELECT signals_ready FROM rollup_state WHERE id = 1").rows == [[false]] do
        ids = Repo.query!(@signal_sessions, [], timeout: :infinity).rows |> List.flatten()
        refresh_signals(ids, retention_limit(), nil)
        Repo.query!("UPDATE rollup_state SET signals_ready = true WHERE id = 1")
      end
    end)
  end

  @doc "Record each affected UTC hour. Changes to session facts require a full refresh."
  def enqueue_inserted(rows, changed) do
    enqueue(changed)
    full = MapSet.new(changed)

    rows
    |> Enum.reject(&(is_nil(&1.session_id) or MapSet.member?(full, &1.session_id)))
    |> Enum.group_by(&{&1.session_id, floor_hour(&1.time)}, &Map.get(&1, :kind))
    |> Enum.map(fn {{id, hour}, kinds} ->
      %{session_id: id, hour: DateTime.to_naive(hour), kinds: Enum.uniq(kinds) -- [nil]}
    end)
    |> Enum.chunk_every(10000)
    |> Enum.each(&Repo.insert_all("rollup_changes", &1))
  end

  @doc "The last completed batch and whether any refresh is pending."
  def status do
    %{rows: [[at, pending]]} =
      Repo.query!("""
      SELECT refreshed_at, NOT signals_ready OR backfill_before IS NOT NULL OR EXISTS (SELECT FROM rollup_queue) OR EXISTS (SELECT FROM rollup_changes)
      FROM rollup_state WHERE id = 1
      """)

    %{refreshed_at: at && DateTime.from_naive!(at, "Etc/UTC"), pending?: pending}
  end

  @doc "Session IDs without usable signal summaries."
  def unbuilt_sessions do
    """
    SELECT session_id FROM rollup_queue WHERE dirty_since IS NULL
    UNION SELECT session_id FROM (#{@signal_sessions}) history WHERE EXISTS (
      SELECT FROM rollup_state WHERE id = 1 AND NOT signals_ready
    )
    """
  end

  @doc "Requests a full rebuild of the sessions and their threads."
  def enqueue([]), do: :ok

  def enqueue(session_ids) do
    Repo.query!("INSERT INTO rollup_queue (session_id) SELECT DISTINCT unnest($1::text[])", [
      Enum.uniq(session_ids)
    ])

    :ok
  end

  ## Backfill

  @doc "The time before which the backfill did not build the history yet, or nil when it is done."
  def backfill_before do
    case Repo.query!("SELECT backfill_before FROM rollup_state WHERE id = 1").rows do
      [[%NaiveDateTime{} = t]] -> DateTime.from_naive!(t, "Etc/UTC")
      [[%DateTime{} = t]] -> t
      _ -> nil
    end
  end

  def backfilled?, do: backfill_before() == nil

  @doc """
  Refreshes the sessions with a raw row in the day before
  `backfill_before`, and moves it one day back. Returns `:done` when no
  older row exists, `:busy` when another process holds the rollup lock,
  else `:more`.
  """
  def backfill(step \\ 86_400) do
    locked(fn -> backfill_day(step) end) || :busy
  end

  defp backfill_day(step) do
    case backfill_before() do
      nil ->
        :done

      before ->
        since = DateTime.add(before, -step)

        %{rows: rows} =
          Repo.query!(
            "SELECT session_id FROM events WHERE time >= $1 AND time < $2 AND session_id IS NOT NULL UNION SELECT session_id FROM metric_points WHERE time >= $1 AND time < $2 AND session_id IS NOT NULL",
            [since, before],
            timeout: :infinity
          )

        ids = Enum.map(rows, &hd/1)

        # Facts that rows of an older release wrote during the deploy lack
        # the newer columns.
        SessionFacts.refresh(ids)
        refresh(ids)

        %{rows: [[older]]} =
          Repo.query!(
            "SELECT EXISTS (SELECT 1 FROM events WHERE time < $1) OR EXISTS (SELECT 1 FROM metric_points WHERE time < $1)",
            [since]
          )

        next = if older, do: since
        Repo.query!("UPDATE rollup_state SET backfill_before = $1 WHERE id = 1", [next])
        if older, do: :more, else: :done
    end
  end

  ## Reading

  @doc """
  The hours `{h1, h2}` of a window that the stored rows cover: the whole
  hours inside it that the backfill built. The parts `[since, h1)` and
  `[h2, until)` come from raw rows.
  """
  def split(filters) do
    {h1, h2, _built, _d1, _d2} = bounds(filters)
    {h1, h2}
  end

  # `{h1, h2, built, d1, d2}`: the stored hours, the time from which the
  # backfill built the sessions (`since` when it is done), and the whole
  # UTC days `[d1, d2)` inside the stored hours.
  defp bounds(%{since: since, until: until}) do
    backfill = backfill_before()
    h1 = min_time(ceil_hour(since), until)
    h1 = if backfill, do: min_time(max_time(h1, backfill), until), else: h1
    h2 = max_time(floor_hour(until), h1)
    built = if backfill, do: min_time(max_time(backfill, since), until), else: since
    d1 = min_time(ceil_day(h1), h2)
    d2 = max_time(floor_day(h2), d1)
    {h1, h2, built, d1, d2}
  end

  defp max_time(a, b), do: Enum.max([a, b], DateTime)
  defp min_time(a, b), do: Enum.min([a, b], DateTime)

  def floor_hour(%DateTime{} = t), do: %{t | minute: 0, second: 0, microsecond: {0, 6}}

  def ceil_hour(%DateTime{} = t) do
    floor = floor_hour(t)
    if DateTime.compare(floor, t) == :eq, do: floor, else: DateTime.add(floor, 3600)
  end

  defp floor_day(%DateTime{} = t), do: %{floor_hour(t) | hour: 0}

  defp ceil_day(%DateTime{} = t) do
    floor = floor_day(t)
    if DateTime.compare(floor, t) == :eq, do: floor, else: DateTime.add(floor, 86_400)
  end

  @doc """
  Runs `sql` over the rows of `table` in the filters, which `sql` reads as
  `rows`. `$1` to `$7` are the window, the hours of `split/1` and the team,
  person and agent filters, `$8` is the time from which the backfill built
  the sessions, and `params` follow from `$9`. Returns maps
  with the column names as keys, or with `lists: true` in `opts` the rows
  as lists in the order of the columns, for a large result.

  The rows of `session_hours` have no `hour` column: the whole UTC days of
  the window come from `session_days`, which has about 4 times fewer rows.
  A query that needs the hour passes `hours: true` in `opts`.

  `also: [name: table]` in `opts` adds the rows of another table in the
  same filters as `name`, for example `also: [spans: "session_spans"]`.
  """
  def all(table, filters, sql, params \\ [], opts \\ []) do
    {h1, h2, built, d1, d2} = bounds(filters)

    {source, cols, days} =
      if table == "session_hours" and not Keyword.get(opts, :hours, false),
        do: {days_source(length(params) + 9), @session ++ hour_values(), [d1, d2]},
        else: {source(table), columns(table), []}

    access =
      "($5::text[] IS NULL OR lower(a.team) = ANY($5)) AND ($6::text IS NULL OR a.person = $6) AND ($7::text IS NULL OR a.agent = $7)"

    {blocked, exclude} =
      case filters do
        %{visible: [_], person: person} when is_binary(person) ->
          candidates = "SELECT DISTINCT session_id FROM src"
          conflicts = Query.conflicting_sessions_sql(candidates, "$6")

          {"blocked AS MATERIALIZED (#{conflicts}),",
           "AND a.session_id NOT IN (SELECT session_id FROM blocked)"}

        _ ->
          {"", ""}
      end

    # The parameters of the team names (`Geared.Analytics.Query.team_name_join/2`).
    n = length(params) + length(days) + 9

    also =
      for {name, t} <- Keyword.get(opts, :also, []),
          do: ", #{name} AS (#{named(source(t), columns(t), n)} WHERE #{access} #{exclude})"

    query = """
    WITH src AS (SELECT * FROM (#{source}) a WHERE #{access}),
    #{blocked}
    rows AS (
      #{named("SELECT * FROM src", cols, n)}
      WHERE ($1::timestamp, $2::timestamp, $3::timestamp, $4::timestamp, $8::timestamp) IS NOT NULL
        #{exclude}
    )
    #{also}
    #{sql}
    """

    Repo.query!(
      query,
      [
        filters.since,
        filters.until,
        h1,
        h2,
        Query.team_keys(filters),
        filters[:person],
        filters[:agent],
        built | params ++ days ++ Query.team_name_params(filters)
      ]
    )
    |> then(&if(Keyword.get(opts, :lists, false), do: &1.rows, else: maps(&1)))
  end

  # The rows of `source` with the columns `cols`, as `a`. The team is its
  # display name (`Geared.Analytics.Query.team_name_sql/1`), so the team
  # names that differ only in case group as one team.
  defp named(source, cols, n) do
    select =
      Enum.map_join(cols, ", ", fn
        "team" -> "#{Query.team_name_sql("a.team")} AS team"
        col -> "a.#{col}"
      end)

    "SELECT #{select} FROM (#{source}) a #{Query.team_name_join("a.team", n)}"
  end

  # The rows of a window in three parts: the whole UTC days from
  # `session_days`, the whole hours of the partial days at both ends from
  # `session_hours`, and the rest from the raw rows, as in `source/1`. The
  # invalidated sessions use raw rows. Parameters `d` and `d + 1` are
  # the start of the first whole day and the end of the last one. Without
  # a whole day both are `h2`, so the day part is empty.
  defp days_source(d) do
    cols = Enum.join(@session ++ hour_values(), ", ")
    hours = Enum.join(columns("session_hours"), ", ")

    """
    SELECT #{cols} FROM session_days s
    WHERE s.day >= $#{d}::timestamp::date AND s.day < $#{d + 1}::timestamp::date
      AND s.session_id NOT IN (#{invalidated()})
    UNION ALL
    SELECT #{cols} FROM session_hours s
    WHERE ((s.hour >= $3 AND s.hour < $#{d}::timestamp) OR (s.hour >= $#{d + 1}::timestamp AND s.hour < $4))
      AND s.session_id NOT IN (#{invalidated()})
    UNION ALL
    SELECT #{cols} FROM (#{build("session_hours", "(time >= $1 AND time < $3) OR (time >= $4 AND time < $2)")}) b(#{hours})
    UNION ALL
    SELECT #{cols} FROM (#{build("session_hours", "session_id = ANY(ARRAY(#{invalidated()})) AND time >= $3 AND time < $4")}) q(#{hours})
    """
  end

  # The stored rows of the whole hours, and the rows that the builder makes
  # from the raw rows of the edges and of invalidated sessions.
  defp source(table) when table in @hour_tables do
    cols = Enum.join(columns(table), ", ")

    """
    SELECT #{cols} FROM #{table} s
    WHERE s.hour >= $3 AND s.hour < $4
      AND s.session_id NOT IN (#{invalidated()})
    UNION ALL
    SELECT #{cols} FROM (#{build(table, "(time >= $1 AND time < $3) OR (time >= $4 AND time < $2)")}) b(#{cols})
    UNION ALL
    SELECT #{cols} FROM (#{build(table, "session_id = ANY(ARRAY(#{invalidated()})) AND time >= $3 AND time < $4")}) q(#{cols})
    """
  end

  # Turns of the sessions that the job did not build come from their raw
  # rows: invalidated sessions, and during the backfill, the sessions with
  # a row before `backfill_before` in the window.
  defp source("session_turns") do
    cols = Enum.join(columns("session_turns"), ", ")

    """
    SELECT #{cols} FROM session_turns s
    WHERE s.human_end >= $1 AND s.started_at < $2
      AND NOT EXISTS (SELECT 1 FROM (#{unbuilt()}) u WHERE u.session_id = s.session_id)
    UNION ALL
    SELECT #{cols} FROM (#{build("session_turns", "session_id = ANY(ARRAY(#{unbuilt()}))")}) b(#{cols})
    WHERE b.human_end >= $1 AND b.started_at < $2
    """
  end

  defp source("session_spans") do
    cols = Enum.join(columns("session_spans"), ", ")

    """
    SELECT #{cols} FROM session_spans s
    WHERE s.ended_at >= $1 AND s.started_at < $2
      AND NOT EXISTS (SELECT 1 FROM (#{unbuilt()}) u WHERE u.session_id = s.session_id)
    UNION ALL
    SELECT #{cols} FROM (#{build("session_spans", "session_id = ANY(ARRAY(#{unbuilt()}))")}) b(#{cols})
    WHERE b.ended_at >= $1 AND b.started_at < $2
    """
  end

  defp source("session_savings") do
    """
    SELECT #{Enum.join(columns("session_savings"), ", ")} FROM session_savings s
    WHERE ((s.hour >= $3 AND s.hour < $4) OR
           (s.hour >= date_trunc('hour', $1::timestamp) AND s.hour < $2 AND EXISTS (
             SELECT FROM session_hours h WHERE h.session_id = s.session_id AND h.hour = s.hour
               AND h.first >= $1 AND h.last < $2
           )))
      AND NOT EXISTS (SELECT 1 FROM (#{unbuilt()}) u WHERE u.session_id = s.session_id)
    """
  end

  @doc """
  The cost of each main session in `ids` at any time, with its subagent
  threads, as a map. A session without priced requests is not in the map.
  The sessions that the job did not build come from their raw rows.
  `column` is `cost`, or `estimated_cost` for the part of the cost that is
  an estimate.
  """
  def session_costs(ids, column \\ "cost")

  def session_costs([], _column), do: %{}

  def session_costs(ids, column) when column in ~w(cost estimated_cost) do
    raw =
      if backfilled?(),
        do: invalidated(),
        else: "SELECT unnest($1::text[])"

    Repo.query!(
      """
      WITH t AS (
        SELECT unnest($1::text[]) AS session_id
        UNION SELECT session_id FROM session_facts WHERE root = ANY($1)
      ), u AS (#{raw})
      SELECT root, sum(cost) FROM (
        SELECT root, #{column} AS cost FROM session_hours
        WHERE session_id IN (SELECT session_id FROM t) AND session_id NOT IN (SELECT session_id FROM u)
        UNION ALL
        SELECT root, #{column} AS cost FROM (#{build("session_hours", "session_id IN (SELECT session_id FROM t) AND session_id = ANY(ARRAY(SELECT session_id FROM u))")}) b(#{Enum.join(columns("session_hours"), ", ")})
      ) c
      WHERE root = ANY($1)
      GROUP BY root HAVING sum(cost) IS NOT NULL
      """,
      [ids]
    ).rows
    |> Map.new(fn [id, cost] -> {id, cost} end)
  end

  @doc """
  SQL for the sessions whose rows the job did not build: invalidated
  sessions, and during the backfill, the sessions with a raw row between
  `$1` and `$8`.
  """
  def unbuilt do
    "#{invalidated()} UNION SELECT session_id FROM events WHERE time >= $1 AND time < $8"
  end

  # The invalidated sessions and their subagent threads, whose rows carry facts
  # of the main session.
  defp invalidated do
    """
    SELECT session_id FROM rollup_queue WHERE dirty_since IS NULL
    UNION SELECT session_id FROM session_facts WHERE root IN (
      SELECT session_id FROM rollup_queue WHERE dirty_since IS NULL
    )
    """
  end

  # Postgres sums integers as numeric. A whole numeric becomes an integer.
  defp maps(%{columns: columns, rows: rows}) do
    keys = Enum.map(columns, &String.to_atom/1)
    Enum.map(rows, fn row -> keys |> Enum.zip(Enum.map(row, &number/1)) |> Map.new() end)
  end

  defp number(%Decimal{} = d) do
    if Decimal.integer?(d), do: Decimal.to_integer(d), else: Decimal.to_float(d)
  end

  defp number(v), do: v
end
