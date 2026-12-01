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
        known = if connected?(socket) and teams?, do: Geared.Analytics.teams(), else: []
        unknown = if connected?(socket), do: (access.chosen_teams || []) -- known, else: []
        loaded = connected?(socket) and unknown == []

        socket =
          socket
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

  # Without teams, `Geared.Accounts.analytics_filters/3` drops the team of
  # the URL. The range keeps the dropped teams, so the header says that
  # the page shows the whole org (`GearedWeb.Layouts.app/1`). A page
  # without a range (`GearedWeb.ChangesLive`) gets them as
  # `ignored_teams` and passes them to the layout.
  defp ignore_teams(%{assigns: %{range: %GearedWeb.DateRange{} = range}} = socket, teams),
    do: assign(socket, range: %{range | ignored_teams: teams})

  defp ignore_teams(socket, teams), do: assign(socket, ignored_teams: teams)
end
