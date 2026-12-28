# Test the turn builder in isolation. The temporary table hides the local events table.
alias Geared.{Repo, Rollups}

true =
  Mix.env() == :test and String.starts_with?(System.fetch_env!("MIX_TEST_PARTITION"), "study")

true = Repo.config()[:database] == System.fetch_env!("DBNAME")

{:ok, :ok} =
  Repo.transact(
    fn ->
      Repo.query!("SET LOCAL work_mem = '64MB'")
      Repo.query!("CREATE TEMP TABLE events (LIKE public.events) ON COMMIT DROP")

      Repo.query!("""
      INSERT INTO events(id, session_id, time, kind, name, agent, source, attributes, data)
      SELECT i, 'study-long', timestamp '2026-11-23' + interval '1 second' * i,
        CASE i % 20 WHEN 1 THEN 'turn_start' WHEN 0 THEN 'turn_end' ELSE 'tool_size' END,
        'study', 'codex', 'hook', '{}'::jsonb, jsonb_build_object('prompt_origin','human','padding',repeat('x',200))
      FROM generate_series(1,120000) i
      """)

      Repo.query!("CREATE INDEX ON pg_temp.events (id)")
      Repo.query!("ANALYZE pg_temp.events")
      sql = Rollups.build("session_turns", "id <= $1")

      original =
        String.replace(sql, ~r/hp AS MATERIALIZED .*?k AS \(/s, """
        hp AS MATERIALIZED (
          SELECT n.session_id,
            CASE WHEN NOT n.human AND c.prompt - n.time < interval '2 seconds' THEN c.cycle ELSE n.cycle END AS cycle,
            (array_agg(n.data ORDER BY n.time))[1] AS d
          FROM n LEFT JOIN c ON c.session_id = n.session_id AND c.cycle = n.cycle + 1
          WHERE n.kind = 'turn_start' AND coalesce(data->>'prompt_origin', 'human') = 'human'
          GROUP BY 1, 2
        ),
        k AS (
        """)

      true = original != sql
      columns = Enum.join(Rollups.columns("session_turns"), ", ")

      Repo.query!(
        "CREATE TEMP TABLE session_turns (LIKE public.session_turns INCLUDING INDEXES) ON COMMIT DROP"
      )

      nodes = fn walk, node ->
        [node | Enum.flat_map(Map.get(node, "Plans", []), &walk.(walk, &1))]
      end

      for n <- [1000, 10_000, 120_000],
          operation <- [:select, :insert],
          trial <- 1..3,
          {mode, query} <- [join: original, window: sql] do
        statement =
          case operation do
            :select ->
              query

            :insert ->
              Repo.query!("TRUNCATE pg_temp.session_turns")
              "INSERT INTO pg_temp.session_turns (#{columns}) " <> query
          end

        [[[%{"Execution Time" => ms, "Plan" => plan}]]] =
          Repo.query!("EXPLAIN (ANALYZE,BUFFERS,TIMING OFF,FORMAT JSON) " <> statement, [n],
            timeout: 60000
          ).rows

        rows =
          case operation do
            :select ->
              plan["Actual Rows"]

            :insert ->
              [[count]] = Repo.query!("SELECT count(*) FROM pg_temp.session_turns").rows
              count
          end

        true = rows == div(n, 20)

        if trial == 1 and operation == :select do
          for node <- nodes.(nodes, plan),
              node["Node Type"] in ["Nested Loop", "Merge Join", "Hash Join"] do
            IO.inspect(
              {node["Node Type"], node["Join Filter"], node["Actual Rows"],
               node["Rows Removed by Join Filter"] || 0},
              label: "join,filter,rows,removed"
            )
          end
        end

        IO.inspect({n, operation, mode, trial, ms, plan["Temp Written Blocks"] / 128},
          label: "events,operation,mode,run,ms,temp_MiB"
        )
      end

      compare = fn n ->
        rows = fn statement -> Repo.query!(statement, [n], timeout: 60000).rows |> Enum.sort() end
        expected = rows.(original)
        true = expected != [] and expected == rows.(sql)
        IO.inspect(length(expected), label: "identical rows")
      end

      compare.(120_000)

      Repo.query!("""
      UPDATE pg_temp.events SET kind = 'prompt'
      WHERE id <= 10000 AND id % 40 IN (2, 23)
      """)

      Repo.query!("""
      UPDATE pg_temp.events SET data = data || jsonb_build_object('own_length', id)
      WHERE id <= 10000 AND kind = 'turn_start'
      """)

      compare.(10_000)

      Repo.query!("TRUNCATE pg_temp.events")

      Repo.query!("""
      INSERT INTO pg_temp.events SELECT * FROM public.events
      WHERE session_id IN (SELECT DISTINCT session_id FROM session_facts ORDER BY session_id LIMIT 500)
      """)

      Repo.query!("ANALYZE pg_temp.events")
      [[max_id]] = Repo.query!("SELECT max(id) FROM pg_temp.events").rows
      compare.(max_id)
      {:ok, :ok}
    end,
    timeout: 240_000
  )
