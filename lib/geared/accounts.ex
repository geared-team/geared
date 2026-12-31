defmodule Geared.Accounts do
  @moduledoc """
  People, teams and login.

  People log in with a magic link. There is no open registration: an admin
  invites each person by email. Secure setup requires a login from the start.
  """

  import Ecto.Query, warn: false
  import Geared.Analytics.Fragments, only: [person_sql: 1]
  alias Geared.{Instance, Repo}
  alias Geared.Activity.{Event, SessionFacts}

  alias Geared.Accounts.{IngestToken, PageView, PracticeHelper, Scope, Team, User}
  alias Geared.Accounts.{UserNotifier, UserToken}

  ## Scopes

  @doc "Only an instance without secure setup or users allows anonymous access."
  def scope_for(%User{} = user), do: Scope.for_user(user)
  def scope_for(nil), do: if(secure_setup?() or users?(), do: nil, else: Scope.open())

  def secure_setup?, do: Application.get_env(:geared, :secure_setup, false)

  def users?, do: Repo.exists?(User)

  ## Authorization

  @doc """
  Turns the scope of a request and the request params into analytics
  filters. Every page reads data through these filters, so this function
  is the one place that decides what a person may see.

  Every role reads the data of the whole org on the aggregate pages. Only
  the person pages differ: a member sees only their own person.

  `level` is `:team` for pages with aggregates, and `:person` for pages
  that show single people or sessions.

  - `teams`: the teams of the `team` param, else `:all`. The param holds
    one team or several teams with commas: `team=web,api`. When the org
    does not use teams (`teams?/0`), the param is ignored.
  - `chosen_teams`: the teams of the `team` param, or nil without one. A
    link to another page carries them (`GearedWeb.Filters`).
  - `person`: nil on a `:team` page. On a `:person` page, the `person`
    param, but a member always gets their own email, and asking for
    another person gives `:error`.
  - `agent`: the `agent` param.
  - `visible`: the people whom the scope may see on a person page. A
    member gets their own email. An admin, a lead and an install without
    people get `:all`.
  """
  def analytics_filters(%Scope{} = scope, params, level) when level in [:team, :person] do
    chosen = if teams?(), do: team_names(params["team"])

    with {:ok, person} <- person_filter(scope, blank(params["person"]), level) do
      {:ok,
       %{
         teams: chosen || :all,
         chosen_teams: chosen,
         person: person,
         agent: blank(params["agent"]),
         visible: visible(scope)
       }}
    end
  end

  @doc """
  The team names of a `team` param: `"web,api"` is `["web", "api"]`.
  Nil without a param or without a name.
  """
  def team_names(param) when is_binary(param) do
    case param |> String.split(",") |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == "")) do
      [] -> nil
      names -> Enum.uniq(names)
    end
  end

  def team_names(_param), do: nil

  defp visible(%Scope{role: "member", user: %User{email: email}}), do: [email]
  defp visible(%Scope{}), do: :all

  defp person_filter(_scope, _person, :team), do: {:ok, nil}

  defp person_filter(%Scope{role: "member", user: %User{email: own}}, person, :person),
    do: if(person in [nil, own], do: {:ok, own}, else: :error)

  defp person_filter(_scope, person, :person), do: {:ok, person}

  defp blank(value) when value in [nil, ""], do: nil
  defp blank(value) when is_binary(value), do: value
  defp blank(_value), do: nil

  ## People

  def get_user_by_email(email) when is_binary(email), do: Repo.get_by(User, email: email)

  def get_user!(id), do: Repo.get!(User, id) |> Repo.preload(:teams)

  def teammate_progress(%User{role: "admin"} = admin) do
    now = DateTime.utc_now()
    since = DateTime.add(now, -30, :day)

    events =
      from e in Event,
        where: e.time >= ^since and e.time < ^now,
        select: fragment("lower(?)", person_sql(e.attributes))

    Repo.one!(
      from u in User,
        where: u.id != ^admin.id,
        select: %{
          total: count(u.id),
          signed_in: count(u.confirmed_at),
          connected: filter(count(u.id), fragment("lower(?)", u.email) in subquery(events))
        }
    )
  end

  def list_users, do: Repo.all(from u in User, order_by: u.email, preload: :teams)

  def change_invite(attrs \\ %{}), do: User.invite_changeset(%User{}, attrs)

  @doc """
  Adds a person and sends them a magic link. `url_fun` builds the confirmation page URL. The invitation names `inviter`, the email of the admin.
  """
  def invite_user(attrs, url_fun, inviter \\ nil) when is_function(url_fun, 1) do
    with {:ok, user} <- %User{} |> User.invite_changeset(attrs) |> Repo.insert() do
      deliver_login_instructions(user, url_fun, inviter)
      {:ok, Repo.preload(user, :teams)}
    end
  end

  @doc "Uses the configured admin email only when the instance has no users."
  def ensure_admin(email) when is_binary(email), do: create_first_admin(String.trim(email))

  @doc """
  Adds the first person as an admin. Returns `{:error, :exists}` when a
  person exists. The table lock makes a second request wait for the first,
  so only one of two requests at the same time adds a person.
  """
  def create_first_admin(email) do
    Repo.transact(fn ->
      Repo.query!("LOCK TABLE users IN SHARE ROW EXCLUSIVE MODE")

      if users?(),
        do: {:error, :exists},
        else: %User{} |> User.invite_changeset(%{email: email, role: "admin"}) |> Repo.insert()
    end)
  end

  def admin?(nil), do: not secure_setup?() and not users?()

  def admin?(%User{id: id}),
    do: Repo.exists?(from u in User, where: u.id == ^id and u.role == "admin")

  def update_user_role(%User{} = user, role) do
    Repo.transact(fn ->
      if role != "admin", do: protect_last_admin(user)
      user |> User.role_changeset(role) |> Repo.update()
    end)
  end

  defp protect_last_admin(user) do
    admins =
      Repo.all(
        from u in User, where: u.role == "admin", order_by: u.id, lock: "FOR UPDATE", select: u.id
      )

    if admins == [user.id], do: Repo.rollback(:last_admin)
  end

  @doc """
  Removes a person and revokes their ingest tokens. The database removes
  the person from a token (`user_id`), so a token that is not revoked
  would become a token of the org. The lock on the person makes a new token
  of the person wait, and then fail on the foreign key.
  """
  def delete_user(%User{} = user, actor \\ nil) do
    Repo.transact(fn ->
      protect_last_admin(user)
      unless lock_actor(actor, []), do: Repo.rollback(:forbidden)
      Repo.all(from u in User, where: u.id == ^user.id, lock: "FOR UPDATE", select: u.id)

      revoke_user_tokens(user, actor)
      Instance.audit(actor, "Removed user #{user.id}")
      Repo.delete(user)
    end)
  end

  ## Teams

  def list_teams, do: Repo.all(from t in Team, order_by: t.name)

  @doc """
  Whether the org uses teams. The team filter and the team breakdowns show
  only then. The org uses teams when an admin made a team on the admin
  page, or added a person to a team. A team that the old setup page made
  for a token does neither, so it does not count.
  """
  def teams? do
    Repo.exists?(from t in Team, where: t.admin_made) or Repo.exists?(from(m in "team_members"))
  end

  def get_team!(id), do: Repo.get!(Team, id)

  def change_team(attrs \\ %{}), do: Team.changeset(%Team{}, attrs)

  @doc "Adds a team. Only the admin page adds teams, so the team counts for `teams?/0`."
  def create_team(attrs), do: %Team{admin_made: true} |> Team.changeset(attrs) |> Repo.insert()

  @doc """
  The team names in the data, for the Admin page while teams are off. The
  team and the person of a session are those of the rollups
  (`Geared.Rollups`): the OpenTelemetry values when the session has them.
  So a team made from a name gets the same sessions on every page.

  Names that differ only in case or in spaces at the ends are one row, and
  one team gets the data of all of them (`Geared.Analytics.Query.team_keys/1`).
  Each row has:

  - `spellings`: the names of the row as the data sends them, the most
    used first.
  - `name`: the name of a team with the same lower name that the old setup
    page made, else the first spelling that is a valid team name, or nil.
  - `people`: the number of people whose sessions carry the row.
  - `shared`: how many of those people also send under another row.
  - `last_seen`: the date of the newest event or session with the row.
  """
  def data_teams do
    sessions =
      from f in SessionFacts,
        group_by: f.session_id,
        select: %{
          team: coalesce(max(f.otel_team), max(f.team)),
          person: coalesce(max(f.otel_person), max(f.person)),
          first_at: min(f.first_at)
        }

    rows =
      from(s in subquery(sessions),
        where: fragment("btrim(?)", s.team) != "",
        group_by: [s.team, s.person],
        select: [s.team, s.person, type(max(s.first_at), :naive_datetime_usec)]
      )
      |> Repo.all()

    groups = Enum.group_by(rows, fn [team | _] -> team |> String.trim() |> String.downcase() end)

    rows_of_person =
      for {key, rows} <- groups, [_, person, _] <- rows, person, uniq: true, do: {person, key}

    groups_per_person = Enum.frequencies_by(rows_of_person, &elem(&1, 0))
    last_events = last_event_dates(Enum.map(rows, &hd/1))
    teams = Map.new(list_teams(), &{String.downcase(&1.name), &1.name})

    groups
    |> Enum.map(fn {key, rows} ->
      spellings =
        rows
        |> Enum.frequencies_by(&hd/1)
        |> Enum.sort_by(fn {spelling, n} -> {-n, spelling} end)
        |> Enum.map(&elem(&1, 0))

      people = for [_, person, _] <- rows, person, uniq: true, do: person

      %{
        spellings: spellings,
        name:
          teams[key] || spellings |> Enum.map(&String.trim/1) |> Enum.find(&valid_team_name?/1),
        people: length(people),
        shared: Enum.count(people, &(groups_per_person[&1] > 1)),
        last_seen:
          rows
          |> Enum.flat_map(fn [team, _, first_at] -> [first_at, last_events[team]] end)
          |> Enum.reject(&is_nil/1)
          |> Enum.max(NaiveDateTime, fn -> nil end)
          |> then(&(&1 && NaiveDateTime.to_date(&1)))
      }
    end)
    |> Enum.sort_by(&String.downcase(String.trim(hd(&1.spellings))))
  end

  # The time of the newest event of each team name, through the index on
  # the lower team name.
  defp last_event_dates(names) do
    latest =
      from e in Event,
        where: fragment("lower(?->>'team.name') = lower(?)", e.attributes, parent_as(:team).name),
        select: max(e.time)

    from(t in fragment("SELECT unnest(?::text[]) AS name", ^Enum.uniq(names)),
      as: :team,
      select: {t.name, subquery(latest)}
    )
    |> Repo.all()
    |> Map.new()
  end

  defp valid_team_name?(name), do: Team.changeset(%Team{}, %{name: name}).valid?

  @doc """
  Creates one team for each row of `data_teams/0` that has a valid name.
  A team that the old setup page made with the same lower name becomes an
  admin team and keeps its name. So `teams?/0` becomes true. Returns the
  number of teams.
  """
  def create_data_teams do
    now = DateTime.utc_now(:second)

    teams =
      for %{name: name} <- data_teams(),
          name,
          do: %{name: name, admin_made: true, inserted_at: now, updated_at: now}

    {count, _} =
      Repo.insert_all(Team, teams,
        on_conflict: {:replace, [:admin_made, :updated_at]},
        conflict_target: {:unsafe_fragment, "(lower(name))"}
      )

    count
  end

  @doc """
  Removes a team and its members. Its tokens stay valid without a team, so
  their agents keep sending data.
  """
  def delete_team(%Team{} = team) do
    Repo.transact(fn ->
      Repo.update_all(from(t in IngestToken, where: t.team_id == ^team.id), set: [team_id: nil])
      Repo.delete(team)
    end)
  end

  def add_member(%User{} = user, %Team{} = team) do
    Repo.insert_all("team_members", [%{user_id: user.id, team_id: team.id}],
      on_conflict: :nothing
    )

    :ok
  end

  def remove_member(%User{} = user, %Team{} = team) do
    Repo.delete_all(
      from m in "team_members", where: m.user_id == ^user.id and m.team_id == ^team.id
    )

    :ok
  end

  ## Helpers

  @doc "The practices that the user of the scope offers help with. None without a user."
  def helper_practices(%Scope{user: %User{id: id}}),
    do: Repo.all(from h in PracticeHelper, where: h.user_id == ^id, select: h.practice)

  def helper_practices(%Scope{}), do: []

  @doc """
  Adds (`true`) or removes (`false`) a practice that the user of the scope
  offers help with. The user always comes from the scope, so a person
  changes only their own entries. An unknown practice or a scope without
  a user gives `:error`.
  """
  def set_helper(%Scope{user: %User{id: id}}, practice, offer) when is_boolean(offer) do
    if practice in Enum.map(Geared.Analytics.Practices.all(), &elem(&1, 0)) do
      if offer do
        Repo.insert!(%PracticeHelper{user_id: id, practice: practice},
          on_conflict: :nothing,
          conflict_target: [:user_id, :practice]
        )
      else
        Repo.delete_all(
          from h in PracticeHelper, where: h.user_id == ^id and h.practice == ^practice
        )
      end

      :ok
    else
      :error
    end
  end

  def set_helper(%Scope{}, _practice, _offer), do: :error

  @doc """
  The people who offer help, as a map of practice to emails in name order.
  `teams` is `:all`, or the team names whose roster the helpers must be on.
  """
  def helpers(teams) do
    query =
      from h in PracticeHelper,
        join: u in assoc(h, :user),
        distinct: true,
        order_by: [h.practice, u.email],
        select: {h.practice, u.email}

    query =
      case Geared.Analytics.Query.team_keys(%{teams: teams}) do
        nil ->
          query

        keys ->
          from([h, u] in query,
            join: t in assoc(u, :teams),
            where: fragment("lower(?)", t.name) in ^keys
          )
      end

    query |> Repo.all() |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end

  ## Access log

  @doc """
  Logs a view of the person page of `person` by the user of the scope, when
  the user is someone other than the person. An install without people
  logs nothing.
  """
  def log_page_view(%Scope{user: %User{} = viewer}, person) do
    unless same_person?(viewer.email, person) do
      Repo.insert!(%PageView{
        person: String.downcase(person),
        viewer_id: viewer.id,
        viewed_at: DateTime.utc_now(:second)
      })
    end

    :ok
  end

  def log_page_view(%Scope{}, _person), do: :ok

  @doc "Whether two emails name the same person, in any case."
  def same_person?(a, b), do: String.downcase(a) == String.downcase(b)

  @doc "The views of the person page of `person` since `since`, newest first, as `%{viewer, viewed_at}`."
  def page_views(person, since) do
    Repo.all(
      from v in PageView,
        join: u in assoc(v, :viewer),
        where: v.person == ^String.downcase(person) and v.viewed_at >= ^since,
        order_by: [desc: v.viewed_at, desc: v.id],
        select: %{viewer: u.email, viewed_at: v.viewed_at}
    )
  end

  ## Ingest tokens

  def list_ingest_tokens do
    Repo.all(
      from t in IngestToken,
        order_by: [desc: t.inserted_at, desc: t.id],
        preload: [:team, :user]
    )
  end

  @doc """
  Adds a token for `owner`: nil for the org, a `%Team{}` or a `%User{}`.
  Returns `{:ok, token, record}`: the clear text token exists only in this
  return value.
  """
  def create_ingest_token(owner, attrs, actor \\ nil) do
    {token, changeset} = IngestToken.build(owner, attrs)

    result =
      Repo.transact(fn ->
        with {:ok, record} <- Repo.insert(changeset) do
          Instance.audit(actor, "Created ingestion token #{record.id}")
          {:ok, record}
        end
      end)

    with {:ok, record} <- result do
      {:ok, token, Repo.preload(record, [:team, :user])}
    end
  end

  @doc """
  Adds a token of the person of `scope`, as `create_ingest_token/2`. The
  first token turns token checks on for everyone, so only an admin can make
  it: a member gets `{:error, :no_tokens}` while no token exists. A scope
  without a person (`Scope.open/0`) gets `{:error, :no_user}`.
  """
  def create_own_ingest_token(%Scope{user: nil}, _attrs), do: {:error, :no_user}

  def create_own_ingest_token(%Scope{user: %User{} = user}, attrs) do
    if user.role == "admin" or ingest_tokens?(),
      do: create_ingest_token(user, attrs, user),
      else: {:error, :no_tokens}
  end

  @doc "The tokens of the person of `scope`, also the revoked ones."
  def list_own_ingest_tokens(%Scope{user: nil}), do: []

  def list_own_ingest_tokens(%Scope{user: %User{id: user_id}}) do
    Repo.all(
      from t in IngestToken,
        where: t.user_id == ^user_id,
        order_by: [desc: t.inserted_at, desc: t.id]
    )
  end

  def active_ingest_token?, do: Repo.exists?(from t in IngestToken, where: is_nil(t.revoked_at))

  @doc "Whether an ingest token was ever made. Revoked tokens count."
  def ingest_tokens?, do: Repo.exists?(IngestToken)

  def revoke_ingest_token(id, actor \\ nil) do
    revoke_tokens(from(t in IngestToken, where: t.id == ^id), actor)
  end

  def revoke_user_tokens(%User{} = user, actor) do
    revoke_tokens(from(t in IngestToken, where: t.user_id == ^user.id), actor,
      prefix: Ecto.get_meta(user, :prefix)
    )
  end

  @doc "Returns the number of active tokens that the person revoked."
  def revoke_own_ingest_token(%Scope{user: %User{} = user}, id) do
    revoke_tokens(from(t in IngestToken, where: t.id == ^id and t.user_id == ^user.id), user)
  end

  defp revoke_tokens(query, actor, opts \\ []) do
    {:ok, count} =
      Repo.transact(fn ->
        if lock_actor(actor, opts) do
          active = from t in query, where: is_nil(t.revoked_at), select: t.id

          {count, ids} =
            Repo.update_all(active, [set: [revoked_at: DateTime.utc_now(:second)]], opts)

          Enum.each(ids, &Instance.audit(actor, "Revoked ingestion token #{&1}", opts))
          {:ok, count}
        else
          {:ok, 0}
        end
      end)

    count
  end

  def record_export(%Scope{demo?: true}, _name), do: {:ok, :sample}

  def record_export(%Scope{user: actor}, name) do
    Repo.transact(fn ->
      if lock_actor(actor, []) do
        {:ok, Instance.audit(actor, "Started CSV export for #{name}")}
      else
        {:error, :forbidden}
      end
    end)
  end

  defp lock_actor(nil, _opts), do: true

  defp lock_actor(actor, opts) do
    Repo.one(
      from(u in User,
        where: u.id == ^actor.id and u.role == ^actor.role,
        select: true,
        lock: "FOR SHARE"
      ),
      opts
    )
  end

  @doc """
  The attributes that an ingest request sets on every row, from its bearer
  token (`Geared.Ingest`). They win over the attributes that the agent
  sends.

  - An org token gives `{:ok, %{}}`, a team token `{:ok, %{"team.name" =>
    name}}` and a person token `{:ok, %{"user.email" => email}}`.
  - A missing token gives `:error` if secure setup is on or a token exists, even a revoked one.
  - An unknown or revoked token gives `:error`.

  A valid token also gets `last_used_at`, at most once in 5 minutes, because
  an agent sends a request every few seconds.
  """
  def ingest_stamp(token) do
    with {:ok, _id, stamp} <- authenticate_ingest(token), do: {:ok, stamp}
  end

  @doc "Returns the organization and stamp after the token passes authentication in its own schema."
  def authenticate_ingest(token) do
    with {:ok, id} <- IngestToken.route(token),
         {:ok, stamp} <- Geared.Tenant.run(id, fn -> lookup_stamp(token) end) do
      {:ok, id, stamp}
    end
  end

  defp lookup_stamp(nil),
    do: if(secure_setup?() or ingest_tokens?(), do: :error, else: {:ok, %{}})

  defp lookup_stamp(token) when is_binary(token) do
    from(t in IngestToken,
      left_join: team in assoc(t, :team),
      left_join: user in assoc(t, :user),
      where: t.token_hash == ^IngestToken.hash(token) and is_nil(t.revoked_at),
      select: {t.id, t.last_used_at, team.name, user.email}
    )
    |> Repo.one()
    |> case do
      nil ->
        :error

      {id, last_used_at, team, email} ->
        touch(id, last_used_at)

        {:ok,
         for({k, v} <- [{"team.name", team}, {"user.email", email}], v, into: %{}, do: {k, v})}
    end
  end

  # The WHERE repeats the check, so two requests at the same time write once.
  defp touch(id, last_used_at) do
    now = DateTime.utc_now(:second)
    stale = DateTime.add(now, -300)

    if is_nil(last_used_at) or DateTime.compare(last_used_at, stale) != :gt do
      Repo.update_all(
        from(t in IngestToken,
          where: t.id == ^id and (is_nil(t.last_used_at) or t.last_used_at <= ^stale)
        ),
        set: [last_used_at: now]
      )
    end
  end

  ## Session

  @doc "Generates a session token."
  def generate_user_session_token(user) do
    {token, user_token} = UserToken.build_session_token(user)
    Repo.insert!(user_token)
    token
  end

  @doc """
  Gets the user with the given signed token.

  If the token is valid `{user, token_inserted_at}` is returned, otherwise `nil` is returned.
  """
  def get_user_by_session_token(token) do
    {:ok, query} = UserToken.verify_session_token_query(token)
    Repo.one(query)
  end

  @doc "Gets the user with the given magic link token."
  def get_user_by_magic_link_token(token) do
    with {:ok, query} <- UserToken.verify_magic_link_token_query(token),
         {user, _token} <- Repo.one(query) do
      user
    else
      _ -> nil
    end
  end

  @doc """
  Logs the user in by magic link.

  The first login confirms the user and expires all their tokens. A later
  login expires only the magic link.
  """
  def login_user_by_magic_link(token) do
    with {:ok, query} <- UserToken.verify_magic_link_token_query(token) do
      Repo.transact(fn ->
        case Repo.one(lock(query, "FOR UPDATE")) do
          {%User{confirmed_at: nil} = user, _token} ->
            with {:ok, user} <- Repo.update(User.confirm_changeset(user)) do
              {_, expired} =
                Repo.delete_all(from t in UserToken, where: t.user_id == ^user.id, select: t)

              {:ok, {user, expired}}
            end

          {user, token} ->
            Repo.delete!(token)
            {:ok, {user, []}}

          nil ->
            {:error, :not_found}
        end
      end)
    else
      :error -> {:error, :not_found}
    end
  end

  @doc "Delivers the magic link login instructions to the given user."
  def deliver_login_instructions(%User{} = user, magic_link_url_fun, inviter \\ nil)
      when is_function(magic_link_url_fun, 1) do
    with {:ok, sender, options} <- UserNotifier.delivery() do
      url = login_url(magic_link_url_fun.("confirm"), user, "login")
      UserNotifier.deliver_login_instructions(user, url, inviter, {sender, options})
    end
  end

  def list_admin_emails do
    Repo.all(from u in User, where: u.role == "admin", order_by: u.email, select: u.email)
  end

  @doc "Issues a private link for the specified admin or the only admin on the server."
  def recover_admin(email) do
    admins =
      from u in User, where: u.role == "admin", order_by: u.id, limit: 2, lock: "FOR UPDATE"

    candidates = if is_nil(email), do: admins, else: where(admins, [u], u.email == ^email)

    Repo.transact(fn ->
      case Repo.all(candidates) do
        [] when is_nil(email) ->
          {:error, :no_admin}

        [] ->
          {:error, :not_admin}

        [_, _] ->
          {:error, :multiple_admins}

        [user] ->
          Repo.delete_all(
            from t in UserToken, where: t.user_id == ^user.id and t.context == "recovery"
          )

          Instance.audit(nil, "Issued a recovery link for admin ID #{user.id}")
          {:ok, login_url(Instance.base_url() <> "/users/log-in/confirm", user, "recovery")}
      end
    end)
  end

  # Phoenix logs the request path and filters the secret parameter.
  defp login_url(page, user, context) do
    {token, row} = UserToken.build_email_token(user, context)
    Repo.insert!(row)
    page <> "?secret=" <> token
  end

  @doc "Deletes the signed token with the given context."
  def delete_user_session_token(token) do
    Repo.delete_all(from(UserToken, where: [token: ^token, context: "session"]))
    :ok
  end
end
