defmodule GearedCloud.OperatorAuth do
  import Phoenix.LiveView
  import Phoenix.Component, only: [assign: 3]
  alias GearedCloud.Operator

  def on_mount(:require_operator, _, session, socket) do
    scope = socket.assigns.current_scope

    case Operator.permission(scope) do
      nil ->
        {:halt, redirect(socket, to: "/")}

      permission ->
        token = session["user_token"]

        socket =
          socket
          |> assign(:permission, permission)
          |> attach_hook(:operator, :handle_event, fn _, _, socket ->
            with {%{id: id}, _} when id == scope.user.id <-
                   Geared.Accounts.get_user_by_session_token(token),
                 ^permission <- Operator.permission(scope) do
              {:cont, socket}
            else
              _ -> {:halt, redirect(socket, to: "/")}
            end
          end)

        {:cont, socket}
    end
  end
end
