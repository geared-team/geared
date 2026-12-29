defmodule GearedWeb.InstanceUpdates do
  use GearedWeb, :html

  alias Geared.Operations.Updates

  attr :tag, :string, required: true

  def changelog(assigns) do
    ~H"""
    <a
      class="text-accent-ink underline"
      href={"https://github.com/geared-team/geared/blob/#{@tag}/CHANGELOG.md"}
    >View changelog</a>
    """
  end

  attr :update, :map, default: nil

  def updates(assigns) do
    assigns = assign(assigns, current: Updates.current(), approved: Updates.approved())

    ~H"""
    <.card id="instance-updates" title="Server updates">
      <div class="space-y-4 text-sm">
        <div class="flex flex-wrap items-center justify-between gap-3">
          <p>Running Geared <strong>{@current}</strong></p>
          <.button
            id="check-updates"
            type="button"
            phx-click="check-updates"
            phx-disable-with="Checking…"
          >
            Check for updates
          </.button>
        </div>
        <p class="text-muted-foreground">
          <%= if @approved == "" do %>
            When you check for updates, the server contacts GitHub. It sends no workspace data.
            Set GEARED_AVAILABLE_VERSION to an approved version for offline checks.
          <% else %>
            Geared checks the approved version {@approved} without contacting GitHub.
          <% end %>
          Geared never installs updates automatically.
        </p>
        <div id="update-result" role="status" class="space-y-2">
          <%= if @update do %>
            <%= case @update.release do %>
              <% :unavailable -> %>
                <p>Geared could not check GitHub. Try again later or use an approved version.</p>
              <% :unpublished -> %>
                <p>GitHub returned no public release.</p>
              <% :invalid -> %>
                <p>
                  Geared could not compare versions. Check the release tag and the installed version.
                </p>
              <% release -> %>
                <p>
                  <strong>{message(release.order)}</strong>
                  <a
                    class="underline"
                    href={"https://github.com/geared-team/geared/releases/tag/#{release.tag}"}
                  >
                    {release.tag} release notes and downloads
                  </a>
                  <.changelog tag={release.tag} />
                </p>
                <p>
                  Current client: {@update.cli || "not bundled"}.
                  Release client: {release.cli || "check client.json in the release bundle"}.
                </p>
                <p :if={release.order == :lt && release.cli && release.cli != @update.cli}>
                  The client builds differ. Upgrade the server first. Test the bundled client before rollout.
                </p>
            <% end %>
            <p id="update-backup">
              <%= case @update.backup do %>
                <% %DateTime{} = time -> %>
                  Last local archive: {Calendar.strftime(time, "%Y-%m-%d %H:%M UTC")}. Test the restore before you upgrade.
                <% :unavailable -> %>
                  Geared cannot read the backup directory. Check access before you upgrade.
                <% _ -> %>
                  Geared found no local backup. Make a backup before you upgrade.
              <% end %>
            </p>
          <% end %>
        </div>
        <details>
          <summary class="cursor-pointer font-medium">Upgrade and recovery steps</summary>
          <ol class="mt-2 list-decimal space-y-2 pl-5">
            <li>
              Verify the new bundle and image signatures. Review database migrations and client requirements in the release notes.
            </li>
            <li>
              Keep the old bundle and settings. Pause ingestion. Stop the stack without deleting volumes.
            </li>
            <li>
              Save the database, db_password, data, Caddy volumes and external secrets together. Test the restore on an isolated host.
            </li>
            <li>
              Start the new bundle with the same Compose project and options. Startup applies migrations. Run
              <code>bin/geared-server doctor</code> in the server container.
            </li>
            <li>
              Check historical totals and a test event before you resume ingestion. To roll back, restore the snapshot and matching release together.
            </li>
          </ol>
          <pre class="mt-3 overflow-x-auto rounded-lg bg-muted p-3 text-xs"><code>docker compose up -d --wait
    docker compose exec geared bin/geared-server doctor</code></pre>
          <a
            class="mt-3 inline-block underline"
            href="https://github.com/geared-team/geared/blob/main/docs/releases.md#upgrade"
          >
            Open the Compose upgrade guide
          </a>
        </details>
      </div>
    </.card>
    """
  end

  defp message(:lt), do: "An update is available."
  defp message(:eq), do: "The versions match."
  defp message(:gt), do: "Your server is newer. Do not downgrade the image."
end
