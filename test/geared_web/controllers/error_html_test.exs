defmodule GearedWeb.ErrorHTMLTest do
  use GearedWeb.ConnCase, async: true

  # Bring render_to_string/4 for testing custom views
  import Phoenix.Template, only: [render_to_string: 4]

  test "renders 404.html" do
    assert render_to_string(GearedWeb.ErrorHTML, "404", "html", []) == "Not Found"
  end

  test "renders 500.html" do
    assert render_to_string(GearedWeb.ErrorHTML, "500", "html", []) == "Internal Server Error"
  end

  test "a database error, also in a task of a page, gives the busy page with status 503" do
    error = DBConnection.ConnectionError.exception("connection not available", :queue_timeout)

    assert Plug.Exception.status(error) == 503

    assert render_to_string(GearedWeb.ErrorHTML, "503", "html", []) ==
             "Geared is busy. Try again in a minute."

    # The pages load their data in tasks. The error raises again in the
    # page, so the endpoint renders it, not a crash of the task.
    assert_raise DBConnection.ConnectionError, fn ->
      Geared.Analytics.concurrently(%{ok: fn -> 1 end, busy: fn -> raise error end})
    end
  end
end
