unless Application.compile_env(:geared, :cloud) do
  defmodule Geared.Demo do
    @moduledoc "Builds a single daily sample workspace outside the installation's data."
    import Ecto.Query
    alias Geared.{Repo, Rollups, Tenant}

    def ensure_pool! do
      unless Process.whereis(__MODULE__.Pool) do
        parameters = Keyword.put(Repo.config()[:parameters] || [], :search_path, "geared_demo")

        opts = [
          name: __MODULE__.Pool,
          parameters: parameters,
          pool_size: 4,
          pool: DBConnection.ConnectionPool
        ]

        child = Supervisor.child_spec({Repo, opts}, id: __MODULE__.Pool)

        case Supervisor.start_child(Geared.Supervisor, child) do
          {:ok, _} -> :ok
          {:error, {:already_started, _}} -> :ok
          {:error, reason} -> raise "Cannot start the sample workspace: #{inspect(reason)}"
        end
      end
    end

    def ready? do
      Tenant.run(:demo, fn -> Repo.one!(state()) == Date.utc_today() end)
    end

    defp state do
      from d in "demo_state",
        where: d.id == 1 and fragment("current_schema() = 'geared_demo'"),
        select: type(d.generated_on, :date)
    end

    def prepare do
      Tenant.run(:demo, fn ->
        Repo.transact(
          fn ->
            generated = Repo.one!(lock(state(), "FOR UPDATE"), timeout: :timer.minutes(3))
            today = Date.utc_today()

            if generated != today do
              if generated do
                Repo.one!(from d in "demo_state", select: fragment("geared_demo.reset_data()"))
              end

              Rollups.upgrade()
              Rollups.initialize_signals()
              Geared.Demo.Seed.load!()
              refresh()
              {1, _} = Repo.update_all("demo_state", set: [generated_on: today])
            end

            {:ok, :ready}
          end,
          timeout: :timer.minutes(4)
        )
      end)
    end

    defp refresh do
      if Rollups.run(64) > 0, do: refresh(), else: :ok
    end
  end
end
