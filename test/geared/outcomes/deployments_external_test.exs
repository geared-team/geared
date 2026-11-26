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
    Application.put_env(:geared, :github, token: nil)
    on_exit(fn -> Application.put_env(:geared, :github, saved) end)
  end

  test "reads the default branch, deployments, statuses and pull requests of a public repository" do
    assert {:ok, branch} = Deployments.branch_commits(@repo, ~U[2026-11-01 00:00:00Z])

    assert %{"parents" => [%{"sha" => "e4d0d571d9" <> _}]} =
             Enum.find(branch, &(&1["sha"] == @direct))

    # GitHub matches the environment name without regard to case.
    assert {:ok, [newest | _] = deployments} =
             Deployments.deployments(@repo, "GitHub-Pages", 100)

    assert Enum.all?(deployments, &Deployments.production?(&1["environment"], ["github-pages"]))
    assert %{"id" => id, "sha" => <<_::binary-size(40)>>, "created_at" => _} = newest

    # The state is the newest status, and the production time is the time
    # of the success status, whatever came after it.
    assert {:ok, [latest | _] = statuses} = Deployments.statuses(@repo, id)
    state = Deployments.deployment_state(statuses)
    assert state.state == latest["state"]

    case Enum.find(statuses, &(&1["state"] == "success")) do
      nil -> assert state.succeeded_at == nil
      success -> assert DateTime.to_iso8601(state.succeeded_at) == success["created_at"]
    end

    assert {:ok, []} = Deployments.pulls(@repo, @direct)
  end
end
