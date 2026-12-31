defmodule Geared.Mix do
  @moduledoc false

  def start_without_schedulers do
    Mix.Task.run("app.config")
    Application.put_env(:geared, Geared.Notify.Scheduler, enabled: false)
    Application.put_env(:geared, Geared.Outcomes.Scheduler, enabled: false)
    Mix.Task.run("app.start")
  end
end
