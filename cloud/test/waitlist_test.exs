defmodule GearedCloud.WaitlistTest do
  use GearedWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import Geared.AccountsFixtures
  alias GearedCloud.{Invitation, Operator, Waitlist}

  @signup %{
    "eventName" => "contact.mailingList.subscribed",
    "eventTime" => 100,
    "mailingList" => %{"id" => "cmy5u8lkbs9lp0lx84rgq4r23"},
    "contactIdentity" => %{"id" => "contact", "email" => "owner@example.org"}
  }

  setup do
    old = Application.get_env(:geared, :loops_webhook_secret)
    Application.put_env(:geared, :loops_webhook_secret, "whsec_" <> Base.encode64("secret"))
    on_exit(fn -> Application.put_env(:geared, :loops_webhook_secret, old) end)
  end

  defp webhook(event, opts \\ []) do
    timestamp = to_string(System.system_time(:second) + Keyword.get(opts, :offset, 0))
    body = JSON.encode!(event)

    signature =
      :crypto.mac(:hmac, :sha256, "secret", "msg." <> timestamp <> "." <> body) |> Base.encode64()

    build_conn()
    |> put_req_header("content-type", "application/json")
    |> put_req_header("webhook-id", "msg")
    |> put_req_header("webhook-timestamp", timestamp)
    |> put_req_header("webhook-signature", "v1,old v1," <> signature)
    |> post(~p"/cloud/loops", body <> Keyword.get(opts, :suffix, ""))
    |> Map.fetch!(:status)
  end

  test "the Loops test event requires a valid signature and creates no signup" do
    event = %{"eventName" => "testing.testEvent"}
    assert webhook(event, suffix: " ") == 401
    assert webhook(event) == 204
    assert webhook(%{"eventName" => "contact.deleted"}) == 400
    assert Waitlist.list() == []
  end

  test "only fresh signatures over the exact Cloud payload can add a signup" do
    assert webhook(@signup, suffix: " ") == 401
    assert webhook(@signup, offset: -310) == 401
    assert webhook(put_in(@signup, ["mailingList", "id"], "community")) == 204
    assert Waitlist.list() == []
    assert webhook(@signup) == 204
    assert webhook(@signup) == 204
    assert [%{email: "owner@example.org"}] = Waitlist.list()
    assert Invitation.list() == []
  end

  test "withdrawals prevent replay and approval from an old tab" do
    assert webhook(@signup) == 204
    [row] = Waitlist.list()
    assert webhook(%{@signup | "eventName" => "contact.mailingList.unsubscribed"}) == 204
    assert webhook(@signup) == 204
    assert Waitlist.list() == []
    assert webhook(%{@signup | "eventTime" => 101}) == 204

    assert {:error, :unavailable} =
             Waitlist.invite(row.id, row.event_time, "Acme", user_fixture())

    assert webhook(%{@signup | "eventName" => "contact.deleted", "eventTime" => 102}) == 204
    assert Waitlist.list() == []
  end

  test "two tabs only approve and submit one invitation", %{conn: conn} do
    user = user_fixture()
    {:ok, _} = Operator.bootstrap(user.email)
    assert webhook(@signup) == 204
    [row] = Waitlist.list()
    conn = log_in_user(conn, user)

    for _ <- 1..2 do
      {:ok, view, _} = live(conn, ~p"/operator/requests")
      form(view, "#invite-waitlist-#{row.id}", signup: %{organization: "Acme"})
    end
    |> Enum.each(&render_submit/1)

    assert webhook(@signup) == 204
    assert Waitlist.list() == []

    assert [
             %{
               email: "owner@example.org",
               organization: "Acme",
               invitation: %{delivery: :submitted}
             }
           ] = Invitation.list()

    assert [%{decided_by: email}] = GearedCloud.decisions()
    assert email == user.email
  end
end
