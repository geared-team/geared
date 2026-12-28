defmodule GearedWeb.ClientControllerTest do
  # Not async: the tests change application config.
  use GearedWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  @tag :tmp_dir
  test "without latest.json the routes answer 404 and the Setup page shows the manual steps",
       %{conn: conn, tmp_dir: dir} do
    Application.put_env(:geared, :client_dir, dir)
    on_exit(fn -> Application.delete_env(:geared, :client_dir) end)
    File.write!(Path.join(dir, "geared-x86_64-unknown-linux-musl"), "binary")

    for path <- ~w(/install.sh /client/latest.json /client/geared-x86_64-unknown-linux-musl) do
      response = get(build_conn(), path)
      assert response.status == 404, path
      assert response.resp_body =~ "manual steps"
    end

    {:ok, lv, _html} = live(conn, ~p"/setup/more")
    refute has_element?(lv, "#install-client")
    assert has_element?(lv, "#manual-client[open] #claude-hooks")
  end

  @tag :tmp_dir
  test "with binaries, anyone gets the script, latest.json and the allow-listed files",
       %{conn: conn, tmp_dir: dir} do
    Application.put_env(:geared, :client_dir, dir)
    on_exit(fn -> Application.delete_env(:geared, :client_dir) end)
    notices = :crypto.hash(:sha256, "terms") |> Base.encode16(case: :lower)
    sum = :crypto.hash(:sha256, "linux binary") |> Base.encode16(case: :lower)

    File.write!(
      Path.join(dir, "latest.json"),
      JSON.encode!(%{
        "version" => "0.1.0+abc",
        "targets" => %{
          "x86_64-unknown-linux-musl" => %{
            "file" => "geared-x86_64-unknown-linux-musl",
            "sha256" => sum,
            "notices_sha256" => notices
          },
          "aarch64-apple-darwin" => %{"file" => "geared-aarch64-apple-darwin", "sha256" => "bad"}
        }
      })
    )

    File.write!(Path.join(dir, "geared-x86_64-unknown-linux-musl"), "linux binary")
    File.write!(Path.join(dir, "x86_64-unknown-linux-musl.NOTICES.txt"), "terms")

    assert get(build_conn(), "/client/x86_64-unknown-linux-musl.NOTICES.txt") |> response(200) ==
             "terms"

    File.write!(Path.join(dir, "notes.txt"), "not a client")

    script = get(build_conn(), "/install.sh")
    assert script.status == 200
    assert script.resp_body =~ "server='http://www.example.com'"
    assert script.resp_body =~ "x86_64-unknown-linux-musl) notices=#{notices}; sum=#{sum} ;;"
    # A checksum that is not 64 hex digits stays out of the script.
    refute script.resp_body =~ "aarch64-apple-darwin) "

    path = Path.join(dir, "install.sh")
    File.write!(path, script.resp_body)
    assert {_, 0} = System.cmd("sh", ["-n", path])
    assert script.resp_body =~ ~s("$bin" install --server "$server" --token-stdin)
    refute script.resp_body =~ "--token "

    assert {failure, 1} =
             System.cmd("sh", [path, "unexpected"],
               env: [{"HOME", dir}, {"PATH", dir}],
               stderr_to_stdout: true
             )

    assert failure =~ "Use --token-stdin"

    behind_proxy =
      build_conn() |> put_req_header("x-forwarded-proto", "https") |> get("/install.sh")

    assert behind_proxy.resp_body =~ "server='https://www.example.com'"

    assert %{"version" => "0.1.0+abc"} =
             build_conn() |> get("/client/latest.json") |> json_response(200)

    assert build_conn() |> get("/client/geared-x86_64-unknown-linux-musl") |> response(200) ==
             "linux binary"

    # Only the allow-listed names, and only when the file is there.
    assert build_conn() |> get("/client/notes.txt") |> response(404)
    assert build_conn() |> get("/client/geared-aarch64-apple-darwin") |> response(404)

    {:ok, lv, _html} = live(conn, ~p"/setup")

    assert has_element?(
             lv,
             "#install-client",
             "curl -fsSL http://www.example.com/install.sh | sh"
           )

    lv |> form("#token-paste-form", %{"token" => "gt_abc"}) |> render_change()
    assert has_element?(lv, "#install-client", "install.sh | sh -s -- --token-stdin")
    refute has_element?(lv, "#install-client", "gt_abc")

    lv |> element("#make-token") |> render_click()
    [token] = Regex.run(~r/gt_[A-Za-z0-9_-]+/, render(element(lv, "#new-token")))
    refute has_element?(lv, "#install-client", token)

    lv |> form("#token-paste-form", %{"token" => ""}) |> render_change()
    assert has_element?(lv, "#install-client", "--token-stdin")

    lv |> element("#setup-tab-more") |> render_click()
    refute has_element?(lv, "#manual-client[open]")
    assert has_element?(lv, "#manual-client #claude-hooks")

    Application.put_env(:geared, :ingest_url, "https://ingest.example.org")
    on_exit(fn -> Application.delete_env(:geared, :ingest_url) end)
    split = build_conn() |> get("/install.sh") |> response(200)
    assert split =~ "server='https://ingest.example.org'"
    assert split =~ "http://www.example.com/client/geared-$target"
    refute split =~ "ingest.example.org/client/"
  end

  @tag :tmp_dir
  test "a server URL that is not a plain address never goes into the script", %{tmp_dir: dir} do
    Application.put_env(:geared, :client_dir, dir)
    Application.put_env(:geared, :ingest_url, "https://geared.example/'; rm -rf ~; '")

    on_exit(fn ->
      Application.delete_env(:geared, :client_dir)
      Application.delete_env(:geared, :ingest_url)
    end)

    File.write!(Path.join(dir, "latest.json"), ~s({"version": "1", "targets": {}}))

    assert build_conn() |> get("/install.sh") |> response(400) =~ "cannot go into a script"
  end
end
