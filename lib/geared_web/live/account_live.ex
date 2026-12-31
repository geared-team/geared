defmodule GearedWeb.AccountLive do
  @moduledoc """
  The account page of the signed-in person: their ingest tokens, with the
  name, the day it was made, the last use and a revoke button. A person
  makes a token on the setup page, where the install command takes it, and
  revokes only their own tokens (`Geared.Accounts.revoke_own_ingest_token/2`).
  """

  use GearedWeb, :live_view

  alias Geared.Accounts

  @impl true
  def mount(_params, _session, socket), do: {:ok, load(socket)}

  @impl true
  def handle_event("revoke", %{"id" => id}, socket) do
    Accounts.revoke_own_ingest_token(socket.assigns.current_scope, id)
    {:noreply, load(socket)}
  end

  defp load(socket),
    do: assign(socket, tokens: Accounts.list_own_ingest_tokens(socket.assigns.current_scope))

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path={~p"/account"}>
      <.page_header>
        Account
        <:line>Your tokens</:line>
        <:subtitle>
          Each token sends the data of one laptop and puts your email on it. Revoke the token of a laptop that you lost or no longer use.
        </:subtitle>
      </.page_header>

      <.card id="tokens" title="Tokens">
        <%= if @current_scope.user do %>
          <p :if={@tokens == []} id="no-tokens" class="text-sm text-muted-foreground">
            You have no tokens yet.
          </p>

          <div :if={@tokens != []} class="overflow-x-auto">
            <GearedWeb.TokenTable.table tokens={@tokens} revoke="revoke" />
          </div>

          <.link
            id="connect-laptop"
            navigate={~p"/setup"}
            class="mt-4 inline-block text-sm font-medium underline"
          >
            Connect a laptop with a new token
          </.link>
        <% else %>
          <p id="no-person" class="text-sm text-muted-foreground">
            This server has no people yet, so it has no person tokens. Make the token of the org on the <.link
              navigate={~p"/setup"}
              class="underline"
            >setup page</.link>.
          </p>
        <% end %>
      </.card>
    </Layouts.app>
    """
  end
end
