defmodule GearedWeb.SampleDataControllerTest do
  use GearedWeb.ConnCase, async: true

  alias Geared.SampleData

  test "a person who is not an admin cannot load the sample data", %{conn: conn} do
    %{conn: conn} = register_and_log_in_user(%{conn: conn})

    assert redirected_to(post(conn, ~p"/sample-data")) == ~p"/"
    refute SampleData.loaded?()
  end

  test "every page has the sample data bar while the sample data is loaded", %{conn: conn} do
    refute html_response(get(conn, ~p"/setup"), 200) =~ "sample-data-bar"

    Geared.Repo.insert_all("sample_data", [
      %{session_ids: [], row_ids: %{}, seats: %{}, inserted_at: DateTime.utc_now(:second)}
    ])

    assert html_response(get(conn, ~p"/setup"), 200) =~ "sample-data-bar"
  end
end
