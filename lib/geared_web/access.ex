defmodule GearedWeb.Access do
  @moduledoc """
  Gives each page the analytics filters that its viewer may read.
  `Geared.Accounts.analytics_filters/3` decides. This module only applies
  the result to the socket.
  """

  import Phoenix.LiveView
  import Phoenix.Component, only: [assign: 2]

  @doc """
  Assigns the filters as `access` and pipes the socket through `fun`. When
  the viewer may not read the params, the page goes back to the home page.
  `level` is `:team` or `:person` (see `Geared.Accounts.analytics_filters/3`).

  It also assigns `teams?`, whether the org uses teams
  (`Geared.Accounts.teams?/0`). Every team filter and team breakdown shows
  only when it is true. `known_teams` holds the teams with data for the
  team filter (`GearedWeb.Filters.teams/1`), and none without teams. A
  team in the URL without data is in `unknown_teams`. The page then loads no data and
  `GearedWeb.Layouts.loading/1` says that the team has no data, because a
  page of zeros looks like a real result. Without teams, a team in the URL
  is in `ignored_teams` of the range (`GearedWeb.DateRange`), and the
  header says that the page shows the whole org.

  The first HTML of a page has no data (`loaded` is false), so the page
  loads its data once, when the socket connects, and not also for the HTML.
  The page shows `GearedWeb.Layouts.loading/1` until then.
  """
  def authorize(socket, params, level, fun) do
    scope = socket.assigns.current_scope

    case Geared.Accounts.analytics_filters(scope, params, level) do
      {:ok, access} ->
        teams? = Geared.Accounts.teams?()

        names =
          if connected?(socket) and teams?, do: Geared.Analytics.Query.team_names(), else: %{}

        known = Geared.Analytics.teams(%{team_names: names})
        {access, unknown} = known_spellings(Map.put(access, :team_names, names), known)
        unknown = if connected?(socket), do: unknown, else: []
        loaded = connected?(socket) and unknown == []

        socket =
          socket
          |> put_view(access)
          |> assign(
            access: access,
            teams?: teams?,
            known_teams: known,
            unknown_teams: unknown,
            loaded: loaded
          )
          |> ignore_teams(if(!teams?, do: Geared.Accounts.team_names(params["team"])))

        {:noreply, if(loaded, do: fun.(socket), else: socket)}

      :error ->
        {:noreply,
         socket
         |> put_flash(:error, "You do not have access to this data.")
         |> push_navigate(to: "/")}
    end
  end

  # The newest event of the view of the page (`GearedWeb.DateRange.put_view/3`).
  defp put_view(%{assigns: %{range: %GearedWeb.DateRange{} = range}} = socket, access) do
    now = DateTime.utc_now()
    events = GearedWeb.Freshness.events(now, access)
    assign(socket, range: GearedWeb.DateRange.put_view(range, events, now))
  end

  defp put_view(socket, _access), do: socket

  # Team names that differ only in case are one team. The chosen teams take
  # the spelling of the team list, so the pills show them as chosen. The
  # chosen teams that are not in the list are unknown.
  defp known_spellings(%{chosen_teams: nil} = access, _known), do: {access, []}

  defp known_spellings(access, known) do
    by_key = Map.new(known, &{String.downcase(&1), &1})
    chosen = Enum.uniq_by(access.chosen_teams, &String.downcase/1)
    teams = Enum.map(chosen, &Map.get(by_key, String.downcase(&1), &1))
    unknown = Enum.reject(chosen, &Map.has_key?(by_key, String.downcase(&1)))
    {%{access | teams: teams, chosen_teams: teams}, unknown}
  end

  # Without teams, `Geared.Accounts.analytics_filters/3` drops the team of
  # the URL. The range keeps the dropped teams, so the header says that
  # the page shows the whole org (`GearedWeb.Layouts.app/1`). A page
  # without a range (`GearedWeb.ChangesLive`) gets them as
  # `ignored_teams` and passes them to the layout.
  defp ignore_teams(%{assigns: %{range: %GearedWeb.DateRange{} = range}} = socket, teams),
    do: assign(socket, range: %{range | ignored_teams: teams})

  defp ignore_teams(socket, teams), do: assign(socket, ignored_teams: teams)
end
