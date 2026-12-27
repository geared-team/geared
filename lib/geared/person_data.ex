defmodule Geared.PersonData do
  @moduledoc """
  Operator access to the telemetry of one exact email address.
  See docs/person-data.md for the maintenance procedure and scope.
  """

  alias Geared.{Outcomes, Repo}

  @rollups ~w(session_hours session_days session_hour_models session_hour_tools
              session_hour_decisions session_hour_prompts session_turns session_spans session_savings)
  @sessions @rollups ++ ~w(session_facts pruned_session_owners session_devices session_contexts
              session_skills session_hour_health session_hour_sources rollup_changes rollup_queue
              turn_labels direct_deliveries)
  @raw ~w(events metric_points)
  @raw_filter "(session_id = ANY($1::text[]) OR (session_id IS NULL AND attributes->>'user.email' = $2))"
  @personal ~w(annotations person_page_views)
  @tables @raw ++ @sessions ++ @personal ++ ~w(otlp_payloads pull_requests)

  def preview(email), do: run(email, :preview)
  def export(email), do: run(email, :export)
  def delete(email, confirmation), do: run(email, {:delete, confirmation})

  defp run(email, action) do
    if is_binary(email) and Regex.match?(~r/\A[^\s@]+@[^\s@]+\z/, email) do
      Repo.transaction(
        fn ->
          mode = if match?({:delete, _}, action), do: "SHARE ROW EXCLUSIVE", else: "SHARE"
          query("LOCK TABLE #{Enum.join(@tables, ", ")} IN #{mode} MODE", [])
          ids = sessions(email)
          payloads = payloads(email, ids)

          filters =
            Enum.map(@raw, &{&1, @raw_filter, [ids, email]}) ++
              Enum.map(@sessions, &{&1, "session_id = ANY($1)", [ids]}) ++
              Enum.map(@personal, &{&1, "lower(person) = lower($1)", [email]}) ++
              [
                {"otlp_payloads", "id = ANY($1)", [payloads]},
                {"pull_requests", "first_session_id = ANY($1)", [ids]}
              ]

          perform(action, email, filters)
        end,
        timeout: :infinity
      )
    else
      {:error, :invalid_email}
    end
  end

  defp query(sql, params), do: Repo.query!(sql, params, timeout: :infinity, log: false)

  # Follow thread links in both directions, including links that arrived after a rollup.
  defp sessions(email) do
    owners =
      ["SELECT session_id, otel_person FROM session_facts"] ++
        Enum.map(@raw, &"SELECT session_id, attributes->>'user.email' FROM #{&1}") ++
        Enum.map(
          ["session_facts", "turn_labels" | @rollups],
          &"SELECT session_id, person FROM #{&1}"
        )

    sql = """
    WITH RECURSIVE owners(session_id, person) AS NOT MATERIALIZED (
      #{Enum.join(owners, " UNION ALL ")}
    ), seeds AS (
      SELECT session_id FROM owners WHERE person = $1 AND session_id IS NOT NULL
      UNION SELECT session_id FROM pruned_session_owners WHERE email_digest = $2
    ), links AS (
      SELECT session_id AS src, root AS dst FROM session_facts WHERE root IS NOT NULL
      UNION ALL SELECT root, session_id FROM session_facts WHERE root IS NOT NULL
    ), family AS (
      SELECT session_id FROM seeds
      UNION
      SELECT dst FROM family JOIN links ON src = session_id
    )
    SELECT ARRAY(SELECT session_id FROM family),
      EXISTS (SELECT FROM owners JOIN family USING (session_id) WHERE person <> $1)
      OR EXISTS (SELECT FROM pruned_session_owners JOIN family USING (session_id)
                 WHERE email_digest IS DISTINCT FROM $2)
    """

    [[ids, conflict]] = query(sql, [email, :crypto.hash(:sha256, email)]).rows
    if conflict, do: Repo.rollback(:conflicting_owners)
    ids
  end

  # A retry or a failed derivation can leave a payload without child rows.
  defp payloads(email, ids) do
    sql = """
    WITH batches AS (
      SELECT id, stamp->>'user.email' AS stamp,
        ARRAY(SELECT jsonb_path_query(body,
          'strict $.** ? (@.key == "user.email" || @.key == "cursor.user.email").value.stringValue',
          '{}', true) #>> '{}') AS emails,
        ARRAY(SELECT jsonb_path_query(body,
          'strict $.** ? (@.key == "session.id" || @.key == "conversation.id" || @.key == "cursor.conversation.id").value.stringValue',
          '{}', true) #>> '{}') AS sessions
      FROM otlp_payloads
    ), selected AS (
      SELECT * FROM batches WHERE stamp = $2 OR $2 = ANY(emails) OR sessions && $1
        OR id IN (SELECT payload_id FROM events WHERE #{@raw_filter}
                  UNION ALL SELECT payload_id FROM metric_points WHERE #{@raw_filter})
    )
    SELECT ARRAY(SELECT id FROM selected),
      EXISTS (SELECT FROM selected WHERE stamp <> $2 OR NOT emails <@ ARRAY[$2] OR NOT sessions <@ $1)
      OR EXISTS (SELECT FROM events WHERE payload_id IN (SELECT id FROM selected) AND (#{@raw_filter}) IS NOT TRUE)
      OR EXISTS (SELECT FROM metric_points WHERE payload_id IN (SELECT id FROM selected) AND (#{@raw_filter}) IS NOT TRUE)
    """

    [[payloads, conflict]] = query(sql, [ids, email]).rows
    if conflict, do: Repo.rollback(:conflicting_owners)
    payloads
  end

  defp perform(:export, email, filters) do
    tables =
      Map.new(filters, fn {table, filter, params} ->
        fields =
          case table do
            "pull_requests" -> "url, first_session_id, first_agent, first_linked_at"
            "person_page_views" -> "person, viewed_at"
            "annotations" -> "person, at, title, note, team, repo"
            _ -> "*"
          end

        rows =
          query(
            "SELECT to_jsonb(r) FROM (SELECT #{fields} FROM #{table} WHERE #{filter}) r",
            params
          ).rows

        {table, Enum.map(rows, fn [row] -> row end)}
      end)

    %{email: email, tables: tables}
  end

  defp perform(action, email, filters) do
    # PostgreSQL changes the tuple location or transaction ID on every update.
    versions =
      for {table, filter, params} <- filters do
        sql =
          "SELECT count(*), sum(hashtextextended(ctid::text, xmin::text::bigint)) FROM #{table} WHERE #{filter}"

        [[count, version]] = query(sql, params).rows
        {table, count, version}
      end

    token =
      :crypto.hash(:sha256, :erlang.term_to_binary({email, versions}))
      |> Base.encode16(case: :lower)

    summary = %{
      email: email,
      counts: Map.new(versions, fn {table, count, _} -> {table, count} end)
    }

    case action do
      :preview ->
        Map.put(summary, :confirmation, token)

      {:delete, ^token} ->
        Enum.each(filters, &remove/1)
        summary

      {:delete, _} ->
        Repo.rollback(:invalid_confirmation)
    end
  end

  defp remove({"pull_requests", filter, params}) do
    sql =
      "UPDATE pull_requests SET first_session_id = NULL, first_agent = NULL, first_linked_at = NULL WHERE #{filter} RETURNING url"

    Outcomes.refresh_first_links(List.flatten(query(sql, params).rows))
  end

  defp remove({table, filter, params}), do: query("DELETE FROM #{table} WHERE #{filter}", params)
end
