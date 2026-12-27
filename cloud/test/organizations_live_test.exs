defmodule GearedCloud.OrganizationsLiveTest do
  use GearedWeb.ConnCase, async: true
  import Phoenix.LiveViewTest
  import Geared.AccountsFixtures
  alias Geared.{Accounts, Ingest, Repo, Tenant}
  alias GearedCloud.{Membership, Operator, Organization, OrganizationAdmin, Organizations}

  setup do
    manager = user_fixture()
    {:ok, grant} = Operator.bootstrap(manager.email)

    {:ok, request} =
      GearedCloud.request(%{organization: "Acme", email: unique_user_email()}, manager)

    :ok = GearedCloud.decide(request.id, "approved", manager)
    {:ok, slug} = Organizations.reserve(request)
    org = Repo.get_by!(Organization, slug: slug)
    %{manager: manager, grant: grant, scope: Accounts.scope_for(manager), id: org.id}
  end

  test "activation, chart use and quiet reports use the selected organization's activity", %{
    conn: conn,
    manager: manager,
    id: id,
    scope: scope
  } do
    alias GearedCloud.{OrganizationActivity, Invitation, AuditEvent}
    now = DateTime.utc_now(:second)
    old = DateTime.add(now, -8, :day)
    request_id = Repo.get!(Organization, id).request_id

    for revoked <- [old, nil] do
      Repo.insert!(%Invitation{
        request_id: request_id,
        sent_by: manager.email,
        delivery: :submitted,
        expires_at: now,
        token_hash: :crypto.strong_rand_bytes(32),
        revoked_at: revoked,
        accepted_at: if(is_nil(revoked), do: old)
      })
    end

    AuditEvent.opened!(id, manager.email)
    assert %{invited: 1, accepted: 1, opened: 1, activated: 0} = OrganizationAdmin.funnel(scope)
    OrganizationActivity.record(id, "report", 1, 0, old)
    OrganizationActivity.record(id, "activation", 1, 0, old)
    OrganizationActivity.record(id, "chart:delivery/costs", 0, 1, now)
    OrganizationActivity.record(id, "chart:delivery/costs", 1, 0, old)
    assert %{activated: 1} = OrganizationAdmin.funnel(scope)
    assert {:ok, %{activity: %{quiet?: false}}} = OrganizationAdmin.details(scope, id)
    Tenant.run(id, fn -> Ingest.ingest("logs", Geared.Fixtures.request_log("active")) end)
    {:ok, view, _} = live(log_in_user(conn, manager), "/operator/organizations")
    view |> element("#inspect-#{id}") |> render_click()
    assert has_element?(view, "#quiet-reports")
    assert has_element?(view, "#chart-usage", "delivery/costs")
    OrganizationActivity.record(id, "report", 1, 0, now)
    OrganizationActivity.record(id, "report", 1, 0, old)

    assert {:ok, %{activity: %{quiet?: false, charts: [%{visits: 1, drills: 1}]}}} =
             OrganizationAdmin.details(scope, id)
  end

  test "inspection returns only the selected organization's aggregate usage", %{
    id: id,
    scope: scope
  } do
    Repo.insert!(%Membership{org_id: id, email: unique_user_email(), role: "member"})
    Ingest.ingest("logs", Geared.Fixtures.request_log("public"))
    assert {:ok, [%{id: ^id, members: 2}]} = OrganizationAdmin.list(scope)

    assert {:ok, %{usage: %{events: 0, payloads: 0, last_event: nil}}} =
             OrganizationAdmin.details(scope, id)

    time =
      Tenant.run(id, fn ->
        Ingest.ingest("logs", Geared.Fixtures.request_log("private"))
        Repo.one!(Geared.Activity.Event).time
      end)

    assert {:ok, details} = OrganizationAdmin.details(scope, id)

    assert %{events: 1, payloads: 1, last_event: ^time, recent: 1, previous: 0, stale?: false} =
             details.usage

    assert is_nil(Tenant.id())
  end

  test "the directory counts each affected organization once", %{
    conn: conn,
    manager: manager,
    id: id
  } do
    Repo.insert!(%GearedCloud.SyncHealth{org_id: id, outcome: :partial})
    {:ok, view, _} = live(log_in_user(conn, manager), "/operator/organizations")
    assert has_element?(view, "#sync-#{id}", "incomplete")
    view |> element("#inspect-#{id}") |> render_click()
    view |> element("#suspend") |> render_click()
    assert has_element?(view, "#overview", "1 of 1")
    assert has_element?(view, "#suspended-#{id}")
    refute has_element?(view, "#payload-growth")
  end

  test "inspection distinguishes missing, stale and fresh ingestion across weekly windows", %{
    conn: conn,
    manager: manager,
    id: id
  } do
    Ingest.ingest("logs", Geared.Fixtures.request_log("public"))
    {:ok, view, _} = live(log_in_user(conn, manager), "/operator/organizations")
    inspect_org = fn -> view |> element("#inspect-#{id}") |> render_click() end
    inspect_org.()
    assert has_element?(view, "#empty-ingestion")
    refute has_element?(view, "#stale-ingestion")

    Tenant.run(id, fn ->
      for days <- [15, 10, 8, 3] do
        Repo.insert!(%Geared.Ingest.Payload{
          signal: "logs",
          body: %{},
          inserted_at: DateTime.add(DateTime.utc_now(), -days, :day)
        })
      end
    end)

    inspect_org.()
    assert has_element?(view, "#stale-ingestion")

    assert has_element?(
             view,
             "#payload-growth",
             "1 in the last 7 days, compared with 2 in the previous 7 days (-1)"
           )

    Tenant.run(id, fn -> Ingest.ingest("logs", Geared.Fixtures.request_log("private")) end)
    inspect_org.()
    refute has_element?(view, "#stale-ingestion")
    assert has_element?(view, "#payload-growth", "2 in the last 7 days")
  end

  test "a manager can set a positive ingest limit", %{conn: conn, manager: manager, id: id} do
    {:ok, view, _} = live(log_in_user(conn, manager), "/operator/organizations")
    view |> element("#inspect-#{id}") |> render_click()

    save = fn value ->
      view
      |> form("#ingest-limit", organization: %{ingest_requests_per_minute: value})
      |> render_submit()
    end

    save.("0")
    assert has_element?(view, "#ingest-limit", "must be greater than 0")
    assert GearedCloud.IngestQuota.limit!(id) == 6000
    save.("120")
    assert GearedCloud.IngestQuota.limit!(id) == 120
  end

  test "only successful transitions appear in the history", %{
    conn: conn,
    manager: manager,
    id: id,
    scope: scope
  } do
    {:ok, view, _} = live(log_in_user(conn, manager), "/operator/organizations")
    render_click(view, "suspend", %{"id" => to_string(id)})
    assert is_nil(Repo.get!(Organization, id).suspended_at)
    view |> element("#inspect-#{id}") |> render_click()
    assert has_element?(view, "#usage")
    view |> element("#suspend") |> render_click()
    refute has_element?(view, "#usage")
    assert has_element?(view, "#history", "Suspended by #{manager.email}")
    assert {:error, :unavailable} = OrganizationAdmin.suspend(scope, id)

    assert {:ok, %{usage: nil, history: [change], organization: org}} =
             OrganizationAdmin.details(scope, id)

    assert change.actor == manager.email
    assert change.inserted_at == org.suspended_at
    assert change.action == "suspended"

    view |> element("#reactivate") |> render_click()
    assert has_element?(view, "#usage")

    assert {:ok, %{history: [latest, ^change], organization: %{suspended_at: nil}}} =
             OrganizationAdmin.details(scope, id)

    assert latest.action == "reactivated"
    assert latest.actor == manager.email
    assert %DateTime{} = latest.inserted_at
  end

  test "the original organization and reviewer access are excluded", %{
    scope: scope,
    conn: conn,
    id: id
  } do
    original = Repo.get_by!(Organization, slug: "original")
    assert {:error, :unavailable} = OrganizationAdmin.details(scope, original.id)
    assert {:error, :unavailable} = OrganizationAdmin.suspend(scope, original.id)
    reviewer = user_fixture()
    {:ok, _} = Operator.grant(scope, reviewer.email, "reviewer")

    assert {:error, {:redirect, %{to: "/operator/requests"}}} =
             live(log_in_user(conn, reviewer), "/operator/organizations")

    attrs = %{ingest_requests_per_minute: 1}

    assert {:error, :unavailable} =
             OrganizationAdmin.update_ingest_limit(scope, original.id, attrs)

    assert {:error, :forbidden} =
             OrganizationAdmin.update_ingest_limit(Accounts.scope_for(reviewer), id, attrs)

    for action <- [:details, :suspend, :reactivate] do
      assert {:error, :forbidden} =
               apply(OrganizationAdmin, action, [Accounts.scope_for(reviewer), id])
    end
  end

  test "a revoked manager cannot suspend from an open page", %{
    conn: conn,
    scope: scope,
    manager: manager,
    grant: grant,
    id: id
  } do
    other = user_fixture()
    {:ok, _} = Operator.grant(scope, other.email, "manager")
    {:ok, view, _} = live(log_in_user(conn, manager), "/operator/organizations")
    view |> element("#inspect-#{id}") |> render_click()
    {:ok, :revoked} = Operator.revoke(Accounts.scope_for(other), grant.id)
    view |> element("#suspend") |> render_click()
    assert_redirect(view, "/")
    assert is_nil(Repo.get!(Organization, id).suspended_at)
  end
end
