defmodule GearedWeb.ContextLiveTest do
  use GearedWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => v}}

  setup do
    records =
      for i <- 1..5 do
        %{
          "timeUnixNano" => "#{System.os_time(:nanosecond) - 3_600_000_000_000}",
          "body" => %{"stringValue" => "claude_code.api_request"},
          "attributes" => [
            attr("session.id", "m#{i}"),
            attr("user.email", "ana@acme.dev"),
            attr("request_id", "m#{i}"),
            attr("model", "claude-opus-5-5"),
            attr("output_tokens", "15000"),
            attr("cache_read_tokens", "1000000")
          ]
        }
      end

    Geared.Ingest.ingest("logs", %{
      "resourceLogs" => [%{"scopeLogs" => [%{"logRecords" => records}]}]
    })

    :ok
  end

  test "organization savings show session links only to admins and leads" do
    member = Geared.AccountsFixtures.user_fixture(role: "member", email: "ana@acme.dev")
    conn = log_in_user(build_conn(), member)
    {:ok, org, _} = live(conn, ~p"/context")
    render_async(org, 5_000)
    assert has_element?(org, "#savings-model", "$1.25")
    refute has_element?(org, ~s(#savings-model a[href^="/sessions/"]))

    {:ok, own, _} = live(conn, ~p"/context?person=ana@acme.dev")
    render_async(own, 5_000)
    assert has_element?(own, ~s(#savings-model a[href="/sessions/m1"]))

    for role <- ["admin", "lead"] do
      user = Geared.AccountsFixtures.user_fixture(role: role)
      {:ok, view, _} = live(log_in_user(build_conn(), user), ~p"/context")
      render_async(view, 5_000)
      assert has_element?(view, ~s(#savings-model a[href="/sessions/m1"]))
    end
  end

  test "a trim finding links to the savings of the same person and period", %{conn: conn} do
    {:ok, person, _html} = live(conn, ~p"/people/ana@acme.dev")

    link = "/context?range=30d&person=ana%40acme.dev#savings-model"
    assert has_element?(person, ~s(#finding-savings-model-savings[href="#{link}"]), "$1.25")
    # The third sentence of the finding is behind a detail.
    assert has_element?(person, "#finding-savings-model-how", "the saving is an upper bound")
    refute has_element?(person, "#finding-savings-model > div > p", "upper bound")

    # On the context page the saving shows once, under its finding.
    {:ok, context, _html} = live(conn, link)
    render_async(context, 5_000)
    assert has_element?(context, "#finding-savings-model #savings-model", "$1.25")
    assert has_element?(context, ~s(#savings-model a[href="/sessions/m1"]))
    refute has_element?(context, "#finding-savings-model-savings")
    refute has_element?(context, "#savings li #savings-model")
    assert has_element?(context, "#savings-combined", "$1.25")
  end

  test "the answer and the token tiles show the context read again", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/context?range=7d")

    # 5 requests read 1,000,000 tokens of context each.
    assert has_element?(view, "#tokens-cache_read", "5.0M")
    assert has_element?(view, "#tokens-output", "75.0k")
    # The requests have no reported cost, so Geared estimates it from the
    # list price: $0.20 for the context read and $0.30 for the output.
    assert has_element?(
             view,
             "#by-type-priced-estimated",
             "$2.50 (100%) estimated from token counts"
           )
  end

  test "a request of a model without a price is unpriced in the split too", %{conn: conn} do
    Geared.Activity.insert(Geared.Activity.Event, [
      %{
        source: "otel",
        source_key: "codex-unpriced",
        agent: "codex",
        name: "codex.sse_event",
        kind: "request",
        session_id: "codex-unpriced",
        time: DateTime.add(DateTime.utc_now(), -3600),
        data: %{
          "model" => "gpt-unlisted",
          "input_tokens" => 1_000_000,
          "output_tokens" => 100_000,
          "cache_read_tokens" => 0,
          "cache_creation_tokens" => 0
        },
        attributes: %{"user.email" => "bo@acme.dev"}
      }
    ])

    {:ok, view, _html} = live(conn, ~p"/context?range=7d&person=bo@acme.dev")

    # The request has no cost, so the answer says so, never $0.
    assert has_element?(view, "#answer-text", "No model request had a cost in the last 7 days.")
    assert has_element?(view, "#by-type", "not priced")
    refute has_element?(view, "#by-type", "$0.00")
    assert has_element?(view, "#by-type-priced-sessions", "0 of 1 sessions (0%) have a cost")
    assert has_element?(view, "#by-type-priced-share", "0% of the tokens")
    assert has_element?(view, "#by-type-priced-codex", "Codex: 1 session without a cost")
    refute has_element?(view, "#by-type", "$2.00")
    refute has_element?(view, "#by-type", "$1.20")
  end
end
