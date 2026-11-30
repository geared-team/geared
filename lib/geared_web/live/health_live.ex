defmodule GearedWeb.HealthLive do
  @moduledoc """
  Which signals each person sends (`Geared.Analytics.Health`). Admins and
  leads see everyone, and a member only their own row. The page shows only states, versions and times, not use.

  `gap/1` is the line that a card shows when it is empty because people
  do not send a signal.
  """

  use GearedWeb, :live_view

  on_mount {GearedWeb.DateRange, "30d"}

  alias Geared.Analytics.Health

  @impl true
  def mount(_params, _session, socket), do: {:ok, socket}

  @impl true
  def handle_params(params, _uri, socket) do
    authorize(socket, params, :person, &load/1)
  end

  defp load(socket) do
    rows = Health.rows(DateRange.filters(socket.assigns.range, socket.assigns.access))
    assign(socket, rows: rows, summary: Health.summary(rows))
  end

  @impl true
  def render(%{loaded: false} = assigns), do: Layouts.loading(assigns)

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} range={@range}>
      <.page_header eyebrow="Health">
        Which signals arrive?
        <:subtitle>
          The agents and the Geared client send different signals. When a signal is missing for a person, the cards that need it do not count that person. A missing signal is not a zero. Set it up to complete the pages. This page reads at most the last 30 days of the period.
        </:subtitle>
      </.page_header>

      <.card id="health-summary" title="Signals">
        <ul class="space-y-2 text-sm">
          <li
            :for={{key, label, section, fix} <- Health.signals()}
            id={"summary-#{key}"}
            class="flex flex-wrap items-baseline gap-x-2"
          >
            <span class="font-medium tabular-nums">{coverage(@summary[key], label)}</span>
            <span :if={missing(@summary[key]) > 0} class="text-muted-foreground">
              {fix}
              <.link navigate={"/setup##{section}"} class="underline hover:text-foreground">
                Open the setup
              </.link>
            </span>
          </li>
        </ul>
      </.card>

      <.card id="health-people" title="People">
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
          <.empty :if={@rows == []}>No person and no data in this period.</.empty>
        </div>
        <p class="mt-3 text-xs text-muted-foreground">
          Present: the signal arrived in this period. Missing: the person used an agent that can send the signal and had a chance to send it, but it did not arrive. Unknown: Geared cannot tell, because no agent of the person sends the signal, or nothing in this period gave a chance to send it. Tool details need a shell or skill call, prompt features and the permission mode need a prompt, and the configuration and the skill list need a session start. The people on a team roster show also without data. People with a missing signal come first.
        </p>
      </.card>
    </Layouts.app>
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
      navigate={"/setup##{Health.section(@key, hd(@signal.missing))}"}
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

  defp coverage({_present, 0}, label), do: "#{label}: unknown for all people in this period."

  defp coverage({present, applicable}, label),
    do: "#{label}: #{present} of #{applicable} people send it."

  @doc """
  The line of a card that is empty because people do not send `signal`:
  the signal, how many people miss it, and a link to the health page.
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
      <.link navigate="/health" class="underline hover:text-foreground">Health</.link>
      shows who and how to set it up.
    </p>
    """
  end

  defp label(signal),
    do: Enum.find_value(Health.signals(), fn {k, label, _, _} -> k == signal && label end)
end
