unless Application.compile_env(:geared, :cloud) do
  defmodule GearedWeb.DemoController do
    use GearedWeb, :controller

    alias Geared.Accounts.Scope

    def create(%{assigns: %{current_scope: %Scope{user: %{role: "admin"}}}} = conn, _) do
      if Geared.Demo.ready?() do
        conn |> put_session(:demo, true) |> redirect(to: ~p"/")
      else
        conn
        |> put_flash(:error, "Prepare the sample data in Setup first.")
        |> redirect(to: ~p"/setup")
      end
    end

    def create(conn, _), do: send_resp(conn, :forbidden, "")

    def delete(conn, _), do: conn |> delete_session(:demo) |> redirect(to: ~p"/setup")
  end
end
