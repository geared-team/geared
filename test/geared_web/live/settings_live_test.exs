defmodule GearedWeb.SettingsLiveTest do
  use GearedWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  @webhook "https://hooks.slack.com/services/T000/B000/secret"

  test "saves a budget and a webhook, and shows only the end of the webhook", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/settings")

    view
    |> form("#setting-form", setting: %{budget_usd: "200", slack_webhook: @webhook})
    |> render_submit()

    row = "#setting-#{Geared.Notify.get_setting(nil).id}"
    assert has_element?(view, row, "$200.00")
    assert has_element?(view, row, "hooks.slack.com/…cret")
    refute render(view) =~ "B000/secret"

    # The edit form never puts the stored webhook in the page.
    view |> element("#{row} button", "Edit") |> render_click()
    refute render(view) =~ "B000/secret"
    assert has_element?(view, ~s(#setting-form input[placeholder*="Leave blank to keep it"]))

    # A failed save builds the form from the stored row, so check that path too.
    view
    |> form("#setting-form", setting: %{budget_usd: "-5", slack_webhook: ""})
    |> render_submit()

    assert has_element?(view, "#setting-form", "must be greater than 0")
    refute render(view) =~ "B000/secret"
  end

  test "without teams, a setting of a team stays editable and saves to its own row", %{conn: conn} do
    {:ok, pilot} = Geared.Notify.save_setting(%{"team" => "pilot", "budget_usd" => "10"})
    refute Geared.Accounts.teams?()
    {:ok, view, _html} = live(conn, ~p"/settings")

    view |> element("#setting-#{pilot.id} button", "Edit") |> render_click()
    view |> form("#setting-form", setting: %{budget_usd: "20"}) |> render_submit()

    assert Geared.Notify.get_setting("pilot").budget_usd == 20.0
    assert Geared.Notify.get_setting(nil) == nil
  end

  # The send itself is in Geared.NotifyExternalTest, against a real webhook.
  test "the test digest shows the digest and sends nothing without a webhook", %{conn: conn} do
    {:ok, _} = Geared.Notify.save_setting(%{"team" => "", "budget_usd" => "10"})
    {:ok, view, _html} = live(conn, ~p"/settings")

    view |> element("#test-digest") |> render_click()

    assert has_element?(view, "#digest-preview", "Geared weekly digest: all teams")
    assert render(view) =~ "No webhook is set"
    assert Geared.Repo.aggregate("notify_sent", :count) == 0
  end

  test "a webhook that Slack refused shows on the page", %{conn: conn} do
    {:ok, setting} = Geared.Notify.save_setting(%{"team" => "", "slack_webhook" => @webhook})
    now = DateTime.utc_now()
    [digest] = Geared.Notify.due(now)
    Geared.Notify.record(digest, {:permanent, "HTTP 404 no_service"}, now)

    {:ok, view, _html} = live(conn, ~p"/settings")

    assert has_element?(view, "#webhook-error-#{setting.id}", "no_service")
  end

  test "saves the retention limit, refuses a short one and clears it", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/settings")
    assert has_element?(view, "#retention-state", "keeps every raw row")

    view |> form("#retention-form", retention: %{raw_days: "31"}) |> render_submit()
    assert has_element?(view, "#retention-form", "must be greater than or equal to 32")
    assert Geared.Retention.raw_days() == nil

    view |> form("#retention-form", retention: %{raw_days: "90"}) |> render_submit()
    assert has_element?(view, "#retention-state", "older than 90 days")
    assert Geared.Retention.raw_days() == 90

    view |> form("#retention-form", retention: %{raw_days: ""}) |> render_submit()
    assert Geared.Retention.raw_days() == nil
  end

  test "saves the holiday region, and a new country starts without a state", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/settings")
    assert has_element?(view, "#region-state", "No holiday region")

    view |> form("#region-form", region: %{country: "BR"}) |> render_change()
    view |> form("#region-form", region: %{country: "BR", state: "SP"}) |> render_submit()
    assert has_element?(view, "#region-state", "São Paulo, Brazil")

    # The state of Brazil does not stay with the United States.
    view |> form("#region-form", region: %{country: "US", state: "SP"}) |> render_change()
    refute has_element?(view, "#region-form", "is not a state of this country")
    view |> form("#region-form") |> render_submit()
    assert {Geared.Holidays.setting().country, Geared.Holidays.setting().state} == {"US", nil}
  end

  test "saves the paid seats of each agent, and a zero removes an agent", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/settings")

    view
    |> form("#seats-form", seats: %{claude_code: "12", codex: "4", cursor: ""})
    |> render_submit()

    assert Geared.Seats.counts() == %{"claude_code" => 12, "codex" => 4}

    view |> form("#seats-form", seats: %{claude_code: "12", codex: "0"}) |> render_submit()
    assert Geared.Seats.counts() == %{"claude_code" => 12}

    view |> form("#seats-form", seats: %{claude_code: "-1"}) |> render_submit()
    assert has_element?(view, "#seats-form", "must be greater than or equal to 0")
    assert Geared.Seats.counts() == %{"claude_code" => 12}
  end
end
