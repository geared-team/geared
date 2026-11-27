defmodule Geared.Outcomes.SchedulerTest do
  use ExUnit.Case, async: true

  alias Geared.Outcomes.Scheduler

  test "the GitHub sync runs only with a token and when it is not turned off" do
    assert Scheduler.run?([], "ghp_token")
    refute Scheduler.run?([], nil)
    refute Scheduler.run?([enabled: false], "ghp_token")

    # The test configuration turns it off, so no test calls GitHub.
    assert Scheduler.start_link([]) == :ignore
  end
end
