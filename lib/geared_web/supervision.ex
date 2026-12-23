defmodule GearedWeb.Supervision do
  @moduledoc """
  The table of the agent work of each person, for the people page (one row for each person
  and team) and the person page (one row for each week). The rows come from
  `Geared.Analytics.Supervision`.
  """

  use GearedWeb, :html

  @doc """
  `rows` is a list of `{label, link, total?, row}`. `link` is nil or a path.
  A total row is in bold.
  """
  attr :id, :string, required: true
  attr :first, :string, required: true
  attr :rows, :list, required: true

  def table(assigns) do
    ~H"""
    <div class="overflow-x-auto">
      <table id={@id} phx-hook="MobileTable" class="w-full text-sm">
        <thead>
          <tr>
            <.th>{@first}</.th>
            <.th numeric>Sessions at once, usual / most</.th>
            <.th numeric>Agent hours</.th>
            <.th numeric>Human hours</.th>
            <.th numeric>Typing</.th>
            <.th numeric>Waiting for a reply</.th>
            <.th numeric>Short prompts / h</.th>
            <.th numeric>Approvals / h</.th>
            <.th numeric>After hours</.th>
            <.th numeric>Long days</.th>
          </tr>
        </thead>
        <tbody class="text-xs">
          <tr
            :for={{label, link, total, r} <- @rows}
            class={["border-t border-border", total && "bg-muted/40 font-semibold"]}
          >
            <td class="py-2.5 pr-4 text-sm">
              <GearedWeb.Table.mobile_toggle
                :if={r}
                id={"#{@id}-#{if total, do: "team", else: "person"}-#{URI.encode(label)}-details"}
                label={label}
              />
              <.link :if={link} navigate={link} class="hover:text-accent-ink">{label}</.link>
              <span :if={!link}>{label}</span>
            </td>
            <%= if r do %>
              <td class="py-2.5 pr-4 text-right tabular-nums">
                {r.median_peak || "–"} / {r.max_peak || "–"}
              </td>
              <td data-summary class="py-2.5 pr-4 text-right tabular-nums">{hours(r.agent_hours)}</td>
              <td data-summary class="py-2.5 pr-4 text-right tabular-nums">{hours(r.human_hours)}</td>
              <td class="py-2.5 pr-4 text-right tabular-nums text-muted-foreground">
                {hours(r.keyboard_hours)}
              </td>
              <td class="py-2.5 pr-4 text-right tabular-nums">{hours(r.wait_hours)}</td>
              <td class="py-2.5 pr-4 text-right tabular-nums">{per_hour(r.short_per_hour)}</td>
              <td class="py-2.5 pr-4 text-right tabular-nums">{per_hour(r.approvals_per_hour)}</td>
              <td class="py-2.5 pr-4 text-right tabular-nums">
                {r.after_hours} of {r.sessions}
              </td>
              <td class={["py-2.5 text-right tabular-nums", r.long_days > 0 && "text-warning"]}>
                {r.long_days} of {r.days}
              </td>
            <% else %>
              <td colspan="9" class="py-2.5 text-right text-muted-foreground">
                no sessions
              </td>
            <% end %>
          </tr>
        </tbody>
      </table>
    </div>
    """
  end

  @doc "The caption under each supervision table."
  def note(assigns) do
    ~H"""
    <p class="mt-3 text-xs text-muted-foreground">
      These are signals to talk about with the person. Only interactive sessions count. Sessions at once: the highest number of sessions at the same time for at least one minute on each day, on a usual day (the median) and on the busiest day. Agent hours: time with at least one session in a turn, from a human prompt to the end of the turn. Human hours: the time inside each turn until 15 minutes after the last human action, and the wait after it, merged over parallel sessions. A wait of more than 15 minutes is time away and does not count. Typing: the time a person types, as Claude Code measures it. Waiting for a reply: the time from the end of a turn to the next human prompt or the end of the session, while the agent waits for the person. Short prompts and approvals by hand are per agent hour. After hours: sessions that started before 8:00 or from 19:00 ({Geared.Analytics.timezone()}), or on a weekend. Long days: days with more than 10 agent hours.
    </p>
    """
  end

  defp hours(h) when h < 0.05, do: "0 h"
  defp hours(h), do: "#{:erlang.float_to_binary(h * 1.0, decimals: 1)} h"

  defp per_hour(nil), do: "–"
  defp per_hour(n), do: :erlang.float_to_binary(n * 1.0, decimals: 1)
end
