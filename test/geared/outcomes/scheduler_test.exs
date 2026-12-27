defmodule Geared.Outcomes.SchedulerTest do
  use ExUnit.Case, async: true

  alias Geared.Outcomes.Scheduler

  test "disabled scheduling does not start a worker" do
    assert Scheduler.start_link([]) == :ignore
  end
end
