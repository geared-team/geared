defmodule GearedWeb.ClientController do
  @moduledoc """
  Serves the Geared client that the release image holds: `/install.sh`,
  `/client/latest.json` and the binaries. CI puts them in `priv/client`.
  These routes need no login: the binaries hold no secret, and the token
  stays with the person. Without `latest.json` (a dev server, or an image
  built without the client) every route answers 404 and the Setup page
  shows the manual steps.
  """

  use GearedWeb, :controller

  # Behind a proxy that ends TLS, the script must name the https address.
  plug Plug.RewriteOn, [:x_forwarded_proto]

  @targets ~w(aarch64-apple-darwin x86_64-apple-darwin x86_64-unknown-linux-musl
              aarch64-unknown-linux-musl)

  def targets, do: @targets

  # The only file names that `/client/:file` serves.
  @files Enum.flat_map(@targets, &["geared-#{&1}", "#{&1}.NOTICES.txt"])

  # The URL goes into the script, so only a plain address passes.
  @plain_url ~r"\Ahttps?://(\[[0-9A-Fa-f:.]+\]|[A-Za-z0-9.-]+)(:[0-9]{1,5})?(/[A-Za-z0-9._~/-]*)?\z"

  @missing "This Geared server has no client binaries. Follow the manual steps on the Setup page.\n"

  defp dir,
    do: Application.get_env(:geared, :client_dir) || Application.app_dir(:geared, "priv/client")

  @doc "The `latest.json` of the image, or nil when the image has no client."
  def latest do
    with {:ok, text} <- File.read(Path.join(dir(), "latest.json")),
         {:ok, %{"version" => version, "targets" => %{}} = latest} when is_binary(version) <-
           JSON.decode(text) do
      latest
    else
      _ -> nil
    end
  end

  @doc """
  The URL that the agents use: GEARED_INGEST_URL, else the address of the
  request, so the commands work by name, by IP address and behind a proxy.
  `localhost` becomes 127.0.0.1: an agent can try ::1 first, and Docker
  Compose publishes the port only on 127.0.0.1.
  """
  def server_url(uri), do: Geared.Instance.server_url(uri)

  def download_url(uri), do: Geared.Instance.download_url(uri)

  def latest_json(conn, _params) do
    if latest(),
      do:
        conn |> put_resp_content_type("application/json") |> send_file(200, path("latest.json")),
      else: missing(conn)
  end

  def file(conn, %{"file" => file}) do
    if file in @files and latest() != nil and File.regular?(path(file)) do
      conn
      |> put_resp_content_type("application/octet-stream")
      |> send_file(200, path(file))
    else
      missing(conn)
    end
  end

  def install(conn, _params) do
    url =
      conn
      |> request_url()
      |> URI.parse()
      |> server_url()
      |> String.trim_trailing("/")

    download = download_url(URI.parse(request_url(conn)))

    case latest() do
      nil ->
        missing(conn)

      latest ->
        if url =~ @plain_url and download =~ @plain_url do
          conn
          |> put_resp_content_type("text/plain")
          |> send_resp(200, script(url, download, latest))
        else
          conn
          |> put_resp_content_type("text/plain")
          |> send_resp(400, "The server URL #{inspect(url)} cannot go into a script.\n")
        end
    end
  end

  def token_install(binary, server) do
    """
    bash -c 'IFS= read -rs -p "Geared token: " token </dev/tty || exit 1
    echo >&2
    builtin printf "%s\\n" "$token" | "$@"' sh #{binary} install --server #{server} --token-stdin\
    """
  end

  defp path(file), do: Path.join(dir(), file)

  defp missing(conn) do
    conn |> put_resp_content_type("text/plain") |> send_resp(404, @missing)
  end

  # The file name and the SHA-256 of each target in `latest.json`. A value
  # that is not 64 hex digits never goes into the script.
  defp script(url, download, latest) do
    cases =
      for target <- @targets,
          sum = get_in(latest, ["targets", target, "sha256"]),
          notices = get_in(latest, ["targets", target, "notices_sha256"]) || "",
          is_binary(sum) and sum =~ ~r/\A[0-9a-f]{64}\z/,
          is_binary(notices) and notices =~ ~r/\A(?:[0-9a-f]{64})?\z/ do
        "    #{target}) notices=#{notices}; sum=#{sum} ;;\n"
      end

    """
    #!/bin/sh
    # Installs the Geared client from #{download} to ~/.local/bin/geared and adds
    # its hooks to Claude Code, and to Codex when ~/.codex exists.
    # Usage: curl -fsSL #{download}/install.sh | sh -s -- --token-stdin
    set -eu

    main() {
      server='#{url}'
      case "$#:${1:-}" in
        0: | 1:--token-stdin) ;;
        *) fail "Use --token-stdin to enter a token." ;;
      esac
      case "$(uname -s)" in
        Darwin) os=apple-darwin ;;
        Linux) os=unknown-linux-musl ;;
        *) fail "Geared has no client for $(uname -s)." ;;
      esac
      case "$(uname -m)" in
        arm64 | aarch64) cpu=aarch64 ;;
        x86_64 | amd64) cpu=x86_64 ;;
        *) fail "Geared has no client for $(uname -m)." ;;
      esac
      target="$cpu-$os"
      case "$target" in
    #{cases}    *) fail "This Geared server has no client for $target." ;;
      esac

      dir="$HOME/.local/bin"
      bin="$dir/geared"
      mkdir -p "$dir"
      tmp=$(mktemp "$dir/.geared-download.XXXXXXXX")
      trap 'rm -f "$tmp" "$tmp.notices"' EXIT
      curl -fsSL "#{download}/client/geared-$target" -o "$tmp"
      [ "$(sha256 "$tmp")" = "$sum" ] || fail "The SHA-256 of the download is wrong. Nothing changed."
      if [ -n "$notices" ]; then
        curl -fsSL "#{download}/client/$target.NOTICES.txt" -o "$tmp.notices"
        [ "$(sha256 "$tmp.notices")" = "$notices" ] || fail "The license notices failed verification."
        mkdir -p "$HOME/.local/share/geared"
        mv -f "$tmp.notices" "$HOME/.local/share/geared/NOTICES.txt"
      fi
      chmod 755 "$tmp"
      mv -f "$tmp" "$bin"

      if [ "$#" -eq 1 ]; then
        #{token_install(~s("$bin"), ~s("$server"))}
      else
        "$bin" install --server "$server"
      fi
      echo "Restart Claude Code to load the hooks. Run 'geared update' to get a new client later."
      case ":$PATH:" in
        *":$dir:"*) ;;
        *) echo "Add $dir to PATH to run geared by name. The hooks do not need it." ;;
      esac
    }

    fail() {
      echo "geared: $1" >&2
      exit 1
    }

    sha256() {
      if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | cut -d ' ' -f 1
      else
        shasum -a 256 "$1" | cut -d ' ' -f 1
      fi
    }

    main "$@"
    """
  end
end
