defmodule Geared.PersonData do
  @moduledoc """
  Operator access to the telemetry of one exact email address.
  See docs/person-data.md for the maintenance procedure and scope.
  """

  import Ecto.Query
  alias Geared.Accounts.PageView
  alias Geared.Activity.{Event, MetricPoint}
  alias Geared.Annotations.Annotation
  alias Geared.Ingest.Payload
  alias Geared.Outcomes.PullRequest
  alias Geared.{Outcomes, Repo}

  @opts [timeout: :infinity, log: false]

  @rollups ~w(session_hours session_days session_hour_models session_hour_tools
              session_hour_decisions session_hour_prompts session_turns session_spans session_savings)
  @sessions @rollups ++ ~w(session_facts pruned_session_owners session_devices session_contexts
              session_skills session_hour_health session_hour_sources rollup_changes rollup_queue
              turn_labels direct_deliveries)
  @raw_schemas [Event, MetricPoint]
  @raw Enum.map(@raw_schemas, & &1.__schema__(:source))
  @export_fields %{
    "pull_requests" => [:url, :first_session_id, :first_agent, :first_linked_at],
    "person_page_views" => [:person, :viewed_at],
    "annotations" => [:person, :at, :title, :note, :team, :repo]
  }
  @raw_filter "(session_id = ANY($1::text[]) OR (session_id IS NULL AND attributes->>'user.email' = $2))"
  @tables @raw ++ @sessions ++ ~w(annotations person_page_views otlp_payloads pull_requests)

  def preview(email), do: run(email, :preview)
  def export(email), do: run(email, :export)
  def delete(email, confirmation), do: run(email, {:delete, confirmation})

  defp run(email, action) do
    if is_binary(email) and Regex.match?(~r/\A[^\s@]+@[^\s@]+\z/, email) do
      Repo.transaction(
        fn ->
          mode = if match?({:delete, _}, action), do: "SHARE ROW EXCLUSIVE", else: "SHARE"
          Repo.query!("LOCK TABLE #{Enum.join(@tables, ", ")} IN #{mode} MODE", [], @opts)
          ids = sessions(email)
          payloads = payloads(email, ids)

          perform(action, email, filters(email, ids, payloads))
        end,
        timeout: :infinity
      )
    else
      {:error, :invalid_email}
    end
  end

  defp filters(email, ids, payloads) do
    raw =
      for schema <- @raw_schemas do
        rows =
          from r in schema,
            where:
              r.session_id in ^ids or
                (is_nil(r.session_id) and fragment("?->>'user.email'", r.attributes) == ^email)

        {schema.__schema__(:source), rows}
      end

    sessions = for table <- @sessions, do: {table, from(s in table, where: s.session_id in ^ids)}

    personal =
      for schema <- [Annotation, PageView] do
        {schema.__schema__(:source),
         from(p in schema, where: fragment("lower(?) = lower(?)", p.person, ^email))}
      end

    raw ++
      sessions ++
      personal ++
      [
        {"otlp_payloads", from(p in Payload, where: p.id in ^payloads)},
        {"pull_requests", from(p in PullRequest, where: p.first_session_id in ^ids)}
      ]
  end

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

    [[ids, conflict]] = Repo.query!(sql, [email, :crypto.hash(:sha256, email)], @opts).rows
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

    [[payloads, conflict]] = Repo.query!(sql, [ids, email], @opts).rows
    if conflict, do: Repo.rollback(:conflicting_owners)
    payloads
  end

  defp perform(:export, email, filters) do
    tables =
      Map.new(filters, fn {table, rows} ->
        source =
          case @export_fields[table] do
            nil -> rows
            fields -> subquery(select(rows, [r], map(r, ^fields)))
          end

        {table, Repo.all(from(r in source, select: fragment("to_jsonb(?)", r)), @opts)}
      end)

    Geared.Instance.audit(nil, "Server command prepared a person export")
    %{email: email, tables: tables}
  end

  defp perform(action, email, filters) do
    # PostgreSQL changes the tuple location or transaction ID on every update.
    versions =
      for {table, rows} <- filters do
        {count, version} =
          from(r in rows,
            select: {count(), fragment("sum(hashtextextended(ctid::text, xmin::text::bigint))")}
          )
          |> Repo.one!(@opts)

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

  defp remove({"pull_requests", rows}) do
    {_, urls} =
      rows
      |> select([p], p.url)
      |> Repo.update_all(
        [set: [first_session_id: nil, first_agent: nil, first_linked_at: nil]],
        @opts
      )

    Outcomes.refresh_first_links(urls)
  end

  defp remove({_table, rows}), do: Repo.delete_all(rows, @opts)
end
