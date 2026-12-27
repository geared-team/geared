defmodule GearedCloud.RequestsLive do
  use GearedWeb, :live_view
  alias GearedCloud.{AccessRequest, Invitation, Waitlist}

  @impl true
  def mount(_params, _session, socket), do: {:ok, socket |> reset_form() |> load()}

  defp reset_form(socket),
    do: assign(socket, :form, to_form(AccessRequest.changeset(%{}), as: :request))

  defp load(socket) do
    socket
    |> assign(:signup, to_form(%{}, as: :signup))
    |> stream(:waitlist, Waitlist.list(), reset: true)
    |> stream(:pending, GearedCloud.pending(), reset: true)
    |> stream(:invitations, Invitation.list(), reset: true)
    |> stream(:decisions, GearedCloud.decisions(), reset: true)
  end

  @impl true
  def handle_event("invite", %{"signup" => attrs}, socket) do
    result =
      with {:ok, id} when id in 1..9_223_372_036_854_775_807 <- Ecto.Type.cast(:id, attrs["id"]),
           {:ok, time} when time in 0..9_223_372_036_854_775_807 <-
             Ecto.Type.cast(:integer, attrs["time"]) do
        Waitlist.invite(id, time, attrs["organization"], socket.assigns.current_scope.user)
      end

    socket =
      case result do
        :ok ->
          put_flash(socket, :info, "Invitation submitted.")

        :delivery_failed ->
          put_flash(socket, :error, "Approved. Retry delivery under Owner invitations.")

        {:error, %Ecto.Changeset{}} ->
          put_flash(socket, :error, "Check the organization name, email and pending requests.")

        _ ->
          put_flash(socket, :error, "This signup is no longer available.")
      end

    {:noreply, load(socket)}
  end

  def handle_event("create", %{"request" => attrs}, socket) do
    case GearedCloud.request(attrs, socket.assigns.current_scope.user) do
      {:ok, _} -> {:noreply, socket |> reset_form() |> load()}
      {:error, changeset} -> {:noreply, assign(socket, :form, to_form(changeset, as: :request))}
    end
  end

  def handle_event("decide", %{"id" => id, "status" => status}, socket) do
    result =
      with true <- is_binary(id),
           {id, ""} when id > 0 and id <= 9_223_372_036_854_775_807 <- Integer.parse(id),
           true <- status in ["approved", "declined"] do
        GearedCloud.decide(id, status, socket.assigns.current_scope.user)
      end

    socket =
      case result do
        :ok -> put_flash(socket, :info, "Decision saved.")
        _ -> put_flash(socket, :error, "This request is no longer pending.")
      end

    {:noreply, load(socket)}
  end

  def handle_event(action, %{"id" => id}, socket) when action in ["send", "revoke"] do
    actor = socket.assigns.current_scope.user

    result =
      with {:ok, id} when is_integer(id) and id > 0 and id <= 9_223_372_036_854_775_807 <-
             Ecto.Type.cast(:id, id) do
        case action do
          "send" -> Invitation.deliver(id, actor)
          "revoke" -> Invitation.revoke(id, actor)
        end
      end

    socket =
      case {action, result} do
        {"send", :ok} ->
          put_flash(socket, :info, "The mail service accepted the invitation.")

        {"revoke", :ok} ->
          put_flash(socket, :info, "Invitation revoked.")

        {_, :delivery_failed} ->
          put_flash(socket, :error, "Could not send the invitation. Check the mail service.")

        _ ->
          put_flash(socket, :error, "This request is no longer available.")
      end

    {:noreply, load(socket)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path={~p"/operator/requests"}>
      <.page_header>
        Cloud access requests
        <:subtitle>
          Owners reserve their organization when they accept an invitation.
        </:subtitle>
      </.page_header>

      <.card id="cloud-signups" title="Cloud waitlist">
        <div id="signups" phx-update="stream" class="divide-y divide-border">
          <p id="signups-empty" class="hidden only:block text-sm text-muted-foreground">
            No new signups.
          </p>
          <div :for={{id, entry} <- @streams.waitlist} id={id}>
            <.form
              for={@signup}
              id={"invite-#{id}"}
              phx-submit="invite"
              class="grid gap-3 py-3 sm:grid-cols-[1fr_1fr_auto] sm:items-end"
            >
              <span class="mb-2 break-all text-sm">{entry.email}</span>
              <input type="hidden" name="signup[id]" value={entry.id} />
              <input type="hidden" name="signup[time]" value={entry.event_time} />
              <.input
                field={@signup[:organization]}
                id={"org-#{id}"}
                label="Organization"
                required
                maxlength="120"
              />
              <.button class="mb-2" variant="primary" data-confirm={"Invite #{entry.email} as owner?"}>Approve and invite</.button>
            </.form>
          </div>
        </div>
      </.card>

      <.card id="new-request" title="New request">
        <.form
          for={@form}
          id="request-form"
          phx-submit="create"
          class="grid gap-3 sm:grid-cols-[1fr_1fr_auto] sm:items-end"
        >
          <.input field={@form[:organization]} label="Organization" required maxlength="120" />
          <.input field={@form[:email]} type="email" label="Owner email" required maxlength="160" />
          <.button class="mb-2" variant="primary">Add request</.button>
        </.form>
      </.card>

      <.card id="review" title="Pending requests">
        <div id="pending" phx-update="stream" class="divide-y divide-border">
          <p id="pending-empty" class="hidden only:block text-sm text-muted-foreground">
            No pending requests.
          </p>
          <div
            :for={{id, request} <- @streams.pending}
            id={id}
            class="flex flex-wrap items-center justify-between gap-3 py-3 text-sm"
          >
            <div class="min-w-0 break-all">
              <p class="font-semibold">{request.organization}</p>{request.email}
            </div>
            <div class="flex gap-2">
              <.button
                :for={{label, status} <- [{"Approve", "approved"}, {"Decline", "declined"}]}
                id={"#{status}-#{request.id}"}
                phx-click="decide"
                phx-value-id={request.id}
                phx-value-status={status}
                data-confirm={"#{label} the request from #{request.email} for #{request.organization}?"}
              >{label}</.button>
            </div>
          </div>
        </div>
      </.card>

      <.card id="owner-invitations" title="Owner invitations">
        <div id="invitations" phx-update="stream" class="divide-y divide-border">
          <p id="invitations-empty" class="hidden only:block text-sm text-muted-foreground">
            No invitations pending.
          </p>
          <div
            :for={{id, row} <- @streams.invitations}
            id={id}
            class="flex flex-wrap items-center justify-between gap-3 py-3 text-sm"
          >
            <div class="min-w-0 break-all">
              <p class="font-semibold">{row.organization}</p>{row.email}
              <GearedCloud.InvitationStatus.status :if={row.invitation} invitation={row.invitation} />
            </div>
            <div class="flex gap-2">
              <.button
                :if={row.invitation}
                id={"revoke-invite-#{row.id}"}
                phx-click="revoke"
                phx-value-id={row.invitation.id}
                data-confirm="Revoke this invitation?"
              >Revoke</.button>
              <.button
                id={"send-#{row.id}"}
                phx-click="send"
                phx-value-id={row.id}
                data-confirm={"Send a new invitation to #{row.email}? This action invalidates the previous link."}
              >
                {if row.invitation, do: "Resend", else: "Send invitation"}
              </.button>
            </div>
          </div>
        </div>
      </.card>

      <.card id="history" title="Last 20 decisions">
        <div id="decisions" phx-update="stream" class="divide-y divide-border">
          <p id="decisions-empty" class="hidden only:block text-sm text-muted-foreground">
            No decisions yet.
          </p>
          <div
            :for={{id, request} <- @streams.decisions}
            id={id}
            class="flex flex-wrap justify-between gap-3 py-3 text-sm"
          >
            <div class="min-w-0 break-all">
              <p class="font-semibold">{request.organization}</p>{request.email}
            </div>
            <div class="min-w-0 break-all sm:text-right">
              <p>{String.capitalize(request.status)} by {request.decided_by}</p>
              <time
                datetime={DateTime.to_iso8601(request.decided_at)}
                class="text-xs text-muted-foreground"
              >{Calendar.strftime(request.decided_at, "%b %-d, %Y at %H:%M UTC")}</time>
            </div>
          </div>
        </div>
      </.card>
    </Layouts.app>
    """
  end
end
