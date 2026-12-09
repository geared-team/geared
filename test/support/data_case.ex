defmodule Geared.DataCase do
  @moduledoc """
  This module defines the setup for tests requiring
  access to the application's data layer.

  You may define functions here to be used as helpers in
  your tests.

  Finally, if the test case interacts with the database,
  we enable the SQL sandbox, so changes done to the database
  are reverted at the end of every test. If you are using
  PostgreSQL, you can even run database tests asynchronously
  by setting `use Geared.DataCase, async: true`, although
  this option is not recommended for other databases.

  An async module that inserts pull requests or session contexts (a hook
  with `geared_context`) sets `group: :shared_keys`. Async tests share
  pull request URLs and session ids, and a test transaction never
  commits. Two tests that insert the same key at the same time wait on
  each other in the unique index until the end of a test, and two tests
  that insert two keys in opposite order end in a deadlock, for example a
  session context and a hook row of the same session. ExUnit runs the
  modules of one group one at a time, and next to the other async
  modules, so no test waits on another. A module has one group, so both
  kinds of key share it.

  An async module that calls `Geared.Rollups.run/0`, `reprice/0` or
  `backfill/0` sets `group: :rollup_lock`. They take one advisory lock for
  the whole database, and a test that does not get it sees 0 sessions.
  """

  use ExUnit.CaseTemplate

  using do
    quote do
      alias Geared.Repo

      import Ecto
      import Ecto.Changeset
      import Ecto.Query
      import Geared.DataCase
    end
  end

  setup tags do
    Geared.DataCase.setup_sandbox(tags)
    :ok
  end

  @doc """
  Sets up the sandbox based on the test tags.
  """
  def setup_sandbox(tags) do
    pid = Ecto.Adapters.SQL.Sandbox.start_owner!(Geared.Repo, shared: not tags[:async])
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.stop_owner(pid) end)
  end

  @doc """
  Sets the minimum number of human turns of a cell of interaction classes
  (`Geared.Analytics.TurnClasses.min_turns/0`) for one test. It is a global
  setting, so only a test module with `async: false` may call it.
  """
  def min_turns(turns) do
    before = Application.get_env(:geared, :min_turns)
    Application.put_env(:geared, :min_turns, turns)
    on_exit(fn -> Application.put_env(:geared, :min_turns, before) end)
  end

  @doc """
  A helper that transforms changeset errors into a map of messages.

      assert {:error, changeset} = Accounts.create_user(%{password: "short"})
      assert "password is too short" in errors_on(changeset).password
      assert %{password: ["password is too short"]} = errors_on(changeset)

  """
  def errors_on(changeset) do
    Ecto.Changeset.traverse_errors(changeset, fn {message, opts} ->
      Regex.replace(~r"%{(\w+)}", message, fn _, key ->
        opts |> Keyword.get(String.to_existing_atom(key), key) |> to_string()
      end)
    end)
  end
end
