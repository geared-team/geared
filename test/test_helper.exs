# Tests tagged :external call real services: Slack and the public GitHub
# API. Run them with `mix test --include external`.
ExUnit.configure(exclude: [:external])
ExUnit.start()
Ecto.Adapters.SQL.Sandbox.mode(Geared.Repo, :manual)
