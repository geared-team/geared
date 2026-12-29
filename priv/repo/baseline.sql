CREATE EXTENSION IF NOT EXISTS citext WITH SCHEMA public;

-- next statement
CREATE FUNCTION public.refresh_geared_demo() RETURNS void
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
  tables text[] := ARRAY(
    SELECT tablename FROM pg_tables
    WHERE schemaname = 'public' AND tablename = ANY('{annotations,budget_changes,direct_deliveries,events,holiday_settings,ingest_tokens,instance_audit,instance_settings,integration_settings,maintenance_runs,metric_points,notify_sent,notify_settings,otlp_payloads,person_page_views,practice_helpers,pruned_session_owners,pull_requests,retention_settings,rollup_changes,rollup_queue,rollup_state,seats,session_contexts,session_days,session_devices,session_facts,session_hour_decisions,session_hour_health,session_hour_models,session_hour_prompts,session_hour_sources,session_hour_tools,session_hours,session_savings,session_skills,session_spans,session_turns,team_members,teams,turn_labels,users,users_tokens}'::name[])
    ORDER BY tablename
  );
  reset_tables text;
  tab name;
  col record;
  fk record;
BEGIN
  DECLARE
  objects text;
BEGIN
  DROP FUNCTION IF EXISTS geared_demo.reset_data();
  SELECT string_agg(format('geared_demo.%I', tablename), ', ') INTO objects
    FROM pg_catalog.pg_tables WHERE schemaname = 'geared_demo';
  IF objects IS NOT NULL THEN
    EXECUTE 'DROP TABLE ' || objects;
  END IF;
  SELECT string_agg(format('geared_demo.%I', sequencename), ', ') INTO objects
    FROM pg_catalog.pg_sequences WHERE schemaname = 'geared_demo';
  IF objects IS NOT NULL THEN
    EXECUTE 'DROP SEQUENCE ' || objects;
  END IF;
END;


  FOREACH tab IN ARRAY tables LOOP
    EXECUTE format('CREATE TABLE geared_demo.%I (LIKE public.%I INCLUDING ALL)', tab, tab);
  END LOOP;

  -- LIKE keeps the original sequence references. Both rollup queues must share one sequence.
  FOR col IN
    SELECT t.relname AS tab, a.attname AS attr, s.relname AS seq
    FROM pg_attrdef d
    JOIN pg_class t ON t.oid = d.adrelid
    JOIN pg_attribute a ON a.attrelid = t.oid AND a.attnum = d.adnum
    JOIN pg_depend dep ON dep.classid = 'pg_attrdef'::regclass AND dep.objid = d.oid
    JOIN pg_class s ON dep.refclassid = 'pg_class'::regclass AND s.oid = dep.refobjid
    WHERE t.relnamespace = 'geared_demo'::regnamespace AND s.relkind = 'S'
  LOOP
    EXECUTE format('CREATE SEQUENCE IF NOT EXISTS geared_demo.%I', col.seq);
    EXECUTE format('ALTER TABLE geared_demo.%I ALTER COLUMN %I SET DEFAULT nextval(%L)',
                   col.tab, col.attr, format('geared_demo.%I', col.seq));
  END LOOP;

  FOR fk IN
    SELECT c.relname, k.conname, pg_get_constraintdef(k.oid) AS definition
    FROM pg_constraint k JOIN pg_class c ON c.oid = k.conrelid
    WHERE c.relnamespace = 'public'::regnamespace AND k.contype = 'f'
      AND c.relname = ANY(tables)
      AND k.confrelid IN (
        SELECT oid FROM pg_class WHERE relnamespace = 'public'::regnamespace AND relname = ANY(tables)
      )
  LOOP
    EXECUTE format('ALTER TABLE geared_demo.%I ADD CONSTRAINT %I %s',
                   fk.relname, fk.conname,
                   replace(fk.definition, 'REFERENCES public.', 'REFERENCES geared_demo.'));
  END LOOP;

  IF 'rollup_state' = ANY(tables) THEN
    INSERT INTO geared_demo.rollup_state (id, version, signals_ready) VALUES (1, 2, true);
  END IF;

  CREATE TABLE geared_demo.demo_state (id integer PRIMARY KEY, generated_on date);
  INSERT INTO geared_demo.demo_state (id) VALUES (1);

  SELECT string_agg(format('geared_demo.%I', t), ', ') INTO reset_tables
    FROM unnest(tables) t WHERE t <> 'rollup_state';

  EXECUTE format('CREATE FUNCTION geared_demo.reset_data() RETURNS void
                  LANGUAGE sql SET search_path = pg_catalog AS %L',
                 'TRUNCATE TABLE ' || reset_tables);
END $$;

-- next statement
CREATE TABLE public.annotations (
    id bigint NOT NULL,
    at timestamp(0) without time zone NOT NULL,
    title text NOT NULL,
    note text,
    team text,
    repo text,
    user_id bigint,
    inserted_at timestamp(0) without time zone NOT NULL,
    updated_at timestamp(0) without time zone NOT NULL,
    rollout_kind character varying(255),
    rollout_name character varying(255),
    rollout_command character varying(255),
    person text
);

-- next statement
CREATE SEQUENCE public.annotations_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- next statement
ALTER SEQUENCE public.annotations_id_seq OWNED BY public.annotations.id;

-- next statement
CREATE TABLE public.budget_changes (
    id bigint NOT NULL,
    team text,
    budget_usd double precision,
    changed_at timestamp(0) without time zone NOT NULL
);

-- next statement
CREATE SEQUENCE public.budget_changes_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- next statement
ALTER SEQUENCE public.budget_changes_id_seq OWNED BY public.budget_changes.id;

-- next statement
CREATE TABLE public.direct_deliveries (
    id bigint NOT NULL,
    repo text NOT NULL,
    sha text NOT NULL,
    session_id text,
    agent text,
    committed_at timestamp(0) without time zone NOT NULL,
    synced_at timestamp(0) without time zone NOT NULL
);

-- next statement
CREATE SEQUENCE public.direct_deliveries_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- next statement
ALTER SEQUENCE public.direct_deliveries_id_seq OWNED BY public.direct_deliveries.id;

-- next statement
CREATE TABLE public.events (
    id bigint NOT NULL,
    payload_id bigint,
    name character varying(255) NOT NULL,
    session_id character varying(255),
    "time" timestamp without time zone NOT NULL,
    attributes jsonb NOT NULL,
    agent character varying(255),
    kind character varying(255),
    data jsonb DEFAULT '{}'::jsonb NOT NULL,
    source character varying(255) DEFAULT 'otel'::character varying NOT NULL,
    source_key character varying(255),
    record_hash bigint
);

-- next statement
CREATE SEQUENCE public.events_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- next statement
ALTER SEQUENCE public.events_id_seq OWNED BY public.events.id;

-- next statement
CREATE TABLE public.holiday_settings (
    id bigint NOT NULL,
    country character varying(255),
    state character varying(255),
    inserted_at timestamp(0) without time zone NOT NULL,
    updated_at timestamp(0) without time zone NOT NULL
);

-- next statement
CREATE SEQUENCE public.holiday_settings_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- next statement
ALTER SEQUENCE public.holiday_settings_id_seq OWNED BY public.holiday_settings.id;

-- next statement
CREATE TABLE public.ingest_tokens (
    id bigint NOT NULL,
    team_id bigint,
    name character varying(255) NOT NULL,
    token_hash bytea NOT NULL,
    revoked_at timestamp(0) without time zone,
    inserted_at timestamp(0) without time zone NOT NULL,
    updated_at timestamp(0) without time zone NOT NULL,
    user_id bigint,
    last_used_at timestamp(0) without time zone,
    kind character varying(255) DEFAULT 'org'::character varying NOT NULL,
    CONSTRAINT team_or_user CHECK (((team_id IS NULL) OR (user_id IS NULL)))
);

-- next statement
CREATE SEQUENCE public.ingest_tokens_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- next statement
ALTER SEQUENCE public.ingest_tokens_id_seq OWNED BY public.ingest_tokens.id;

-- next statement
CREATE TABLE public.instance_audit (
    id bigint NOT NULL,
    actor_id bigint,
    action character varying(255) NOT NULL,
    inserted_at timestamp(0) without time zone NOT NULL
);

-- next statement
CREATE SEQUENCE public.instance_audit_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- next statement
ALTER SEQUENCE public.instance_audit_id_seq OWNED BY public.instance_audit.id;

-- next statement
CREATE TABLE public.instance_settings (
    id integer NOT NULL,
    name character varying(255),
    base_url character varying(255),
    ingest_url character varying(255),
    timezone character varying(255),
    inserted_at timestamp(0) without time zone NOT NULL,
    updated_at timestamp(0) without time zone NOT NULL,
    CONSTRAINT one_instance CHECK ((id = 1))
);

-- next statement
CREATE TABLE public.integration_settings (
    service character varying(255) NOT NULL,
    ciphertext text NOT NULL
);

-- next statement
CREATE TABLE public.maintenance_runs (
    id bigint NOT NULL,
    job character varying(255) NOT NULL,
    outcome character varying(255) NOT NULL,
    duration_ms bigint NOT NULL,
    finished_at timestamp without time zone NOT NULL,
    free_bytes bigint,
    total_bytes bigint,
    table_bytes bigint
);

-- next statement
CREATE SEQUENCE public.maintenance_runs_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- next statement
ALTER SEQUENCE public.maintenance_runs_id_seq OWNED BY public.maintenance_runs.id;

-- next statement
CREATE TABLE public.metric_points (
    id bigint NOT NULL,
    payload_id bigint,
    name character varying(255) NOT NULL,
    session_id character varying(255),
    value double precision NOT NULL,
    temporality integer,
    start_time timestamp without time zone,
    "time" timestamp without time zone NOT NULL,
    attributes jsonb NOT NULL,
    agent character varying(255),
    measure character varying(255),
    instrument character varying(255) DEFAULT 'sum'::character varying NOT NULL,
    count double precision,
    source character varying(255) DEFAULT 'otel'::character varying NOT NULL,
    source_key character varying(255),
    record_hash bigint
);

-- next statement
CREATE SEQUENCE public.metric_points_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- next statement
ALTER SEQUENCE public.metric_points_id_seq OWNED BY public.metric_points.id;

-- next statement
CREATE TABLE public.notify_sent (
    id bigint NOT NULL,
    kind text NOT NULL,
    team text,
    period text NOT NULL,
    threshold integer DEFAULT 0 NOT NULL,
    sent_at timestamp(0) without time zone NOT NULL
);

-- next statement
CREATE SEQUENCE public.notify_sent_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- next statement
ALTER SEQUENCE public.notify_sent_id_seq OWNED BY public.notify_sent.id;

-- next statement
CREATE TABLE public.notify_settings (
    id bigint NOT NULL,
    team text,
    budget_usd double precision,
    slack_webhook text,
    inserted_at timestamp(0) without time zone NOT NULL,
    updated_at timestamp(0) without time zone NOT NULL,
    slack_error text,
    slack_retry_at timestamp(0) without time zone
);

-- next statement
CREATE SEQUENCE public.notify_settings_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- next statement
ALTER SEQUENCE public.notify_settings_id_seq OWNED BY public.notify_settings.id;

-- next statement
CREATE TABLE public.otlp_payloads (
    id bigint NOT NULL,
    signal character varying(255) NOT NULL,
    body jsonb NOT NULL,
    inserted_at timestamp without time zone NOT NULL,
    team character varying(255),
    stamp jsonb DEFAULT '{}'::jsonb NOT NULL
);

-- next statement
CREATE SEQUENCE public.otlp_payloads_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- next statement
ALTER SEQUENCE public.otlp_payloads_id_seq OWNED BY public.otlp_payloads.id;

-- next statement
CREATE TABLE public.person_page_views (
    id bigint NOT NULL,
    person text NOT NULL,
    viewer_id bigint NOT NULL,
    viewed_at timestamp(0) without time zone NOT NULL
);

-- next statement
CREATE SEQUENCE public.person_page_views_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- next statement
ALTER SEQUENCE public.person_page_views_id_seq OWNED BY public.person_page_views.id;

-- next statement
CREATE TABLE public.practice_helpers (
    id bigint NOT NULL,
    user_id bigint NOT NULL,
    practice text NOT NULL,
    inserted_at timestamp(0) without time zone NOT NULL
);

-- next statement
CREATE SEQUENCE public.practice_helpers_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- next statement
ALTER SEQUENCE public.practice_helpers_id_seq OWNED BY public.practice_helpers.id;

-- next statement
CREATE TABLE public.pruned_session_owners (
    session_id text NOT NULL,
    email_digest bytea
);

-- next statement
CREATE TABLE public.pull_requests (
    id bigint NOT NULL,
    url text NOT NULL,
    repo text NOT NULL,
    number integer NOT NULL,
    title text,
    state text NOT NULL,
    draft boolean DEFAULT false NOT NULL,
    author text,
    opened_at timestamp(0) without time zone,
    merged_at timestamp(0) without time zone,
    closed_at timestamp(0) without time zone,
    additions integer,
    deletions integer,
    changed_files integer,
    merge_commit_sha text,
    commit_shas text[] DEFAULT ARRAY[]::text[] NOT NULL,
    synced_at timestamp(0) without time zone NOT NULL,
    commits_after_open integer,
    reviews integer,
    reviewers text[] DEFAULT ARRAY[]::text[] NOT NULL,
    first_review_at timestamp(0) without time zone,
    changes_requested integer,
    author_kind text DEFAULT 'agent'::text NOT NULL,
    test_files boolean,
    ci_failed boolean,
    rubber_stamp boolean,
    issue_keys text[] DEFAULT ARRAY[]::text[] NOT NULL,
    first_session_id text,
    first_agent text,
    first_linked_at timestamp without time zone
);

-- next statement
CREATE SEQUENCE public.pull_requests_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- next statement
ALTER SEQUENCE public.pull_requests_id_seq OWNED BY public.pull_requests.id;

-- next statement
CREATE TABLE public.retention_settings (
    id bigint NOT NULL,
    raw_days integer,
    inserted_at timestamp(0) without time zone NOT NULL,
    updated_at timestamp(0) without time zone NOT NULL
);

-- next statement
CREATE SEQUENCE public.retention_settings_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- next statement
ALTER SEQUENCE public.retention_settings_id_seq OWNED BY public.retention_settings.id;

-- next statement
CREATE TABLE public.rollup_queue (
    id bigint NOT NULL,
    session_id text NOT NULL,
    dirty_since timestamp without time zone
);

-- next statement
CREATE SEQUENCE public.rollup_queue_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- next statement
ALTER SEQUENCE public.rollup_queue_id_seq OWNED BY public.rollup_queue.id;

-- next statement
CREATE TABLE public.rollup_changes (
    id bigint DEFAULT nextval('public.rollup_queue_id_seq'::regclass) NOT NULL,
    session_id text NOT NULL,
    hour timestamp without time zone NOT NULL,
    kinds text[] NOT NULL
);

-- next statement
CREATE TABLE public.rollup_state (
    id integer NOT NULL,
    backfill_before timestamp without time zone,
    prices text,
    version integer DEFAULT 1 NOT NULL,
    refreshed_at timestamp without time zone,
    signals_ready boolean DEFAULT true NOT NULL
);

-- next statement
CREATE TABLE public.seats (
    id bigint NOT NULL,
    agent text NOT NULL,
    count integer NOT NULL,
    inserted_at timestamp(0) without time zone NOT NULL,
    updated_at timestamp(0) without time zone NOT NULL
);

-- next statement
CREATE SEQUENCE public.seats_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- next statement
ALTER SEQUENCE public.seats_id_seq OWNED BY public.seats.id;

-- next statement
CREATE TABLE public.session_contexts (
    id bigint NOT NULL,
    session_id text NOT NULL,
    agent text,
    "time" timestamp without time zone NOT NULL,
    mcp_servers jsonb NOT NULL,
    skills jsonb NOT NULL
);

-- next statement
CREATE SEQUENCE public.session_contexts_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- next statement
ALTER SEQUENCE public.session_contexts_id_seq OWNED BY public.session_contexts.id;

-- next statement
CREATE TABLE public.session_days (
    session_id text NOT NULL,
    root text NOT NULL,
    agent text,
    team text,
    person text,
    day date NOT NULL,
    interactive boolean NOT NULL,
    committed boolean NOT NULL,
    delivered boolean NOT NULL,
    project text,
    events integer NOT NULL,
    points integer NOT NULL,
    first timestamp without time zone,
    last timestamp without time zone,
    requests integer NOT NULL,
    priced integer NOT NULL,
    cost double precision,
    estimated_cost double precision,
    input_tokens bigint NOT NULL,
    output_tokens bigint NOT NULL,
    cache_read_tokens bigint NOT NULL,
    cache_creation_tokens bigint NOT NULL,
    api_errors integer NOT NULL,
    tool_calls integer NOT NULL,
    tool_failures integer NOT NULL,
    edit_calls integer NOT NULL,
    shell_calls integer NOT NULL,
    web_calls integer NOT NULL,
    approvals integer NOT NULL,
    commits integer NOT NULL,
    m_commits double precision NOT NULL,
    m_human_seconds double precision NOT NULL,
    m_agent_seconds double precision DEFAULT 0.0 NOT NULL
);

-- next statement
CREATE TABLE public.session_devices (
    id bigint NOT NULL,
    session_id text NOT NULL,
    agent text NOT NULL,
    source text NOT NULL,
    device_key text NOT NULL,
    hostname text,
    client_version text,
    "time" timestamp without time zone NOT NULL,
    received_at timestamp without time zone NOT NULL,
    error_code text,
    error_at timestamp without time zone,
    queue_snapshot jsonb
);

-- next statement
CREATE SEQUENCE public.session_devices_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- next statement
ALTER SEQUENCE public.session_devices_id_seq OWNED BY public.session_devices.id;

-- next statement
CREATE TABLE public.session_facts (
    session_id text NOT NULL,
    agent text,
    team text,
    otel_team text,
    otel_person text,
    first_at timestamp without time zone,
    headless boolean,
    person text,
    root text,
    thread_type text,
    acted boolean,
    hooked boolean,
    committed boolean,
    delivered boolean,
    plan text
);

-- next statement
CREATE TABLE public.session_hour_decisions (
    session_id text NOT NULL,
    root text NOT NULL,
    agent text,
    team text,
    person text,
    hour timestamp without time zone NOT NULL,
    tool text,
    command text,
    decisions integer NOT NULL,
    by_user integer NOT NULL,
    automatic integer NOT NULL,
    rejected_by_user integer DEFAULT 0 NOT NULL,
    rejected_by_rule integer DEFAULT 0 NOT NULL
);

-- next statement
CREATE TABLE public.session_hour_health (
    session_id text NOT NULL,
    hour timestamp without time zone NOT NULL,
    agent text,
    otel_at timestamp without time zone,
    hook_at timestamp without time zone,
    detail_calls boolean,
    details_at timestamp without time zone,
    prompts boolean,
    features_at timestamp without time zone,
    mode_at timestamp without time zone,
    config_at timestamp without time zone,
    toolset_at timestamp without time zone,
    version text,
    skills_at timestamp without time zone
);

-- next statement
CREATE TABLE public.session_hour_models (
    session_id text NOT NULL,
    root text NOT NULL,
    agent text,
    team text,
    person text,
    hour timestamp without time zone NOT NULL,
    model text,
    thread text NOT NULL,
    agent_type text,
    age integer,
    requests integer NOT NULL,
    priced integer NOT NULL,
    cost double precision,
    input_tokens bigint NOT NULL,
    output_tokens bigint NOT NULL,
    cache_read_tokens bigint NOT NULL,
    cache_creation_tokens bigint NOT NULL,
    split_input double precision NOT NULL,
    split_cache_read double precision NOT NULL,
    split_cache_write double precision NOT NULL,
    split_output double precision NOT NULL,
    unpriced double precision NOT NULL,
    estimated_cost double precision
);

-- next statement
CREATE TABLE public.session_hour_prompts (
    session_id text NOT NULL,
    root text NOT NULL,
    agent text,
    team text,
    person text,
    hour timestamp without time zone NOT NULL,
    tool text,
    command text,
    decision text,
    wait double precision
);

-- next statement
CREATE TABLE public.session_hour_sources (
    session_id text NOT NULL,
    hour timestamp without time zone NOT NULL,
    agent text,
    source text NOT NULL,
    events bigint NOT NULL,
    last_at timestamp without time zone NOT NULL
);

-- next statement
CREATE TABLE public.session_hour_tools (
    session_id text NOT NULL,
    root text NOT NULL,
    agent text,
    team text,
    person text,
    hour timestamp without time zone NOT NULL,
    hooked boolean NOT NULL,
    tool text,
    skill text,
    calls integer NOT NULL,
    failures integer NOT NULL,
    result_calls integer NOT NULL,
    result_bytes bigint NOT NULL,
    size_calls integer NOT NULL,
    size_bytes bigint NOT NULL,
    exec_calls integer DEFAULT 0 NOT NULL
);

-- next statement
CREATE TABLE public.session_hours (
    session_id text NOT NULL,
    root text NOT NULL,
    agent text,
    team text,
    person text,
    hour timestamp without time zone NOT NULL,
    interactive boolean NOT NULL,
    committed boolean NOT NULL,
    delivered boolean NOT NULL,
    project text,
    events integer NOT NULL,
    points integer NOT NULL,
    first timestamp without time zone,
    last timestamp without time zone,
    requests integer NOT NULL,
    priced integer NOT NULL,
    cost double precision,
    estimated_cost double precision,
    input_tokens bigint NOT NULL,
    output_tokens bigint NOT NULL,
    cache_read_tokens bigint NOT NULL,
    cache_creation_tokens bigint NOT NULL,
    api_errors integer NOT NULL,
    tool_calls integer NOT NULL,
    tool_failures integer NOT NULL,
    edit_calls integer NOT NULL,
    shell_calls integer NOT NULL,
    web_calls integer NOT NULL,
    approvals integer NOT NULL,
    commits integer NOT NULL,
    m_commits double precision NOT NULL,
    m_human_seconds double precision NOT NULL,
    m_agent_seconds double precision DEFAULT 0.0 NOT NULL
);

-- next statement
CREATE TABLE public.session_savings (
    session_id text NOT NULL,
    root text NOT NULL,
    agent text,
    team text,
    person text,
    hour timestamp without time zone NOT NULL,
    rule text NOT NULL,
    label text,
    usd double precision NOT NULL,
    entries integer NOT NULL
);

-- next statement
CREATE TABLE public.session_skills (
    id bigint NOT NULL,
    session_id text NOT NULL,
    "time" timestamp without time zone NOT NULL,
    list text NOT NULL,
    skills jsonb NOT NULL
);

-- next statement
CREATE SEQUENCE public.session_skills_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- next statement
ALTER SEQUENCE public.session_skills_id_seq OWNED BY public.session_skills.id;

-- next statement
CREATE TABLE public.session_spans (
    session_id text NOT NULL,
    root text NOT NULL,
    agent text,
    team text,
    person text,
    started_at timestamp without time zone NOT NULL,
    ended_at timestamp without time zone NOT NULL
);

-- next statement
CREATE TABLE public.session_turns (
    session_id text NOT NULL,
    root text NOT NULL,
    agent text,
    team text,
    person text,
    interactive boolean NOT NULL,
    started_at timestamp without time zone NOT NULL,
    ended_at timestamp without time zone NOT NULL,
    next_at timestamp without time zone,
    human_end timestamp without time zone NOT NULL,
    short boolean NOT NULL,
    origin text,
    permission_mode text,
    command_name text,
    command_source text,
    own_length text,
    paste_ratio text,
    paste_estimated boolean,
    structure text[],
    ack text,
    agent_prompts integer DEFAULT 0 NOT NULL,
    end_status text,
    ended_with_question boolean,
    approvals integer DEFAULT 0 NOT NULL,
    rejections integer DEFAULT 0 NOT NULL,
    plan_approvals integer DEFAULT 0 NOT NULL,
    plan_rejections integer DEFAULT 0 NOT NULL,
    interrupts integer DEFAULT 0 NOT NULL,
    permission_waits integer DEFAULT 0 NOT NULL,
    crons integer,
    previous_status text,
    after_question boolean,
    after_rejection boolean,
    after_plan boolean,
    after_crons boolean,
    gap double precision,
    agent_started boolean DEFAULT false NOT NULL,
    first_action timestamp without time zone,
    last_action timestamp without time zone,
    answer_at timestamp without time zone,
    idle_prompt boolean
);

-- next statement
CREATE TABLE public.team_members (
    team_id bigint NOT NULL,
    user_id bigint NOT NULL
);

-- next statement
CREATE TABLE public.teams (
    id bigint NOT NULL,
    name character varying(255) NOT NULL,
    inserted_at timestamp(0) without time zone NOT NULL,
    updated_at timestamp(0) without time zone NOT NULL,
    admin_made boolean DEFAULT false NOT NULL
);

-- next statement
CREATE SEQUENCE public.teams_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- next statement
ALTER SEQUENCE public.teams_id_seq OWNED BY public.teams.id;

-- next statement
CREATE TABLE public.turn_labels (
    id bigint NOT NULL,
    session_id text NOT NULL,
    started_at timestamp without time zone NOT NULL,
    person text NOT NULL,
    label text NOT NULL,
    rule_class text NOT NULL,
    version integer NOT NULL,
    inserted_at timestamp without time zone NOT NULL,
    updated_at timestamp without time zone NOT NULL
);

-- next statement
CREATE SEQUENCE public.turn_labels_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- next statement
ALTER SEQUENCE public.turn_labels_id_seq OWNED BY public.turn_labels.id;

-- next statement
CREATE TABLE public.users (
    id bigint NOT NULL,
    email citext NOT NULL,
    role character varying(255) DEFAULT 'member'::character varying NOT NULL,
    confirmed_at timestamp(0) without time zone,
    inserted_at timestamp(0) without time zone NOT NULL,
    updated_at timestamp(0) without time zone NOT NULL
);

-- next statement
CREATE SEQUENCE public.users_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- next statement
ALTER SEQUENCE public.users_id_seq OWNED BY public.users.id;

-- next statement
CREATE TABLE public.users_tokens (
    id bigint NOT NULL,
    user_id bigint NOT NULL,
    token bytea NOT NULL,
    context character varying(255) NOT NULL,
    sent_to character varying(255),
    authenticated_at timestamp(0) without time zone,
    inserted_at timestamp(0) without time zone NOT NULL
);

-- next statement
CREATE SEQUENCE public.users_tokens_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

-- next statement
ALTER SEQUENCE public.users_tokens_id_seq OWNED BY public.users_tokens.id;

-- next statement
ALTER TABLE ONLY public.annotations ALTER COLUMN id SET DEFAULT nextval('public.annotations_id_seq'::regclass);

-- next statement
ALTER TABLE ONLY public.budget_changes ALTER COLUMN id SET DEFAULT nextval('public.budget_changes_id_seq'::regclass);

-- next statement
ALTER TABLE ONLY public.direct_deliveries ALTER COLUMN id SET DEFAULT nextval('public.direct_deliveries_id_seq'::regclass);

-- next statement
ALTER TABLE ONLY public.events ALTER COLUMN id SET DEFAULT nextval('public.events_id_seq'::regclass);

-- next statement
ALTER TABLE ONLY public.holiday_settings ALTER COLUMN id SET DEFAULT nextval('public.holiday_settings_id_seq'::regclass);

-- next statement
ALTER TABLE ONLY public.ingest_tokens ALTER COLUMN id SET DEFAULT nextval('public.ingest_tokens_id_seq'::regclass);

-- next statement
ALTER TABLE ONLY public.instance_audit ALTER COLUMN id SET DEFAULT nextval('public.instance_audit_id_seq'::regclass);

-- next statement
ALTER TABLE ONLY public.maintenance_runs ALTER COLUMN id SET DEFAULT nextval('public.maintenance_runs_id_seq'::regclass);

-- next statement
ALTER TABLE ONLY public.metric_points ALTER COLUMN id SET DEFAULT nextval('public.metric_points_id_seq'::regclass);

-- next statement
ALTER TABLE ONLY public.notify_sent ALTER COLUMN id SET DEFAULT nextval('public.notify_sent_id_seq'::regclass);

-- next statement
ALTER TABLE ONLY public.notify_settings ALTER COLUMN id SET DEFAULT nextval('public.notify_settings_id_seq'::regclass);

-- next statement
ALTER TABLE ONLY public.otlp_payloads ALTER COLUMN id SET DEFAULT nextval('public.otlp_payloads_id_seq'::regclass);

-- next statement
ALTER TABLE ONLY public.person_page_views ALTER COLUMN id SET DEFAULT nextval('public.person_page_views_id_seq'::regclass);

-- next statement
ALTER TABLE ONLY public.practice_helpers ALTER COLUMN id SET DEFAULT nextval('public.practice_helpers_id_seq'::regclass);

-- next statement
ALTER TABLE ONLY public.pull_requests ALTER COLUMN id SET DEFAULT nextval('public.pull_requests_id_seq'::regclass);

-- next statement
ALTER TABLE ONLY public.retention_settings ALTER COLUMN id SET DEFAULT nextval('public.retention_settings_id_seq'::regclass);

-- next statement
ALTER TABLE ONLY public.rollup_queue ALTER COLUMN id SET DEFAULT nextval('public.rollup_queue_id_seq'::regclass);

-- next statement
ALTER TABLE ONLY public.seats ALTER COLUMN id SET DEFAULT nextval('public.seats_id_seq'::regclass);

-- next statement
ALTER TABLE ONLY public.session_contexts ALTER COLUMN id SET DEFAULT nextval('public.session_contexts_id_seq'::regclass);

-- next statement
ALTER TABLE ONLY public.session_devices ALTER COLUMN id SET DEFAULT nextval('public.session_devices_id_seq'::regclass);

-- next statement
ALTER TABLE ONLY public.session_skills ALTER COLUMN id SET DEFAULT nextval('public.session_skills_id_seq'::regclass);

-- next statement
ALTER TABLE ONLY public.teams ALTER COLUMN id SET DEFAULT nextval('public.teams_id_seq'::regclass);

-- next statement
ALTER TABLE ONLY public.turn_labels ALTER COLUMN id SET DEFAULT nextval('public.turn_labels_id_seq'::regclass);

-- next statement
ALTER TABLE ONLY public.users ALTER COLUMN id SET DEFAULT nextval('public.users_id_seq'::regclass);

-- next statement
ALTER TABLE ONLY public.users_tokens ALTER COLUMN id SET DEFAULT nextval('public.users_tokens_id_seq'::regclass);

-- next statement
ALTER TABLE ONLY public.annotations
    ADD CONSTRAINT annotations_pkey PRIMARY KEY (id);

-- next statement
ALTER TABLE ONLY public.budget_changes
    ADD CONSTRAINT budget_changes_pkey PRIMARY KEY (id);

-- next statement
ALTER TABLE ONLY public.direct_deliveries
    ADD CONSTRAINT direct_deliveries_pkey PRIMARY KEY (id);

-- next statement
ALTER TABLE ONLY public.events
    ADD CONSTRAINT events_pkey PRIMARY KEY (id);

-- next statement
ALTER TABLE ONLY public.holiday_settings
    ADD CONSTRAINT holiday_settings_pkey PRIMARY KEY (id);

-- next statement
ALTER TABLE ONLY public.ingest_tokens
    ADD CONSTRAINT ingest_tokens_pkey PRIMARY KEY (id);

-- next statement
ALTER TABLE ONLY public.instance_audit
    ADD CONSTRAINT instance_audit_pkey PRIMARY KEY (id);

-- next statement
ALTER TABLE ONLY public.instance_settings
    ADD CONSTRAINT instance_settings_pkey PRIMARY KEY (id);

-- next statement
ALTER TABLE ONLY public.integration_settings
    ADD CONSTRAINT integration_settings_pkey PRIMARY KEY (service);

-- next statement
ALTER TABLE ONLY public.maintenance_runs
    ADD CONSTRAINT maintenance_runs_pkey PRIMARY KEY (id);

-- next statement
ALTER TABLE ONLY public.metric_points
    ADD CONSTRAINT metric_points_pkey PRIMARY KEY (id);

-- next statement
ALTER TABLE ONLY public.notify_sent
    ADD CONSTRAINT notify_sent_pkey PRIMARY KEY (id);

-- next statement
ALTER TABLE ONLY public.notify_settings
    ADD CONSTRAINT notify_settings_pkey PRIMARY KEY (id);

-- next statement
ALTER TABLE ONLY public.otlp_payloads
    ADD CONSTRAINT otlp_payloads_pkey PRIMARY KEY (id);

-- next statement
ALTER TABLE ONLY public.person_page_views
    ADD CONSTRAINT person_page_views_pkey PRIMARY KEY (id);

-- next statement
ALTER TABLE ONLY public.practice_helpers
    ADD CONSTRAINT practice_helpers_pkey PRIMARY KEY (id);

-- next statement
ALTER TABLE ONLY public.pruned_session_owners
    ADD CONSTRAINT pruned_session_owners_pkey PRIMARY KEY (session_id);

-- next statement
ALTER TABLE ONLY public.pull_requests
    ADD CONSTRAINT pull_requests_pkey PRIMARY KEY (id);

-- next statement
ALTER TABLE ONLY public.retention_settings
    ADD CONSTRAINT retention_settings_pkey PRIMARY KEY (id);

-- next statement
ALTER TABLE ONLY public.rollup_changes
    ADD CONSTRAINT rollup_changes_pkey PRIMARY KEY (id);

-- next statement
ALTER TABLE ONLY public.rollup_queue
    ADD CONSTRAINT rollup_queue_pkey PRIMARY KEY (id);

-- next statement
ALTER TABLE ONLY public.rollup_state
    ADD CONSTRAINT rollup_state_pkey PRIMARY KEY (id);

-- next statement
ALTER TABLE ONLY public.seats
    ADD CONSTRAINT seats_pkey PRIMARY KEY (id);

-- next statement
ALTER TABLE ONLY public.session_contexts
    ADD CONSTRAINT session_contexts_pkey PRIMARY KEY (id);

-- next statement
ALTER TABLE ONLY public.session_devices
    ADD CONSTRAINT session_devices_pkey PRIMARY KEY (id);

-- next statement
ALTER TABLE ONLY public.session_skills
    ADD CONSTRAINT session_skills_pkey PRIMARY KEY (id);

-- next statement
ALTER TABLE ONLY public.teams
    ADD CONSTRAINT teams_pkey PRIMARY KEY (id);

-- next statement
ALTER TABLE ONLY public.turn_labels
    ADD CONSTRAINT turn_labels_pkey PRIMARY KEY (id);

-- next statement
ALTER TABLE ONLY public.users
    ADD CONSTRAINT users_pkey PRIMARY KEY (id);

-- next statement
ALTER TABLE ONLY public.users_tokens
    ADD CONSTRAINT users_tokens_pkey PRIMARY KEY (id);

-- next statement
CREATE UNIQUE INDEX direct_deliveries_repo_sha_index ON public.direct_deliveries USING btree (repo, sha);

-- next statement
CREATE UNIQUE INDEX events_source_key_index ON public.events USING btree (source_key);

-- next statement
CREATE UNIQUE INDEX events_unique_record_hash ON public.events USING btree (record_hash) WHERE (record_hash IS NOT NULL);

-- next statement
CREATE UNIQUE INDEX ingest_tokens_token_hash_index ON public.ingest_tokens USING btree (token_hash);

-- next statement
CREATE UNIQUE INDEX metric_points_source_key_index ON public.metric_points USING btree (source_key);

-- next statement
CREATE UNIQUE INDEX metric_points_unique_record_hash ON public.metric_points USING btree (record_hash) WHERE (record_hash IS NOT NULL);

-- next statement
CREATE UNIQUE INDEX notify_sent_kind_team_period_threshold_index ON public.notify_sent USING btree (kind, team, period, threshold) NULLS NOT DISTINCT;

-- next statement
CREATE UNIQUE INDEX notify_settings_team_index ON public.notify_settings USING btree (team) NULLS NOT DISTINCT;

-- next statement
CREATE UNIQUE INDEX practice_helpers_user_id_practice_index ON public.practice_helpers USING btree (user_id, practice);

-- next statement
CREATE UNIQUE INDEX pull_requests_url_index ON public.pull_requests USING btree (url);

-- next statement
CREATE UNIQUE INDEX seats_agent_index ON public.seats USING btree (agent);

-- next statement
CREATE UNIQUE INDEX session_contexts_session_id_index ON public.session_contexts USING btree (session_id);

-- next statement
CREATE UNIQUE INDEX session_device_key ON public.session_devices USING btree (session_id, agent, source, device_key);

-- next statement
CREATE UNIQUE INDEX session_skills_session_id_list_index ON public.session_skills USING btree (session_id, list);

-- next statement
CREATE UNIQUE INDEX team_members_team_id_user_id_index ON public.team_members USING btree (team_id, user_id);

-- next statement
CREATE UNIQUE INDEX teams_lower_name_index ON public.teams USING btree (lower((name)::text));

-- next statement
CREATE UNIQUE INDEX turn_labels_session_id_started_at_index ON public.turn_labels USING btree (session_id, started_at);

-- next statement
CREATE UNIQUE INDEX users_email_index ON public.users USING btree (email);

-- next statement
CREATE UNIQUE INDEX users_tokens_context_token_index ON public.users_tokens USING btree (context, token);

-- next statement
CREATE STATISTICS public.events_call_id_stats ON (data ->> 'call_id'::text) FROM public.events;

-- next statement
ALTER TABLE ONLY public.annotations
    ADD CONSTRAINT annotations_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE SET NULL;

-- next statement
ALTER TABLE ONLY public.events
    ADD CONSTRAINT events_payload_id_fkey FOREIGN KEY (payload_id) REFERENCES public.otlp_payloads(id) ON DELETE CASCADE;

-- next statement
ALTER TABLE ONLY public.ingest_tokens
    ADD CONSTRAINT ingest_tokens_team_id_fkey FOREIGN KEY (team_id) REFERENCES public.teams(id) ON DELETE RESTRICT;

-- next statement
ALTER TABLE ONLY public.ingest_tokens
    ADD CONSTRAINT ingest_tokens_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE SET NULL;

-- next statement
ALTER TABLE ONLY public.instance_audit
    ADD CONSTRAINT instance_audit_actor_id_fkey FOREIGN KEY (actor_id) REFERENCES public.users(id) ON DELETE SET NULL;

-- next statement
ALTER TABLE ONLY public.metric_points
    ADD CONSTRAINT metric_points_payload_id_fkey FOREIGN KEY (payload_id) REFERENCES public.otlp_payloads(id) ON DELETE CASCADE;

-- next statement
ALTER TABLE ONLY public.person_page_views
    ADD CONSTRAINT person_page_views_viewer_id_fkey FOREIGN KEY (viewer_id) REFERENCES public.users(id) ON DELETE CASCADE;

-- next statement
ALTER TABLE ONLY public.practice_helpers
    ADD CONSTRAINT practice_helpers_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;

-- next statement
ALTER TABLE ONLY public.team_members
    ADD CONSTRAINT team_members_team_id_fkey FOREIGN KEY (team_id) REFERENCES public.teams(id) ON DELETE CASCADE;

-- next statement
ALTER TABLE ONLY public.team_members
    ADD CONSTRAINT team_members_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;

-- next statement
ALTER TABLE ONLY public.users_tokens
    ADD CONSTRAINT users_tokens_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;

-- next statement
REVOKE ALL ON FUNCTION public.refresh_geared_demo() FROM PUBLIC;


-- next statement
CREATE INDEX metric_points_session_id_index ON public.metric_points USING btree (session_id);

-- next statement
CREATE INDEX events_session_id_index ON public.events USING btree (session_id);

-- next statement
CREATE INDEX metric_points_payload_id_index ON public.metric_points USING btree (payload_id);

-- next statement
CREATE INDEX events_payload_id_index ON public.events USING btree (payload_id);

-- next statement
CREATE INDEX metric_points_measure_time_index ON public.metric_points USING btree (measure, "time");

-- next statement
CREATE INDEX events_kind_time_index ON public.events USING btree (kind, "time");

-- next statement
CREATE INDEX users_tokens_user_id_index ON public.users_tokens USING btree (user_id);

-- next statement
CREATE INDEX team_members_user_id_index ON public.team_members USING btree (user_id);

-- next statement
CREATE INDEX ingest_tokens_team_id_index ON public.ingest_tokens USING btree (team_id);

-- next statement
CREATE INDEX pull_requests_repo_author_kind_index ON public.pull_requests USING btree (repo, author_kind);

-- next statement
CREATE INDEX direct_deliveries_committed_at_index ON public.direct_deliveries USING btree (committed_at);

-- next statement
CREATE INDEX annotations_at_index ON public.annotations USING btree (at);

-- next statement
CREATE INDEX session_facts_session_id_index ON public.session_facts USING btree (session_id);

-- next statement
CREATE INDEX events_time_index ON public.events USING btree ("time");

-- next statement
CREATE INDEX events_kind_session_id_time_index ON public.events USING btree (kind, session_id, "time");

-- next statement
CREATE INDEX events_pull_request_url_index ON public.events USING btree (((data ->> 'url'::text))) WHERE ((kind)::text = 'pull_request'::text);

-- next statement
CREATE INDEX events_person_time_index ON public.events USING btree (COALESCE((attributes ->> 'user.email'::text), (attributes ->> 'user.account_id'::text), (attributes ->> 'user.id'::text)), "time");

-- next statement
CREATE INDEX metric_points_time_index ON public.metric_points USING btree ("time");

-- next statement
CREATE INDEX events_thread_link_index ON public.events USING btree ("time") WHERE ((kind IN ('subagent_start', 'subagent_stop')) AND ((data ->> 'own_session'::text) IS NOT NULL));

-- next statement
CREATE INDEX events_tool_result_call_id_index ON public.events USING btree (((data ->> 'call_id'::text))) WHERE ((kind)::text = 'tool_result'::text);

-- next statement
CREATE INDEX session_facts_root_index ON public.session_facts USING btree (root) WHERE (root IS NOT NULL);

-- next statement
CREATE INDEX rollup_queue_session_id_index ON public.rollup_queue USING btree (session_id);

-- next statement
CREATE INDEX session_hours_hour_index ON public.session_hours USING btree (hour);

-- next statement
CREATE INDEX session_hours_session_id_index ON public.session_hours USING btree (session_id);

-- next statement
CREATE INDEX session_hour_models_hour_index ON public.session_hour_models USING btree (hour);

-- next statement
CREATE INDEX session_hour_models_session_id_index ON public.session_hour_models USING btree (session_id);

-- next statement
CREATE INDEX session_hour_tools_hour_index ON public.session_hour_tools USING btree (hour);

-- next statement
CREATE INDEX session_hour_tools_session_id_index ON public.session_hour_tools USING btree (session_id);

-- next statement
CREATE INDEX session_hour_decisions_hour_index ON public.session_hour_decisions USING btree (hour);

-- next statement
CREATE INDEX session_hour_decisions_session_id_index ON public.session_hour_decisions USING btree (session_id);

-- next statement
CREATE INDEX session_turns_human_end_index ON public.session_turns USING btree (human_end);

-- next statement
CREATE INDEX session_turns_session_id_index ON public.session_turns USING btree (session_id);

-- next statement
CREATE INDEX session_spans_ended_at_index ON public.session_spans USING btree (ended_at);

-- next statement
CREATE INDEX session_spans_session_id_index ON public.session_spans USING btree (session_id);

-- next statement
CREATE INDEX session_savings_hour_index ON public.session_savings USING btree (hour);

-- next statement
CREATE INDEX session_savings_session_id_index ON public.session_savings USING btree (session_id);

-- next statement
CREATE INDEX session_days_day_index ON public.session_days USING btree (day);

-- next statement
CREATE INDEX session_days_session_id_index ON public.session_days USING btree (session_id);

-- next statement
CREATE INDEX turn_labels_person_index ON public.turn_labels USING btree (person);

-- next statement
CREATE INDEX session_skills_time_index ON public.session_skills USING btree ("time");

-- next statement
CREATE INDEX session_hour_tools_skill_hour_index ON public.session_hour_tools USING btree (hour) WHERE (tool = 'Skill'::text);

-- next statement
CREATE INDEX person_page_views_person_viewed_at_index ON public.person_page_views USING btree (person, viewed_at);

-- next statement
CREATE INDEX budget_changes_team_changed_at_index ON public.budget_changes USING btree (team, changed_at);

-- next statement
CREATE INDEX events_tool_failure_index ON public.events USING btree ("time") WHERE (((kind)::text = 'tool_result'::text) AND (((data ->> 'success'::text))::boolean = false));

-- next statement
CREATE INDEX session_hour_prompts_hour_index ON public.session_hour_prompts USING btree (hour);

-- next statement
CREATE INDEX session_hour_prompts_session_id_index ON public.session_hour_prompts USING btree (session_id);

-- next statement
CREATE INDEX events_team_lower_time_index ON public.events USING btree (lower((attributes ->> 'team.name'::text)), "time");

-- next statement
CREATE INDEX session_contexts_time_index ON public.session_contexts USING btree ("time");

-- next statement
CREATE INDEX ingest_tokens_user_id_index ON public.ingest_tokens USING btree (user_id);

-- next statement
CREATE INDEX events_human_decision_index ON public.events USING btree (session_id, "time") WHERE (((kind)::text = 'tool_decision'::text) AND ((data ->> 'decided_by'::text) = 'user'::text));

-- next statement
CREATE INDEX session_hour_health_session_id_hour_index ON public.session_hour_health USING btree (session_id, hour);

-- next statement
CREATE INDEX session_hour_health_hour_index ON public.session_hour_health USING btree (hour);

-- next statement
CREATE INDEX session_hour_sources_session_id_hour_index ON public.session_hour_sources USING btree (session_id, hour);

-- next statement
CREATE INDEX session_hour_sources_hour_index ON public.session_hour_sources USING btree (hour);

-- next statement
CREATE INDEX metric_points_temporality_time_index ON public.metric_points USING btree (temporality, "time") INCLUDE (measure, value, agent) WHERE (measure IS NOT NULL);

-- next statement
CREATE INDEX events_agent_source_time_index ON public.events USING btree (agent, source, "time") WHERE (agent IS NOT NULL);

-- next statement
CREATE INDEX rollup_changes_session_id_id_index ON public.rollup_changes USING btree (session_id, id);

-- next statement
CREATE INDEX events_session_id_time_index ON public.events USING btree (session_id, "time");

-- next statement
CREATE INDEX session_devices_time_index ON public.session_devices USING btree ("time");

-- next statement
CREATE INDEX maintenance_runs_finished_at_index ON public.maintenance_runs USING btree (finished_at);
-- next statement
INSERT INTO public.rollup_state (id) VALUES (1);
-- next statement
CREATE SCHEMA geared_demo;
-- next statement
SELECT public.refresh_geared_demo();
-- next statement
INSERT INTO public.schema_migrations (version, inserted_at) VALUES
  (20261125130830, now()),
  (20261125161359, now()),
  (20261125162615, now()),
  (20261125222720, now()),
  (20261125233248, now()),
  (20261126010753, now()),
  (20261126013735, now()),
  (20261126020811, now()),
  (20261126021153, now()),
  (20261126022205, now()),
  (20261126025242, now()),
  (20261126025723, now()),
  (20261126025759, now()),
  (20261126025814, now()),
  (20261126032323, now()),
  (20261126032748, now()),
  (20261126035407, now()),
  (20261126035409, now()),
  (20261126101148, now()),
  (20261126102426, now()),
  (20261126104148, now()),
  (20261126134437, now()),
  (20261126134816, now()),
  (20261126155408, now()),
  (20261126160040, now()),
  (20261126165608, now()),
  (20261126230251, now()),
  (20261126231641, now()),
  (20261127011745, now()),
  (20261127033230, now()),
  (20261127033621, now()),
  (20261127165533, now()),
  (20261127181504, now()),
  (20261127192837, now()),
  (20261127192839, now()),
  (20261127200309, now()),
  (20261127201349, now()),
  (20261128111647, now()),
  (20261128111649, now()),
  (20261130214441, now()),
  (20261130233423, now()),
  (20261201155513, now()),
  (20261201155712, now()),
  (20261201160004, now()),
  (20261201160525, now()),
  (20261201161200, now()),
  (20261201161202, now()),
  (20261202184254, now()),
  (20261202194537, now()),
  (20261202210611, now()),
  (20261203000929, now()),
  (20261203001920, now()),
  (20261203110540, now()),
  (20261203115432, now()),
  (20261203181605, now()),
  (20261203184646, now()),
  (20261203185912, now()),
  (20261204173413, now()),
  (20261204174756, now()),
  (20261204175050, now()),
  (20261222194258, now()),
  (20261222224539, now()),
  (20261222224547, now()),
  (20261222224601, now()),
  (20261222230757, now()),
  (20261223030004, now()),
  (20261223030052, now()),
  (20261223030401, now()),
  (20261226215433, now()),
  (20261226231301, now()),
  (20261226231320, now()),
  (20261227010251, now()),
  (20261227030710, now()),
  (20261227235911, now()),
  (20261228164208, now()),
  (20261228164209, now()),
  (20261228201111, now());
