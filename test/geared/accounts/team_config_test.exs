unless Application.compile_env(:geared, :cloud) do
  defmodule Geared.Accounts.TeamConfigTest do
    use Geared.DataCase, async: false

    import Geared.AccountsFixtures
    alias Geared.Accounts
    alias Geared.Accounts.TeamConfig

    @moduletag :tmp_dir
    setup %{tmp_dir: tmp} do
      admin = user_fixture(role: "admin")
      {:ok, path: Path.join(tmp, "teams.json"), admin: admin}
    end

    test "preview and apply agree, transfer admin first and preserve unmanaged fields", %{
      path: path,
      admin: admin
    } do
      member = user_fixture(teams: ["Old", "Keep"])
      other = user_fixture(teams: ["Old"])
      Accounts.add_member(admin, team_fixture("Old"))

      File.write!(
        path,
        JSON.encode!(%{
          teams: ["New", "KEEP"],
          users: [
            %{email: admin.email, role: "lead"},
            %{email: String.upcase(member.email), role: "admin", teams: ["new", "Keep"]}
          ]
        }) <> "\n"
      )

      preview = TeamConfig.sync!(path)
      assert Enum.map(preview, & &1.action) == [:create_team, :role, :role, :add, :remove]
      assert Accounts.get_user!(admin.id).role == "admin"
      assert Accounts.get_user!(member.id).role == "member"
      assert Enum.map(Accounts.list_teams(), & &1.name) == ["Keep", "Old"]

      assert TeamConfig.sync!(path, :apply) == preview
      assert %{role: "lead", teams: [%{name: "Old"}]} = Accounts.get_user!(admin.id)
      assert %{role: "admin", teams: teams} = Accounts.get_user!(member.id)
      assert Enum.sort(Enum.map(teams, & &1.name)) == ["Keep", "New"]
      assert %{role: "member", teams: [%{name: "Old"}]} = Accounts.get_user!(other.id)
      assert TeamConfig.sync!(path, :apply) == []
    end

    test "an explicit empty list removes memberships and preserves the role", %{
      path: path,
      admin: admin
    } do
      Accounts.add_member(admin, team_fixture("Old"))
      File.write!(path, JSON.encode!(%{teams: [], users: [%{email: admin.email, teams: []}]}))
      assert [%{action: :remove}] = TeamConfig.sync!(path, :apply)
      assert %{role: "admin", teams: []} = Accounts.get_user!(admin.id)
      assert [%{name: "Old"}] = Accounts.list_teams()
    end

    test "invalid files fail before any change", %{path: path, admin: admin} do
      entry = %{email: admin.email, role: "lead"}

      for {users, reason} <- [
            {[entry], ~r/one admin/},
            {[entry, %{entry | email: "unknown@example.com", role: "admin"}], ~r/Unknown user/},
            {[entry, %{entry | email: String.upcase(admin.email)}], ~r/Duplicate email/},
            {[%{entry | role: "owner"}], ~r/Use the role/},
            {[Map.put(entry, :team, [])], ~r/Specify only/},
            {[%{email: admin.email, teams: ["Missing"]}], ~r/Undeclared/},
            {[%{email: admin.email, teams: nil}], ~r/array/}
          ] do
        File.write!(path, JSON.encode!(%{teams: ["New"], users: users}))

        for mode <- [:dry_run, :apply] do
          assert_raise ArgumentError, reason, fn -> TeamConfig.sync!(path, mode) end
        end
      end

      assert Accounts.list_teams() == []
      assert Accounts.get_user!(admin.id).role == "admin"
    end

    test "rejects ambiguous or malformed input", %{path: path} do
      for json <- [
            ~s({"teams":["a","A"],"users":[]}),
            ~s({"teams":["bad name"],"users":[]}),
            ~s({"teams":[],"teams":["a"],"users":[]}),
            ~s({"teams":[],"users":[],"extras":[]}),
            ~s({"teams":[],"users":[]} trailing)
          ] do
        File.write!(path, json)
        assert_raise ArgumentError, fn -> TeamConfig.sync!(path) end
      end
    end
  end
end
