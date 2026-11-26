defmodule Geared.Outcomes.DeploymentsExternalTest do
  # Calls the public GitHub API without a token: 4 requests of the 60 that
  # GitHub allows each hour. Run it with `mix test --only external`.
  use ExUnit.Case, async: false

  alias Geared.Outcomes.Deployments

  @moduletag :external
  @repo "elixir-lang/elixir-lang.github.com"
  @direct "eea40630ecc09b2190ae145dae05fac8344c5a55"

  setup do
    saved = Application.get_env(:geared, :github)
    Application.put_env(:geared, :github, anonymous: true)
    on_exit(fn -> Application.put_env(:geared, :github, saved) end)
  end

  test "reads the default branch, deployments, statuses and pull requests of a public repository" do
    assert {:ok, branch} = Deployments.branch_commits(@repo, ~U[2026-11-01 00:00:00Z])

    assert %{"parents" => [%{"sha" => "e4d0d571d9" <> _}]} =
             Enum.find(branch, &(&1["sha"] == @direct))

    # GitHub matches the environment name without regard to case.
    assert {:ok, deployments} = Deployments.deployments(@repo, "GitHub-Pages", 100)

    assert Enum.any?(
             deployments,
             &(&1["id"] == 7_968_206_623 and &1["environment"] == "github-pages")
           )

    assert {:ok, statuses} = Deployments.statuses(@repo, 7_968_206_623)
    assert Deployments.deployment_state(statuses).succeeded_at == ~U[2026-11-21 19:24:59Z]

    assert {:ok, []} = Deployments.pulls(@repo, @direct)
  end
end
