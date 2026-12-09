defmodule GearedWeb.FiltersTest do
  use ExUnit.Case, async: true

  alias GearedWeb.{DateRange, Filters}

  defp access(attrs) do
    Map.merge(%{chosen_teams: nil, person: nil, agent: nil, visible: :all}, Map.new(attrs))
  end

  defp query(path), do: path |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()

  test "a link opens the same page only with the same path and page filters alone" do
    assert Filters.same_page?("/permissions?range=30d&team=web", "/permissions")
    assert Filters.same_page?("/permissions", "/permissions")
    refute Filters.same_page?("/toolset?range=30d&kind=skill", "/toolset")
    refute Filters.same_page?("/context?range=30d#savings-model", "/context")
    refute Filters.same_page?("/waste?range=30d", "/spend")
  end

  test "a menu link keeps the page filters of the URL and drops the rest" do
    query = %{"range" => "7d", "team" => "web", "model" => "opus", "sort" => "cost"}
    assert Filters.nav_path("/spend", query) == "/spend?range=7d&team=web"
    assert Filters.nav_path("/spend", %{"split" => "model"}) == "/spend"
  end

  test "a drill link carries the page filters and adds the clicked dimension" do
    range = %DateRange{key: "7d"}
    access = access(chosen_teams: ["web", "api"], person: "ana@acme.com", agent: "codex")

    path = Filters.path(range, access, "/sessions", skill: "deploy", model: nil)

    assert URI.parse(path).path == "/sessions"

    assert query(path) == %{
             "range" => "7d",
             "team" => "web,api",
             "person" => "ana@acme.com",
             "agent" => "codex",
             "skill" => "deploy"
           }
  end

  test "the clicked dimension replaces a page filter, and the fragment stays" do
    range = %DateRange{key: "custom", from: ~D[2026-11-01], to: ~D[2026-11-07]}

    path =
      Filters.path(range, access(chosen_teams: ["web"]), "/outcomes#pull-requests", team: "api")

    assert URI.parse(path).fragment == "pull-requests"
    assert query(path) == %{"from" => "2026-11-01", "to" => "2026-11-07", "team" => "api"}
  end

  test "a member's own person is no filter to carry" do
    member = access(person: "mia@acme.com", visible: ["mia@acme.com"])
    assert query(Filters.path(%{range: "30d"}, member, "/sessions")) == %{"range" => "30d"}
  end
end
