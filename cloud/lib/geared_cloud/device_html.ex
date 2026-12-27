defmodule GearedCloud.DeviceHTML do
  use GearedWeb, :html

  def show(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <.card id="device-login" title="Connect the Geared CLI" class="mx-auto max-w-md">
        <p :if={@options == []}>You need an active Cloud organization to connect this computer.</p>
        <.form
          :if={@options != []}
          for={@form}
          action={~p"/cloud/device"}
          id="approve-device"
          class="space-y-4"
        >
          <p>
            Allow this computer to send agent activity under your name. You can revoke the token in Account.
          </p>
          <.input field={@form[:slug]} type="select" options={@options} label="Organization" required />
          <.input
            field={@form[:code]}
            label="Code from your terminal"
            placeholder="XXXX-XXXX"
            maxlength="16"
            required
            autocomplete="off"
          />
          <p class="text-sm">
            Only enter a code from a command you ran yourself. Never enter a code someone sent you.
          </p>
          <.button variant="primary" id="authorize-cli">Authorize CLI</.button>
        </.form>
      </.card>
    </Layouts.app>
    """
  end

  def approved(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <.card id="device-approved" title="CLI authorized" class="mx-auto max-w-md">
        <p>
          Return to your terminal to check that the installation finished for {@name}. You can close this tab.
        </p>
      </.card>
    </Layouts.app>
    """
  end
end
