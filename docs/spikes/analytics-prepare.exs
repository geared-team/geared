alias Geared.{Repo, Rollups}
true = Repo.config()[:database] == System.fetch_env!("DBNAME")

true =
  Mix.env() == :test and String.starts_with?(System.fetch_env!("MIX_TEST_PARTITION"), "study")

{:ok, _} =
  Repo.start_link(
    name: PrepRepo,
    pool: DBConnection.ConnectionPool,
    timeout: :infinity,
    pool_size: 2,
    parameters: [jit: "off", work_mem: "64MB", random_page_cost: "1.1"]
  )

Repo.put_dynamic_repo(PrepRepo)
started = System.monotonic_time(:second)

Enum.reduce_while(1..500, 0, fn i, n ->
  count = Rollups.run(String.to_integer(System.get_env("BATCH", "5000")))

  IO.inspect({i, count, n + count, System.monotonic_time(:second) - started},
    label: "batch,size,total,seconds"
  )

  if count == 0, do: {:halt, n}, else: {:cont, n + count}
end)

[[0]] =
  Repo.query!(
    "SELECT (SELECT count(*) FROM rollup_queue) + (SELECT count(*) FROM rollup_changes)"
  ).rows

Repo.query!("VACUUM ANALYZE", [], timeout: :infinity)
IO.puts("READY")
