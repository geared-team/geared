defmodule GearedWeb.DistributionControllerTest do
  use GearedWeb.ConnCase, async: false

  @about "/settings/instance/about"

  if Application.compile_env(:geared, :cloud) do
    test "Cloud has no About page or distribution download route" do
      for path <- [@about, @about <> "/LICENSE"] do
        assert :error == Phoenix.Router.route_info(GearedWeb.Router, "GET", path, "localhost")
      end
    end
  else
    import Phoenix.LiveViewTest
    import Geared.AccountsFixtures

    @moduletag :tmp_dir

    setup %{tmp_dir: dir} do
      Application.put_env(:geared, :distribution_dir, dir)
      on_exit(fn -> Application.delete_env(:geared, :distribution_dir) end)
    end

    test "a source build still shows the running version", %{conn: conn} do
      admin = log_in_user(conn, user_fixture(role: "admin"))
      {:ok, view, _} = live(admin, @about)
      assert has_element?(view, "#about-version", to_string(Application.spec(:geared, :vsn)))
      assert has_element?(view, "#about-empty")
      refute has_element?(view, "#distribution a")
      assert get(admin, @about <> "/LICENSE").status == 404
    end

    test "only the bundled files have links and download as attachments", %{
      conn: conn,
      tmp_dir: dir
    } do
      files =
        ~w(LICENSE NOTICE CLI-LICENSE) ++
          for target <-
                ~w(beam browser aarch64-apple-darwin x86_64-apple-darwin aarch64-unknown-linux-musl x86_64-unknown-linux-musl),
              suffix <- ~w(cdx.json NOTICES.txt),
              do: "#{target}.#{suffix}"

      for file <- files, do: File.write!(Path.join(dir, file), file)

      admin = log_in_user(conn, user_fixture(role: "admin"))
      {:ok, view, _} = live(admin, @about)
      refute has_element?(view, "#about-empty")

      for file <- files do
        url = @about <> "/" <> file
        assert has_element?(view, "#distribution a[download][href='#{url}']")
        download = get(admin, url)
        assert response(download, 200) == file
        assert get_resp_header(download, "cache-control") == ["private, no-store"]

        assert get_resp_header(download, "content-disposition") == [
                 ~s(attachment; filename="#{file}")
               ]
      end
    end

    test "a partial build omits symlinks and unknown names", %{conn: conn, tmp_dir: dir} do
      File.cp!("LICENSE", Path.join(dir, "LICENSE"))
      File.ln_s!("LICENSE", Path.join(dir, "NOTICE"))
      File.write!(Path.join(dir, "extra.cdx.json"), "{}")
      admin = log_in_user(conn, user_fixture(role: "admin"))
      {:ok, view, _} = live(admin, @about)
      assert has_element?(view, "#download-LICENSE")

      for file <- ~w(NOTICE extra.cdx.json browser.cdx.json ..%2FLICENSE) do
        url = @about <> "/" <> file
        refute has_element?(view, "#distribution a[href='#{url}']")
        assert get(admin, url).status == 404
      end
    end

    test "downloads require a signed-in admin even before setup and after demotion", %{
      conn: conn,
      tmp_dir: dir
    } do
      File.cp!("LICENSE", Path.join(dir, "LICENSE"))
      url = @about <> "/LICENSE"
      assert get(conn, url).status == 403
      user = user_fixture(role: "admin")
      user_fixture(role: "admin")
      admin = log_in_user(conn, user)
      assert get(admin, url).status == 200
      assert {:ok, _} = Geared.Accounts.update_user_role(user, "lead")
      assert get(admin, url).status == 403
      assert get(conn, url).status == 302
    end
  end
end
