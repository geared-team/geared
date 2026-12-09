defmodule Geared.Release do
  @moduledoc """
  Used for executing DB release tasks when run in production without Mix
  installed.
  """
  @app :geared

  def migrate do
    load_app()

    for repo <- repos() do
      {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :up, all: true))
    end
  end

  # The first query of a release task waits in the pool queue while the
  # first connection opens, which can take 40 s or more on a small managed
  # database. The default queue limits drop it after a few seconds, so the
  # task fails. The pool drops a request that waited twice `queue_target`.
  # One connection attempt takes up to 120 s (`connect_timeout` and
  # `handshake_timeout` in `config/runtime.exs`), and the backoff before
  # the next attempt is up to 30 s, so 300 s covers two whole attempts.
  # Only the release tasks (migrate and rollback) get the longer wait: the
  # app keeps the default limits, so a page fails fast when the database
  # is down.
  defp patient(repo) do
    config = Application.get_env(@app, repo, [])
    patient = Keyword.merge(config, queue_target: 150_000, queue_interval: 300_000)
    Application.put_env(@app, repo, patient)
  end

  def rollback(repo, version) do
    load_app()
    {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :down, to: version))
  end

  defp repos do
    Application.fetch_env!(@app, :ecto_repos)
  end

  defp load_app do
    # Many platforms require SSL when connecting to the database
    Application.ensure_all_started(:ssl)
    Application.ensure_loaded(@app)
    Enum.each(repos(), &patient/1)
  end
end
