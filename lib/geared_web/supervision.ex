defmodule GearedWeb.Supervision do
  @moduledoc """
  The supervision load table, for the people page (one row for each person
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
      <table id={@id} class="w-full text-sm">
        <thead>
          <tr>
            <.th>{@first}</.th>
            <.th numeric>Parallel, median / peak</.th>
            <.th numeric>Agent hours</.th>
            <.th numeric>Human hours</.th>
            <.th numeric>Agents waiting</.th>
            <.th numeric>Short prompts / h</.th>
            <.th numeric>Approvals / h</.th>
            <.th numeric>After hours</.th>
            <.th numeric>Long days</.th>
          </tr>
        </thead>
        <tbody class="font-mono text-xs">
          <tr
            :for={{label, link, total, r} <- @rows}
            class={["border-t border-border", total && "bg-muted/40 font-semibold"]}
          >
            <td class="py-2.5 pr-4 font-sans text-sm">
              <.link :if={link} navigate={link} class="hover:text-accent-ink">{label}</.link>
              <span :if={!link}>{label}</span>
            </td>
            <%= if r do %>
              <td class="py-2.5 pr-4 text-right tabular-nums">
                {r.median_peak || "–"} / {r.max_peak || "–"}
              </td>
              <td class="py-2.5 pr-4 text-right tabular-nums">{hours(r.agent_hours)}</td>
              <td
                class="py-2.5 pr-4 text-right tabular-nums"
                title={"#{hours(r.estimated_hours)} estimated from the wait after each turn"}
              >
                {hours(r.human_hours)}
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
              <td colspan="8" class="py-2.5 text-right text-muted-foreground">no sessions</td>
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
      These are signals to talk about with the person, not a score. Only interactive sessions count. Parallel: the highest number of sessions at the same time on each day. Agent hours: time with at least one session active, split at gaps of more than 15 minutes. Human hours: measured by Claude Code, else estimated from the wait after each turn. Agents waiting: the time from the end of a turn to the next prompt, up to 15 minutes each. Short prompts and approvals by hand are per agent hour. After hours: sessions that started before 8:00 or from 19:00 ({Geared.Analytics.timezone()}), or on a weekend. Long days: more than 10 hours from the first to the last agent activity.
    </p>
    """
  end

  defp hours(h) when h < 0.05, do: "0 h"
  defp hours(h), do: "#{:erlang.float_to_binary(h * 1.0, decimals: 1)} h"

  defp per_hour(nil), do: "–"
  defp per_hour(n), do: :erlang.float_to_binary(n * 1.0, decimals: 1)
end
