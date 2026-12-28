# Synthetic demo data: 4 teams, 22 people and 28 days of Claude Code,
# Codex and Cursor sessions, sent through the same ingest paths as real data
# (OpenTelemetry and agent hooks), plus GitHub pull request rows,
# three changes for the changes page and direct pushes.
#
# About 15% of the sessions are autonomous (claude -p, codex exec). ana runs
# 4 to 6 sessions in parallel. marco often works in the evening and on
# weekends, and has some days with more than 10 agent hours. felix, iris,
# jun and omar stopped two weeks ago.
#
# Every number here is made up. Use a separate database:
#
#     GEARED_DEV_DB=geared_demo mix ecto.create
#     GEARED_DEV_DB=geared_demo mix ecto.migrate
#     GEARED_DEV_DB=geared_demo mix run priv/repo/demo_seeds.exs

Geared.Demo.Seed.load_standalone!()
IO.puts("Seeded synthetic demo data.")
