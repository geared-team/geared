defmodule GearedWeb.DistributionController do
  use GearedWeb, :controller

  defp groups do
    clients =
      for target <- GearedWeb.ClientController.targets(), do: inventory(target, "CLI · #{target}")

    [
      %{
        id: "geared",
        name: "Geared Community",
        files: [{"LICENSE", "License"}, {"NOTICE", "NOTICE"}]
      },
      inventory("beam", "Server"),
      inventory("browser", "Browser"),
      %{id: "cli", name: "Command-line client", files: [{"CLI-LICENSE", "CLI license"}]}
      | clients
    ]
  end

  def available do
    for group <- groups(),
        files = Enum.filter(group.files, fn {file, _} -> regular?(file) end),
        files != [],
        do: %{group | files: files}
  end

  defp inventory(id, name) do
    %{
      id: id,
      name: name,
      files: [
        {"#{id}.cdx.json", "CycloneDX inventory (JSON)"},
        {"#{id}.NOTICES.txt", "License notices"}
      ]
    }
  end

  defp path(file) do
    dir =
      Application.get_env(:geared, :distribution_dir) ||
        Path.join(:code.priv_dir(:geared), "distribution")

    Path.join(dir, file)
  end

  defp regular?(file), do: match?({:ok, %{type: :regular}}, File.lstat(path(file)))

  def download(conn, %{"file" => file}) do
    cond do
      not match?(%{role: "admin", user: %Geared.Accounts.User{}}, conn.assigns.current_scope) ->
        send_resp(conn, 403, "")

      Enum.any?(groups(), &List.keymember?(&1.files, file, 0)) and regular?(file) ->
        type = if String.ends_with?(file, ".json"), do: "application/json", else: "text/plain"

        conn
        |> put_resp_header("cache-control", "private, no-store")
        |> send_download({:file, path(file)}, content_type: type)

      true ->
        send_resp(conn, 404, "")
    end
  end
end
