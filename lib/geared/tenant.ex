defmodule Geared.Tenant do
  @moduledoc "Scopes work to the selected organization. The original installation uses the default repository."

  if Application.compile_env(:geared, :cloud) do
    require Logger
    alias Geared.Repo
    alias GearedCloud.Storage

    def id, do: Process.get(__MODULE__)

    def select(id) do
      Storage.connect(id)
      previous = Process.put(__MODULE__, id)

      if previous && previous != id && previous not in Process.get(:pinned_orgs, []),
        do: Storage.release(previous)

      :ok
    end

    def run(id, fun) do
      previous = id()
      repo = Repo.get_dynamic_repo()
      pinned = Process.get(:pinned_orgs, [])
      Process.put(:pinned_orgs, [previous | pinned])

      try do
        if id != previous, do: select(id)
        fun.()
      after
        Process.put(:pinned_orgs, pinned)

        if id() != previous do
          current = Process.put(__MODULE__, previous)
          if current && current not in pinned, do: Storage.release(current)
          Storage.restore(previous)
        end

        Repo.put_dynamic_repo(repo)
      end
    end

    def each(fun) do
      for org <- [nil | Storage.ids()], reduce: [] do
        results ->
          try do
            [run(org, fun) | results]
          rescue
            e ->
              Logger.error("Organization #{inspect(org)} job failed: #{inspect(e.__struct__)}")
              results
          end
      end
    end
  else
    alias Geared.Repo

    def id, do: if(Repo.get_dynamic_repo() == Geared.Demo.Pool, do: :demo)

    def select(:demo) do
      Geared.Demo.ensure_pool!()
      Repo.put_dynamic_repo(Geared.Demo.Pool)
    end

    def select(nil), do: Repo.put_dynamic_repo(Repo)

    def run(id, fun) do
      previous = Repo.get_dynamic_repo()

      try do
        if id != id(), do: select(id)
        fun.()
      after
        Repo.put_dynamic_repo(previous)
      end
    end

    def each(fun), do: [run(nil, fun)]
  end

  def wrap(fun) when is_function(fun, 0) do
    org = id()
    fn -> run(org, fun) end
  end

  def wrap(fun) when is_function(fun, 1) do
    org = id()
    fn arg -> run(org, fn -> fun.(arg) end) end
  end
end
