defmodule GearedWeb.InstanceLiveTest do
  use GearedWeb.ConnCase, async: true
  import Phoenix.LiveViewTest
  import Geared.AccountsFixtures
  alias Geared.{Accounts, Instance}

  test "an administrator sees the queue at the last send", %{conn: conn} do
    conn = log_in_user(conn, user_fixture(role: "admin"))

    headers = %{
      "x-geared-agent" => "codex",
      "x-geared-device-id" => String.duplicate("a", 32),
      "x-geared-queue-pending" => "7",
      "x-geared-queue-failed" => "2",
      "x-geared-queue-age-ms" => "120000"
    }

    Geared.Ingest.hook(%{"session_id" => "queue", "hook_event_name" => "Stop"}, headers)
    {:ok, view, _} = live(conn, ~p"/settings/system")
    assert has_element?(view, "#queue-reports article", "7 pending and 2 failed")
    assert has_element?(view, "#queue-reports article", "2 min")
  end

  test "the system page reports pending work without naming sessions", %{conn: conn} do
    conn = log_in_user(conn, user_fixture(role: "admin"))
    Geared.Rollups.enqueue(["private-session", "another-session"])
    {:ok, view, _} = live(conn, ~p"/settings/system")
    assert has_element?(view, "#system-ingest", "2 sessions")
    assert has_element?(view, "#system-integrations", "Disabled")
    refute has_element?(view, "#system-ingest", "private-session")
  end

  test "onboarding saves retention and the instance together only once", %{conn: conn} do
    conn = log_in_user(conn, user_fixture(role: "admin"))
    {:ok, view, _} = live(conn, ~p"/settings/instance?setup=1")

    unless Application.fetch_env!(:geared, :cloud) do
      assert has_element?(view, ~s(#instance_base_url[value="#{GearedWeb.Endpoint.url()}"]))
    end

    submit = fn days, url ->
      view
      |> form("#instance-form", instance: %{name: "Team", raw_days: days, base_url: url})
      |> render_submit()
    end

    submit.("7", "https://example.org")
    assert is_nil(Instance.setting().name)
    submit.("60", "bad")
    assert is_nil(Geared.Retention.raw_days())
    submit.("60", "https://example.org")

    if Application.fetch_env!(:geared, :cloud) do
      assert_redirect(view, "/setup")
    else
      assert_redirect(view, "/settings/integrations?setup=1")
    end

    assert Geared.Retention.raw_days() == 60
    {:ok, again, _} = live(conn, ~p"/settings/instance?setup=1")
    refute has_element?(again, "#instance_raw_days")
    assert has_element?(again, ~s(#instance_base_url[value="https://example.org"]))
  end

  test "invalid addresses and zones do not overwrite the workspace", %{conn: conn} do
    user = user_fixture(role: "admin")
    conn = log_in_user(conn, user)
    {:ok, view, _} = live(conn, ~p"/settings/instance")

    view
    |> form("#instance-form", instance: %{name: "Acme", base_url: "https://app.example.org/"})
    |> render_submit()

    assert Instance.setting().base_url == "https://app.example.org"

    for attrs <- [
          %{timezone: "Bad/Zone"},
          %{base_url: "https://user@example.org/path"},
          %{ingest_url: "http://example.org"}
        ] do
      view |> form("#instance-form", instance: Map.put(attrs, :name, "Other")) |> render_submit()
      assert Instance.setting().name == "Acme"
    end

    assert [%{email: email}] = Instance.recent()
    assert email == user.email
    {:ok, audit, _} = live(conn, ~p"/settings/audit")
    assert has_element?(audit, "#audit-entries", email)
  end

  test "a demoted admin cannot use an open tab to regain access", %{conn: conn} do
    user = user_fixture(role: "admin")
    user_fixture(role: "admin")
    conn = log_in_user(conn, user)
    {:ok, view, _} = live(conn, ~p"/admin")
    {:ok, _} = Accounts.update_user_role(user, "member")
    render_click(view, "set_role", %{"row" => %{"user_id" => user.id, "role" => "admin"}})
    assert_redirect(view, "/")
    refute Accounts.admin?(user)
    assert {:error, :forbidden} = Instance.save(user, %{"name" => "Other"})
    assert {:error, {:redirect, %{to: "/"}}} = live(conn, ~p"/settings/system")
  end

  if Application.compile_env(:geared, :cloud) do
    test "Cloud has no Community maintenance routes", %{conn: conn} do
      {:ok, view, _} =
        live(log_in_user(conn, user_fixture(role: "admin")), ~p"/settings/instance")

      refute has_element?(view, "#instance-nav")

      for path <- ~w(storage updates backups network about about/LICENSE) do
        assert :error ==
                 Phoenix.Router.route_info(
                   GearedWeb.Router,
                   "GET",
                   "/settings/instance/#{path}",
                   "localhost"
                 )
      end
    end
  else
    test "the download reflects the release settings and disappears after edits", %{conn: conn} do
      admin = log_in_user(conn, user_fixture(role: "admin"))
      {:ok, view, _} = live(admin, ~p"/settings/instance/backups")
      refute has_element?(view, "#download-cron")

      attrs = %{
        source: "release",
        directory: "/srv/geared",
        script: "/opt/backup.sh",
        mount: "/media/site",
        destination: "/media/site/archive",
        recipients: "/etc/age.pub",
        time: "00:09"
      }

      view |> form("#offsite-form", cron: attrs) |> render_submit()

      entry =
        "9 0 * * * export PATH=/usr/local/bin:/usr/bin:/bin && mountpoint -q /media/site && " <>
          "flock -n /opt/backup.sh /opt/backup.sh /media/site/archive /etc/age.pub /srv/geared\n"

      href = "data:text/plain;base64," <> Base.encode64(entry)
      assert has_element?(view, "#download-cron[href='#{href}'][download='geared-offsite.cron']")

      view |> form("#offsite-form", cron: %{time: "23:59"}) |> render_change()
      refute has_element?(view, "#download-cron")

      view |> form("#offsite-form", cron: %{destination: "/media/site-old"}) |> render_submit()
      assert has_element?(view, "#offsite-form", "Choose a directory under the mount point.")
      refute has_element?(view, "#download-cron")
    end

    test "only admins can inspect the server", %{conn: conn} do
      admin = log_in_user(conn, user_fixture(role: "admin"))
      member = log_in_user(conn, user_fixture(role: "member"))
      {:ok, view, _} = live(admin, ~p"/settings/instance")
      assert has_element?(view, "#instance-overview")

      for {path, selector} <- [
            {"storage", "#system-storage"},
            {"backups", "#backup-state"},
            {"updates", "#check-updates"},
            {"network", "#instance-network"},
            {"about", "#instance-about"}
          ] do
        target = "/settings/instance/" <> path
        assert has_element?(view, "#instance-nav a[href='#{target}']")
        assert {:error, {:redirect, _}} = live(member, target)
        assert {:ok, panel, _} = live(admin, target)
        assert has_element?(panel, selector)
      end
    end
  end
end
