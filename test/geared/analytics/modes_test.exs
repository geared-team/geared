defmodule Geared.Analytics.ModesTest do
  use Geared.DataCase, async: true, group: :shared_keys

  alias Geared.{Fixtures, Ingest}
  alias Geared.Analytics.Modes

  describe "classify/1" do
    test "a person signal wins over a headless marker" do
      assert Modes.classify(%{headless: true, human_seconds: 0.5, hand_decisions: 0}) ==
               :interactive

      assert Modes.classify(%{headless: true, human_seconds: 0, hand_decisions: 1}) ==
               :interactive
    end

    test "a headless marker without a person signal is autonomous" do
      assert Modes.classify(%{headless: true, human_seconds: 0, hand_decisions: 0}) ==
               :autonomous
    end

    test "no signal is interactive" do
      assert Modes.classify(%{headless: false, human_seconds: 0, hand_decisions: 0}) ==
               :interactive
    end
  end

  describe "of/1 with synthetic fixtures" do
    test "claude -p and codex exec are autonomous, the terminal UIs are interactive" do
      for name <- ~w(claude_logs codex_logs claude_interactive_logs codex_tui_logs),
          do: Ingest.ingest("logs", Fixtures.otlp(name))

      Ingest.ingest("metrics", Fixtures.otlp("claude_interactive_metrics"))

      assert Modes.of([
               "00000000-0000-4000-8000-000000000001",
               "00000000-0000-4000-8000-000000000002",
               "00000000-0000-4000-8000-000000000003",
               "00000000-0000-4000-8000-000000000004"
             ]) == %{
               "00000000-0000-4000-8000-000000000001" => :autonomous,
               "00000000-0000-4000-8000-000000000002" => :autonomous,
               "00000000-0000-4000-8000-000000000003" => :interactive,
               "00000000-0000-4000-8000-000000000004" => :interactive
             }
    end

    test "a session with hook rows only is interactive" do
      Ingest.hook(%{"conversation_id" => "c1", "hook_event_name" => "stop"}, %{
        "x-geared-agent" => "cursor"
      })

      assert Modes.of(["c1", nil]) == %{"c1" => :interactive}
    end
  end
end
