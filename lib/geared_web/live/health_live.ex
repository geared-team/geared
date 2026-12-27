defmodule GearedWeb.HealthLive do
  @moduledoc """
  The data health page answers one question: can we trust the numbers?
  It follows the page anatomy of `docs/vision.md`:

  1. The question, as the title.
  2. The answer: one sentence with how many people send OpenTelemetry
     and the hook, and the age of the newest event, then one freshness
     line.
  3. Breakdown, two charts: the people who send each signal
     (`Geared.Analytics.Health`), and the hook coverage
     (`hook_coverage/1`).
  4. Rows: which agents and signals each person sends. Admins and leads
     see everyone, and a member only their own row. The page shows only
     states, versions and times, not use.

  `gap/1` is the line that a card shows when it is empty because people
  do not send a signal. It links to this page.
  """

  use GearedWeb, :live_view

  on_mount {GearedWeb.DateRange, "30d"}

  alias Geared.Operations
  alias Geared.Analytics.{Delivery, Health, Readiness}
  alias GearedWeb.{Freshness, PageAnswer}

  @impl true
  def mount(_params, _session, socket), do: {:ok, socket}

  @impl true
  def handle_params(params, _uri, socket) do
    authorize(socket, params, :person, &load/1)
  end

  defp version_label(:lt), do: "Outdated"
  defp version_label(:eq), do: "Matches bundled CLI"
  defp version_label(:gt), do: "Newer than bundled CLI"
  defp version_label(:unknown), do: "Cannot compare versions"

  defp load(socket) do
    filters = DateRange.filters(socket.assigns.range, socket.assigns.access)
    rows = Health.rows(filters)
    summary = Health.summary(rows)
    coverage = hook_coverage(filters)

    assign(socket,
      cli_version: Operations.cli_version(),
      devices: Geared.Activity.SessionDevices.health(filters),
      pricing: Readiness.pricing(filters),
      synced: Freshness.pull_requests(),
      github: Geared.Outcomes.status(),
      anonymous: Enum.any?(rows, &is_nil(&1.person)),
      rows: rows,
      summary: summary,
      by_agent: Health.by_agent(rows),
      coverage: coverage,
      answer: answer(summary, GearedWeb.DateRange.events(socket.assigns.range))
    )
  end

  @doc """
  The hook coverage of `filters`, from `Geared.Analytics.Delivery.hook_coverage/1`,
  the source of `overview.coverage`. The delivery page and its "Install
  the hook" finding read it without a person filter (`GearedWeb.Access`
  at the team level), so this page does the same, and every viewer sees
  the same number on both pages.
  """
  def hook_coverage(filters), do: Delivery.hook_coverage(Map.put(filters, :person, nil))

  @doc """
  The answer sentence: the people who send OpenTelemetry and the hook, and
  the age of the newest event (`data_until` of `GearedWeb.Freshness.events/2`).
  """
  def answer(summary, data_until),
    do: people_words(summary.otel, summary.hook) <> age_words(data_until) <> "."

  defp people_words({_, 0}, {_, 0}), do: "No person sends OpenTelemetry or the hook yet"

  defp people_words({otel, otel_of}, {hook, hook_of}),
    do: "#{otel} of #{otel_of} people send OpenTelemetry and #{hook} of #{hook_of} send the hook"

  defp age_words(%{at: %DateTime{} = at}), do: ", and the newest event arrived #{ago(at)}"
  defp age_words(_data_until), do: ""

  defp pricing_text(%{checked: 0}), do: "No requests in the sample match this view."

  defp pricing_text(%{missing: []}),
    do: "All sampled requests have a reported cost or a model price."

  defp pricing_text(%{missing: models}) do
    names = Enum.join(Enum.take(models, 5), ", ")
    suffix = if length(models) > 5, do: " and others", else: ""
    "Missing prices for #{names}#{suffix}."
  end

  @impl true
  def render(%{loaded: false} = assigns), do: Layouts.loading(assigns)

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} range={@range}>
      <.page_header>
        Data health
        <:subtitle>
          A card counts only the people who send the signal that it needs. A missing signal is not a zero.
        </:subtitle>
      </.page_header>

      <PageAnswer.answer range={@range}>
        {@answer}
      </PageAnswer.answer>

      <details id="health-how" class="group text-sm text-muted-foreground">
        <summary class="cursor-pointer select-none list-none hover:text-foreground">
          <.icon
            name="hero-chevron-right-micro"
            class="size-4 transition-transform group-open:rotate-90"
          /> How does Geared count this?
        </summary>
        <p class="mt-2 max-w-4xl">
          The agents and the Geared client send different signals. When a signal is missing for a person, the cards that need it do not count that person. Set up the signal to complete the pages. The signals and the people use at most the last 30 days of the period. The hook coverage uses the whole period, as on the delivery page.
        </p>
      </details>

      <.card id="chart-readiness" title="Chart readiness">
        <dl class="grid gap-4 text-sm sm:grid-cols-2 lg:grid-cols-4">
          <div id="health-pricing" class="min-w-0">
            <dt class="font-medium">Model prices</dt>
            <dd class="break-words text-muted-foreground">
              {pricing_text(@pricing)}
              <span :if={@pricing.checked > 0} class="block text-xs">
                Checked {@pricing.checked} from the latest requests in this period (up to 500).
              </span>
            </dd>
          </div>
          <div id="health-summaries">
            <dt class="font-medium">Session summaries</dt>
            <dd class="text-muted-foreground">
              <%= if @range.summaries.pending? do %>
                Some summaries are pending across the organization.
                Geared keeps the last summary for each session until the next update.
                For new sessions without a summary, Geared can use raw events.
              <% else %>
                No summaries are pending.
              <% end %>
            </dd>
          </div>
          <div id="health-github">
            <dt class="font-medium">GitHub sync</dt>
            <dd class="text-muted-foreground">
              <Freshness.pull_requests_line id="health-sync-time" data={@synced} />
              <span :if={@github == :no_token}>Automatic sync is off. Set GEARED_GITHUB_TOKEN to enable it.</span>
              <span :if={!@synced.at and @github != :no_token}>
                {if @github == :no_links,
                  do: "No linked pull requests.",
                  else: "No pull requests synced yet."}
              </span>
            </dd>
          </div>
          <div id="health-identity">
            <dt class="font-medium">Session identity</dt>
            <dd class="text-muted-foreground">
              <%= cond do %>
                <% @anonymous -> %>
                  Some sessions have no person. People charts exclude them.
                <% @access.person -> %>
                  This view includes only sessions for the selected person.
                <% Enum.any?(@rows, & &1.last_seen) -> %>
                  All visible sessions have a person.
                <% true -> %>
                  No visible sessions.
              <% end %>
            </dd>
          </div>
        </dl>
        <p id="health-signals" class="mt-3 text-sm text-muted-foreground">
          OpenTelemetry and hook coverage by person appear in the <a
            href="#health-summary"
            class="underline hover:text-foreground"
          >signal breakdown</a>.
        </p>
      </.card>

      <div class="grid gap-6 lg:grid-cols-3">
        <.card id="health-summary" title="People who send each signal" class="lg:col-span-2">
          <ul class="space-y-3 text-sm">
            <li :for={{key, label, section, fix} <- Health.signals()} id={"summary-#{key}"}>
              <div class="flex flex-wrap items-baseline justify-between gap-x-3">
                <span class="font-medium">{label}</span>
                <span class="tabular-nums text-muted-foreground">{coverage(@summary[key])}</span>
              </div>
              <.share_bar part={elem(@summary[key], 0)} total={elem(@summary[key], 1)} />
              <p
                :if={length(@by_agent[key]) > 1}
                id={"summary-#{key}-agents"}
                class="mt-1 text-xs tabular-nums text-muted-foreground"
              >
                By agent: {agents_line(@by_agent[key])} people.
              </p>
              <p :if={missing(@summary[key]) > 0} class="mt-1 text-xs text-muted-foreground">
                {fix}
                <.link navigate={"/setup/more##{section}"} class="underline hover:text-foreground">
                  Open the setup
                </.link>
              </p>
            </li>
          </ul>
        </.card>

        <.card id="hook-coverage" title="Hook coverage">
          <div id="hook-coverage-value" class="text-4xl font-bold leading-none tracking-tight">
            {share_label(@coverage.with_hook, @coverage.otel_sessions)}
          </div>
          <p id="hook-coverage-base" class="mt-3 text-sm text-muted-foreground">
            <%= if @coverage.otel_sessions == 0 do %>
              No Claude Code session with a commit in this period.
            <% else %>
              {@coverage.with_hook} of {@coverage.otel_sessions} Claude Code sessions with a commit also sent the commit through the hook.
            <% end %>
          </p>
          <p
            :if={@coverage.with_hook < @coverage.otel_sessions}
            id="hook-coverage-fix"
            class="mt-2 text-sm text-muted-foreground"
          >
            The delivery numbers miss the commits of the other sessions.
            <.link navigate="/setup/more#claude-hooks" class="underline hover:text-foreground">
              Install the hook
            </.link>
          </p>
          <details class="group mt-3 text-xs text-muted-foreground">
            <summary class="cursor-pointer select-none list-none hover:text-foreground">
              <.icon
                name="hero-chevron-right-micro"
                class="size-3.5 transition-transform group-open:rotate-90"
              /> How is this counted?
            </summary>
            <p class="mt-1.5">
              Claude Code counts its commits in OpenTelemetry, and the hook sends each commit with its SHA and repository. Geared links a pull request to a session only through the hook. Codex sends no commit count, so it is not in this number.
            </p>
          </details>
        </.card>
      </div>

      <.card :if={@devices != []} id="health-devices" title="Devices">
        <p class="mb-3 text-sm text-muted-foreground">
          Each row shows one agent and source for a device in this period. All times are UTC.
          <span :if={@cli_version}>The bundled CLI version is {@cli_version}.</span>
        </p>
        <dl
          :for={device <- @devices}
          class="grid gap-3 border-t border-border py-4 text-sm sm:grid-cols-2 xl:grid-cols-[1.6fr_1fr_1fr_1fr_1fr]"
        >
          <div class="min-w-0">
            <dt class="sr-only">Device</dt>
            <dd class="break-all font-semibold">
              {device.hostname || "Unnamed device"}
              <code :if={device.id} class="block text-xs font-normal text-muted-foreground">{device.id}</code>
            </dd>
          </div>
          <div>
            <dt class="sr-only">Agent and source</dt>
            <dd>
              {agent_label(device.agent)}
              <span class="text-xs text-muted-foreground sm:block">
                {if device.source == "otel",
                  do: "OpenTelemetry",
                  else: "CLI #{device.version || "version unknown"}"}
              </span>
              <span
                :if={device.source == "hook" && device.version && @cli_version}
                class="block text-xs font-medium"
              >
                {version_label(Operations.compare_versions(device.version, @cli_version))}
              </span>
            </dd>
          </div>
          <div
            :for={
              {label, time, age} <- [
                {"Last event", device.time, nil},
                {"Last received", device.received,
                 ago(DateTime.from_naive!(device.received, "Etc/UTC"))}
              ]
            }
            class="flex items-baseline justify-between gap-2 sm:block"
          >
            <dt class="text-xs text-muted-foreground">{label}</dt>
            <dd class="tabular-nums">
              {Calendar.strftime(time, "%Y-%m-%d %H:%M:%S")}
              <span :if={age} class="block text-xs text-muted-foreground">{age}</span>
            </dd>
          </div>
          <div :if={device.source == "hook"}>
            <dt class="text-xs text-muted-foreground">Last reported error</dt>
            <dd>
              {device.error || "None reported"}
              <span :if={device.error_at} class="block text-xs tabular-nums text-muted-foreground">
                {Calendar.strftime(device.error_at, "%Y-%m-%d %H:%M:%S")}
              </span>
            </dd>
          </div>
        </dl>
        <.how id="device-how" summary="How do I read these times?">
          <p>
            Last event uses the device clock. Last received uses the server clock. Delayed events can arrive after newer events.
          </p>
          <p>
            The CLI reports a send error when it reconnects. OpenTelemetry reports host names without installation IDs. Machines can share a name.
          </p>
        </.how>
      </.card>

      <.card id="health-people" title="Signals of each person">
        <div class="overflow-x-auto">
          <table class="w-full text-sm">
            <thead>
              <tr>
                <.th>Person</.th>
                <.th>Agents</.th>
                <.th :for={{key, label, _, _} <- Health.signals()} :if={key != :version}>
                  {label}
                </.th>
                <.th>Client version</.th>
                <.th>Last seen</.th>
              </tr>
            </thead>
            <tbody class="text-xs">
              <tr
                :for={{row, i} <- Enum.with_index(@rows)}
                id={"health-row-#{i}"}
                data-person={row.person}
                class="border-t border-border"
              >
                <td class="py-2.5 pr-4 text-sm">
                  {row.person || "Person unknown"}
                  <span
                    :if={@teams? and row.teams != []}
                    class="block text-xs text-muted-foreground"
                  >
                    {Enum.join(row.teams, ", ")}
                  </span>
                </td>
                <td class="py-2.5 pr-4 text-muted-foreground">
                  {if row.agents == [],
                    do: "None",
                    else: Enum.map_join(row.agents, ", ", &agent_label/1)}
                </td>
                <td
                  :for={{key, _, _, fix} <- Health.signals()}
                  :if={key != :version}
                  class="py-2.5 pr-4"
                  data-signal={key}
                  data-state={row.signals[key].state}
                >
                  <.state key={key} signal={row.signals[key]} fix={fix} />
                </td>
                <td
                  class="py-2.5 pr-4"
                  data-signal="version"
                  data-state={row.signals.version.state}
                >
                  <%= if row.versions == [] do %>
                    <.state key={:version} signal={row.signals.version} fix="" />
                  <% else %>
                    <span :for={{agent, version} <- row.versions} class="block whitespace-nowrap">
                      {agent_label(agent)} {version}
                    </span>
                  <% end %>
                </td>
                <td class="py-2.5 whitespace-nowrap text-muted-foreground">
                  {if row.last_seen, do: ago(row.last_seen), else: "Nothing in this period"}
                </td>
              </tr>
            </tbody>
          </table>
          <.empty :if={@rows == []} range={@range}>No person and no data in this period.</.empty>
        </div>
        <p class="mt-3 text-xs text-muted-foreground">
          Present: the signal arrived. Missing: it did not arrive, but it could.
        </p>
        <details id="health-states" class="group mt-2 text-xs text-muted-foreground">
          <summary class="cursor-pointer select-none list-none hover:text-foreground">
            <.icon
              name="hero-chevron-right-micro"
              class="size-3.5 transition-transform group-open:rotate-90"
            /> What do Missing and Unknown mean?
          </summary>
          <p class="mt-1.5">
            Missing: the person used an agent that can send the signal and had a chance to send it, but it did not arrive. Unknown: no agent of the person sends the signal, or nothing in this period gave a chance to send it. Tool details need a shell or skill call, prompt features and the permission mode need a prompt, and the configuration and the skill list need a session start. The people on a team roster show also without data. People with a missing signal come first.
          </p>
        </details>
      </.card>
    </Layouts.app>
    """
  end

  attr :part, :integer, required: true
  attr :total, :integer, required: true

  # The people who send a signal, out of the people for whom it applies,
  # as a bar. The track is empty when the signal applies to nobody.
  defp share_bar(assigns) do
    ~H"""
    <div class="mt-1.5 h-2 overflow-hidden rounded-full bg-muted" aria-hidden="true">
      <div
        :if={@total > 0}
        class="h-full rounded-full bg-primary"
        style={"width: #{@part / @total * 100}%"}
      />
    </div>
    """
  end

  attr :key, :atom, required: true
  attr :signal, :map, required: true
  attr :fix, :string, required: true

  # A missing cell links the setup section of the first agent that misses
  # the signal, and names the agents.
  defp state(%{signal: %{state: :missing}} = assigns) do
    ~H"""
    <.link
      navigate={"/setup/more##{Health.section(@key, hd(@signal.missing))}"}
      title={@fix}
      class="inline-flex items-center gap-1.5 whitespace-nowrap font-medium text-warning hover:underline"
    >
      <span class="inline-block size-2 rounded-full bg-warning" /> Missing
    </.link>
    <span :if={@signal.missing != [nil]} class="block min-w-24 text-muted-foreground">
      {Enum.map_join(@signal.missing, ", ", &agent_label/1)}
    </span>
    """
  end

  defp state(assigns) do
    ~H"""
    <span class="inline-flex items-center gap-1.5 whitespace-nowrap text-muted-foreground">
      <span class={[
        "inline-block size-2 rounded-full",
        if(@signal.state == :present, do: "bg-success", else: "border border-border")
      ]} />
      {if @signal.state == :present, do: "Present", else: "Unknown"}
    </span>
    <span :if={@signal.at} class="block whitespace-nowrap text-muted-foreground">
      {ago(@signal.at)}
    </span>
    """
  end

  defp missing({present, applicable}), do: applicable - present

  defp coverage({_present, 0}), do: "Unknown for all people"

  defp coverage({present, applicable}),
    do: "#{present} of #{applicable} people, from every agent they use"

  @doc """
  The people who send a signal with each agent, from
  `Geared.Analytics.Health.by_agent/1`, as one list: "Claude Code 21 of
  21, Codex 0 of 19".
  """
  def agents_line(agents),
    do: Enum.map_join(agents, ", ", fn {agent, p, a} -> "#{agent_label(agent)} #{p} of #{a}" end)

  @doc """
  The line of a card that is empty because people do not send `signal`:
  the signal, how many people miss it, and a link to the data health page.
  `gap` is `{missing, applicable}` from `Geared.Analytics.Health.gap/2`,
  or nil. The line shows only when people miss the signal.
  """
  attr :id, :string, required: true
  attr :signal, :atom, required: true
  attr :gap, :any, required: true
  attr :label, :string, default: nil, doc: "the name of the signal, when the card needs another"

  def gap(assigns) do
    ~H"""
    <p :if={match?({m, _} when m > 0, @gap)} id={@id} class="py-2 text-sm text-muted-foreground">
      {@label || label(@signal)}: missing for {elem(@gap, 0)} of {elem(@gap, 1)} people.
      <.link navigate="/data-health" class="underline hover:text-foreground">Data health</.link>
      shows who and how to set it up.
    </p>
    """
  end

  defp label(signal),
    do: Enum.find_value(Health.signals(), fn {k, label, _, _} -> k == signal && label end)
end
