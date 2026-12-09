defmodule Geared.Outcomes.ExternalTest do
  @moduledoc """
  Calls the public GitHub API without a token. GitHub allows 60 anonymous
  requests an hour, and one run makes 8. Run with `mix test --only external`.
  """

  # Not async: the tests change the GitHub config of the application.
  use ExUnit.Case, async: false

  alias Geared.Outcomes
  alias Geared.Outcomes.GitHub

  @moduletag :external

  setup do
    config = Application.get_env(:geared, :github)
    Application.put_env(:geared, :github, token: nil)
    on_exit(fn -> Application.put_env(:geared, :github, config) end)
  end

  test "fetch reads a merged pull request with its signals" do
    target = %{
      "url" => "https://github.com/elixir-nx/nx/pull/1904",
      "repo" => "elixir-nx/nx",
      "number" => 1904,
      "kind" => "human"
    }

    # The pull request, its commits, reviews and files, and the check runs
    # of its one commit: 5 requests.
    assert {:ok, attrs} = Outcomes.fetch(target)

    assert %{
             state: "merged",
             reviewers: ["josevalim"],
             test_files: true,
             ci_failed: true,
             rubber_stamp: true,
             author_kind: "human"
           } = attrs
  end

  test "the pull request list stops at the maximum, and a commit gives its pull requests" do
    assert {:ok, [_, _, _]} =
             GitHub.get_all("/repos/elixir-nx/nx/pulls", [state: "closed", per_page: 3], 3)

    assert {:ok, [%{"number" => 1904}]} =
             GitHub.get(
               "/repos/elixir-nx/nx/commits/68a7bb416c8073a52f92682cddf9cc32cd27a610/pulls"
             )
  end

  test "a missing repository is an HTTP error, and the sync does not run without a token" do
    assert {:error, {:http, 404}} = GitHub.get("/repos/elixir-nx/no-such-repo-for-geared")
    assert %{fetched: 0, errors: [{:github, :no_token}]} = Outcomes.sync()
  end
end
