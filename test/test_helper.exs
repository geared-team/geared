# Tests tagged :external use real services, such as Slack. Run them with
# `mix test --include external`.
ExUnit.configure(exclude: [:external])
ExUnit.start()
Ecto.Adapters.SQL.Sandbox.mode(Geared.Repo, :manual)
