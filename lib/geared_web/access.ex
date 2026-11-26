defmodule GearedWeb.Access do
  @moduledoc """
  Gives each page the analytics filters that its viewer may read.
  `Geared.Accounts.analytics_filters/3` decides. This module only applies
  the result to the socket.
  """

  import Phoenix.LiveView
  import Phoenix.Component, only: [assign: 3]

  @doc """
  Assigns the filters as `access` and pipes the socket through `fun`. When
  the viewer may not read the params, the page goes back to the home page.
  `level` is `:team` or `:person` (see `Geared.Accounts.analytics_filters/3`).

  The first HTML of a page has no data (`loaded` is false), so the page
  loads its data once, when the socket connects, and not also for the HTML.
  The page shows `GearedWeb.Layouts.loading/1` until then.
  """
  def authorize(socket, params, level, fun) do
    case Geared.Accounts.analytics_filters(socket.assigns.current_scope, params, level) do
      {:ok, access} ->
        socket = socket |> assign(:access, access) |> assign(:loaded, connected?(socket))
        {:noreply, if(connected?(socket), do: fun.(socket), else: socket)}

      :error ->
        {:noreply,
         socket
         |> put_flash(:error, "You do not have access to this data.")
         |> push_navigate(to: "/")}
    end
  end
end
