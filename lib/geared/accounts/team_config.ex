unless Application.compile_env(:geared, :cloud) do
  defmodule Geared.Accounts.TeamConfig do
    @moduledoc """
    Previews or applies Community team memberships and roles for existing accounts.
    See docs/team-config.md for the JSON format and release commands.
    """

    alias Geared.{Accounts, Repo}
    alias Geared.Accounts.User

    def run!(path, mode \\ :dry_run) when mode in [:dry_run, :apply] do
      :ok = Application.ensure_loaded(:geared)
      {:ok, _} = Application.ensure_all_started(:ssl)
      {:ok, changes, _} = Ecto.Migrator.with_repo(Repo, fn _ -> sync!(path, mode) end)
      IO.puts(JSON.encode!(%{mode: mode, changes: changes}))
    end

    def sync!(path, mode \\ :dry_run) when mode in [:dry_run, :apply] do
      {names, entries} = path |> File.read!() |> decode!()

      {:ok, changes} =
        Repo.transact(fn ->
          if mode == :apply do
            Repo.query!("LOCK TABLE users, teams, team_members IN SHARE ROW EXCLUSIVE MODE")
          end

          accounts = Accounts.list_users()
          unique!(Enum.map(accounts, & &1.email), "account email")
          users = Map.new(accounts, &{String.downcase(&1.email), &1})
          teams = Map.new(Accounts.list_teams(), &{String.downcase(&1.name), &1})
          missing = for name <- names, not Map.has_key?(teams, String.downcase(name)), do: name
          declared = Map.new(names, &{String.downcase(&1), &1})
          changes = Enum.flat_map(entries, &user_changes!(&1, users, declared))

          roles =
            for %{action: :role} = change <- changes, into: %{}, do: {change.email, change.to}

          unless Enum.any?(accounts, fn u -> Map.get(roles, u.email, u.role) == "admin" end) do
            raise ArgumentError, "Keep at least one admin."
          end

          changes = Enum.sort_by(changes, &(&1[:to] != "admin"))

          if mode == :apply do
            teams = Enum.reduce(missing, teams, &create_team!/2)
            Enum.each(changes, &apply_change!(&1, users, teams))
          end

          creates = Enum.map(missing, &%{action: :create_team, team: &1})
          {:ok, creates ++ changes}
        end)

      changes
    end

    defp decode!(json) do
      case JSON.decode(json, nil, object_finish: &object!/2) do
        {%{"teams" => teams, "users" => users} = config, nil, ""}
        when map_size(config) == 2 and is_list(users) ->
          validate_teams!(teams)
          emails = Enum.map(users, &validate_user!/1)
          unique!(emails, "email")
          {teams, users}

        _ ->
          raise ArgumentError, "Use a JSON object with teams and users arrays."
      end
    end

    defp object!(pairs, acc) do
      object = Map.new(pairs)
      if map_size(object) != length(pairs), do: raise(ArgumentError, "Duplicate JSON key.")
      {object, acc}
    end

    defp validate_user!(%{"email" => email} = entry) when is_binary(email) and email != "" do
      if map_size(entry) == 1 or Map.keys(entry) -- ~w(email role teams) != [] do
        raise ArgumentError, "Specify only email and at least one of role or teams."
      end

      if Map.has_key?(entry, "role") and entry["role"] not in User.roles() do
        raise ArgumentError, "Use the role admin, lead or member for #{inspect(email)}."
      end

      if Map.has_key?(entry, "teams"), do: validate_teams!(entry["teams"])
      email
    end

    defp validate_user!(_), do: raise(ArgumentError, "Each user needs an email address.")

    defp validate_teams!(names) when is_list(names) do
      Enum.each(names, fn name ->
        unless is_binary(name) and name == String.trim(name) and
                 Accounts.change_team(%{name: name}).valid? do
          raise ArgumentError, "Invalid team name: #{inspect(name)}."
        end
      end)

      unique!(names, "team name")
    end

    defp validate_teams!(_), do: raise(ArgumentError, "Use an array of team names.")

    defp unique!(values, label) do
      if length(Enum.uniq_by(values, &String.downcase/1)) != length(values) do
        raise ArgumentError, "Duplicate #{label}."
      end
    end

    defp user_changes!(entry, users, declared) do
      email = entry["email"]

      user =
        users[String.downcase(email)] || raise ArgumentError, "Unknown user: #{inspect(email)}."

      role = Map.get(entry, "role", user.role)

      roles =
        if role == user.role,
          do: [],
          else: [%{action: :role, email: user.email, from: user.role, to: role}]

      current = Map.new(user.teams, &{String.downcase(&1.name), &1.name})

      target =
        if names = entry["teams"] do
          Map.new(names, fn name ->
            key = String.downcase(name)
            {key, declared[key] || raise(ArgumentError, "Undeclared team: #{inspect(name)}.")}
          end)
        else
          current
        end

      adds =
        for {key, name} <- target,
            not Map.has_key?(current, key),
            do: %{action: :add, email: user.email, team: name}

      removes =
        for {key, name} <- current,
            not Map.has_key?(target, key),
            do: %{action: :remove, email: user.email, team: name}

      roles ++ adds ++ removes
    end

    defp create_team!(name, teams) do
      {:ok, team} = Accounts.create_team(%{name: name})
      Map.put(teams, String.downcase(name), team)
    end

    defp apply_change!(%{action: :role, email: email, to: role}, users, _) do
      {:ok, _} = Accounts.update_user_role(Map.fetch!(users, String.downcase(email)), role)
    end

    defp apply_change!(change, users, teams) do
      user = Map.fetch!(users, String.downcase(change.email))
      team = Map.fetch!(teams, String.downcase(change.team))

      case change.action do
        :add -> Accounts.add_member(user, team)
        :remove -> Accounts.remove_member(user, team)
      end
    end
  end
end
