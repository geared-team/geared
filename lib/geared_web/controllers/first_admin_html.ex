defmodule GearedWeb.FirstAdminHTML do
  use GearedWeb, :html

  def new(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <div class="mx-auto max-w-sm space-y-6 pt-8">
        <.page_header eyebrow="Geared">
          Create the first admin
          <:subtitle>
            Geared runs open until the first person exists. After that, every page needs a login, and this page is gone.
          </:subtitle>
        </.page_header>

        <.card id="first-admin" title="First admin">
          <.form for={@form} id="first-admin-form" action={~p"/first-admin/#{@code}"}>
            <.input field={@form[:email]} type="email" label="Email" autocomplete="username" required />
            <.button variant="primary" class="mt-2 w-full justify-center">
              Create the admin and log in
            </.button>
          </.form>
        </.card>
      </div>
    </Layouts.app>
    """
  end
end
