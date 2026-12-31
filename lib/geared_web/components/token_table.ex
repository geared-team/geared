defmodule GearedWeb.TokenTable do
  use GearedWeb, :html

  attr :tokens, :list, required: true
  attr :revoke, :string, required: true
  slot :owner

  def table(assigns) do
    ~H"""
    <table class="w-full text-sm">
      <thead>
        <tr>
          <.th>Name</.th>
          <.th :if={@owner != []}>For</.th>
          <.th>Made</.th>
          <.th>Last used</.th>
          <.th>Status</.th>
          <.th></.th>
        </tr>
      </thead>
      <tbody>
        <tr :for={t <- @tokens} id={"token-#{t.id}"} class="border-t border-border">
          <td class="py-2.5 pr-4">{t.name}</td>
          <td :if={@owner != []} class="py-2.5 pr-4 text-xs">{render_slot(@owner, t)}</td>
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
              phx-click={@revoke}
              phx-value-id={t.id}
              data-confirm={"Revoke #{t.name}? Agents that use it stop sending data."}
            >
              Revoke
            </.button>
          </td>
        </tr>
      </tbody>
    </table>
    """
  end
end
