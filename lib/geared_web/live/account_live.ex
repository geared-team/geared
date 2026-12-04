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
            <table class="w-full text-sm">
              <thead>
                <tr>
                  <.th>Name</.th>
                  <.th>Made</.th>
                  <.th>Last used</.th>
                  <.th>Status</.th>
                  <.th></.th>
                </tr>
              </thead>
              <tbody>
                <tr :for={t <- @tokens} id={"token-#{t.id}"} class="border-t border-border">
                  <td class="py-2.5 pr-4">{t.name}</td>
                  <td class="py-2.5 pr-4 text-xs text-muted-foreground">
                    {Calendar.strftime(t.inserted_at, "%Y-%m-%d")}
                  </td>
                  <td class="py-2.5 pr-4 text-xs text-muted-foreground">{last_used(t)}</td>
                  <td class="py-2.5 pr-4 text-xs">
                    {if t.revoked_at, do: "revoked", else: "active"}
                  </td>
                  <td class="py-2 text-right">
                    <.button
                      :if={is_nil(t.revoked_at)}
                      variant="ghost"
                      phx-click="revoke"
                      phx-value-id={t.id}
                      data-confirm={"Revoke #{t.name}? Agents that use it stop sending data."}
                    >
                      Revoke
                    </.button>
                  </td>
                </tr>
              </tbody>
            </table>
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
