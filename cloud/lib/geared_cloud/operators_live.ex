defmodule GearedCloud.OperatorsLive do
  use GearedWeb, :live_view
  alias GearedCloud.Operator

  @impl true
  def mount(_, _, %{assigns: %{permission: "manager"}} = socket), do: {:ok, load(socket)}
  def mount(_, _, socket), do: {:ok, redirect(socket, to: ~p"/operator/requests")}

  defp load(socket) do
    socket
    |> assign(:form, to_form(%{"permission" => "reviewer"}, as: :operator))
    |> stream(:operators, Operator.list(), reset: true)
  end

  @impl true
  def handle_event(
        "grant",
        %{"operator" => %{"email" => email, "permission" => permission}},
        socket
      ) do
    case Operator.grant(socket.assigns.current_scope, email, permission) do
      {:ok, _} ->
        {:noreply, load(socket)}

      {:error, %Ecto.Changeset{} = cs} ->
        {:noreply, assign(socket, :form, to_form(cs, as: :operator, action: :insert))}

      _ ->
        {:noreply, redirect(socket, to: ~p"/")}
    end
  end

  def handle_event("revoke", %{"id" => id}, socket) do
    with {:ok, id} <- Ecto.Type.cast(:id, id),
         {:ok, :revoked} <- Operator.revoke(socket.assigns.current_scope, id) do
      {:noreply, load(socket)}
    else
      _ -> {:noreply, put_flash(socket, :error, "Cannot revoke this permission.")}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path={~p"/operator/operators"}>
      <.page_header>
        Cloud operators
        <:subtitle>
          Reviewers decide requests and send invitations. Managers can also grant and revoke operator access.
        </:subtitle>
      </.page_header>
      <.card id="grant" title="Grant access">
        <.form
          id="grant-form"
          for={@form}
          phx-submit="grant"
          class="grid gap-3 sm:grid-cols-[1fr_1fr_auto] sm:items-end"
        >
          <.input field={@form[:email]} label="Account email" type="email" required maxlength="160" />
          <.input
            field={@form[:permission]}
            label="Permission"
            type="select"
            options={[{"Reviewer", "reviewer"}, {"Manager", "manager"}]}
          />
          <.button class="mb-2" variant="primary" data-confirm="Grant access to Cloud operations?">Grant access</.button>
        </.form>
        <p class="text-xs text-muted-foreground">
          The account must have a confirmed email. This form does not send an invitation.
        </p>
      </.card>
      <.card id="access" title="Access history">
        <div id="operators" phx-update="stream" class="divide-y divide-border">
          <div
            :for={{id, operator} <- @streams.operators}
            id={id}
            class="flex flex-wrap items-center justify-between gap-3 py-3 text-sm"
          >
            <div class="min-w-0 break-all">
              <p class="font-semibold">{operator.email}</p>
              <p>
                {String.capitalize(operator.permission)} access granted by {operator.granted_by} on {date(
                  operator.inserted_at
                )}.
              </p>
              <p :if={operator.revoked_at}>
                Revoked by {operator.revoked_by} on {date(operator.revoked_at)}.
              </p>
              <p :if={!operator.revoked_at && !operator.user_id} class="text-muted-foreground">
                No active account
              </p>
            </div>
            <.button
              :if={!operator.revoked_at && operator.user_id != @current_scope.user.id}
              id={"revoke-#{operator.id}"}
              phx-click="revoke"
              phx-value-id={operator.id}
              data-confirm={"Revoke access for #{operator.email}?"}
            >Revoke</.button>
          </div>
        </div>
      </.card>
    </Layouts.app>
    """
  end

  defp date(value), do: Calendar.strftime(value, "%b %-d, %Y at %H:%M UTC")
end
