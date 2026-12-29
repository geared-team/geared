defmodule GearedWeb.InstanceUpdatesTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest
  alias Geared.Operations.Updates
  alias GearedWeb.InstanceUpdates

  test "compares numeric releases and preserves the exact client build" do
    notes = "CLI 0.6.1+c33687c2d461\r\n## v0.10.0"
    release = Updates.compare("0.9.0", "v0.10.0", notes)
    assert %{order: :lt, tag: "v0.10.0", cli: "0.6.1+c33687c2d461"} = release
    assert %{order: :eq, cli: nil} = Updates.compare("0.10.0", "0.10.0")
    assert %{order: :gt} = Updates.compare("0.10.1", "v0.10.0")
  end

  test "rejects ambiguous targets instead of linking to a release" do
    for target <- ["latest", "v1.2.3/other", "v1.2.3-rc.1", "v1.2.3+build"] do
      assert Updates.compare("0.1.0", target) == :invalid
    end
  end

  test "a failed check still reports backup problems without recommending an update" do
    update = %{release: :unavailable, backup: :missing, cli: nil}
    html = render_component(&InstanceUpdates.updates/1, update: update)
    assert html =~ "no local backup"
    refute html =~ "/releases/tag/"
  end

  test "a newer release with a different client requires a rollout check" do
    release = Updates.compare("0.1.0", "0.2.0", "CLI 0.6.1+c33687c2d461")
    update = %{release: release, backup: ~U[2026-10-10 10:20:30Z], cli: "0.6.1+old"}
    html = render_component(&InstanceUpdates.updates/1, update: update)
    assert html =~ "client builds differ"
    assert html =~ "2026-10-10 10:20 UTC"
    assert html =~ "/releases/tag/v0.2.0"
    assert html =~ "/blob/v0.2.0/CHANGELOG.md"
  end
end
