defmodule GearedWeb.ChangesLive do
  @moduledoc """
  The changes that people marked, and the numbers before and after the
  selected one. `Geared.Annotations` decides who sees and adds each one.
  `Geared.Annotations.Comparison` has the window rules.
  """

  use GearedWeb, :live_view

  alias Geared.{Accounts, Analytics, Annotations}
  alias Geared.Annotations.{Comparison, Impact}
  alias GearedWeb.StatViz

  @impl true
  def mount(_params, _session, socket) do
    {:ok, assign(socket, form: to_form(Annotations.change()), timezone: Analytics.timezone())}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    days =
      Enum.find(Comparison.days(), 14, &(Integer.to_string(&1) == params["days"]))

    authorize(socket, Map.take(params, ["team"]), :team, &load(&1, params["id"], days))
  end

  defp load(socket, id, days) do
    scope = socket.assigns.current_scope
    annotations = Annotations.list(socket.assigns.access.teams)

    selected =
      Enum.find(annotations, &(Integer.to_string(&1.id) == id)) || List.first(annotations)

    comparison = selected && compare(scope, selected, days)

    assign(socket,
      days: days,
      annotations: annotations,
      selected: selected,
      comparison: comparison,
      impact: selected && Impact.estimate(selected, socket.assigns.access, annotations),
      overlaps:
        if(comparison,
          do: Comparison.overlaps(selected, annotations, comparison.windows),
          else: []
        ),
      team_options: team_options(scope)
    )
  end

  # The filters of the comparison come from the same rule as every page:
  # the scope of the viewer with the team of the annotation.
  defp compare(scope, annotation, days) do
    case Accounts.analytics_filters(scope, %{"team" => annotation.team}, :team) do
      {:ok, filters} -> Comparison.compare(annotation, filters, days)
      :error -> nil
    end
  end

  defp team_options(%{role: "admin"} = scope),
    do: [{"All teams", ""} | Analytics.teams(scope.teams)]

  defp team_options(%{role: "lead"} = scope), do: Analytics.teams(scope.teams)
  defp team_options(_scope), do: []

  @impl true
  def handle_event("validate", %{"annotation" => params}, socket) do
    {:noreply, assign(socket, form: to_form(Annotations.change(params), action: :validate))}
  end

  def handle_event("save", %{"annotation" => params}, socket) do
    case Annotations.create(socket.assigns.current_scope, params) do
      {:ok, annotation} ->
        {:noreply,
         socket
         |> put_flash(:info, "Change added.")
         |> assign(form: to_form(Annotations.change()))
         |> push_patch(to: ~p"/changes?#{%{id: annotation.id, days: socket.assigns.days}}")}

      {:error, changeset} ->
        {:noreply, assign(socket, form: to_form(changeset, action: :insert))}
    end
  end

  def handle_event("delete", %{"id" => id}, socket) do
    with %{} = annotation <-
           Enum.find(socket.assigns.annotations, &(Integer.to_string(&1.id) == id)),
         {:ok, _} <- Annotations.delete(socket.assigns.current_scope, annotation) do
      {:noreply, socket |> put_flash(:info, "Change removed.") |> push_patch(to: ~p"/changes")}
    else
      _ -> {:noreply, put_flash(socket, :error, "You cannot remove this change.")}
    end
  end

  @impl true
  def render(%{loaded: false} = assigns), do: Layouts.loading(assigns)

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path={~p"/changes"}>
      <.page_header eyebrow="Changes">
        Before and after
        <:subtitle>
          Mark a change, such as a new default model or a new CLAUDE.md. Geared compares the same length of time before and after it.
        </:subtitle>
      </.page_header>

      <div class="grid items-start gap-3 lg:grid-cols-3">
        <div class="space-y-3">
          <.card :if={@team_options != []} id="add-change" title="Add a change">
            <.form for={@form} id="annotation-form" phx-change="validate" phx-submit="save">
              <.input
                field={@form[:local_at]}
                type="datetime-local"
                label={"Date and time (#{@timezone})"}
                required
              />
              <.input
                field={@form[:title]}
                label="Title"
                maxlength="80"
                placeholder="Default model is now Opus 5.5"
                required
              />
              <.input field={@form[:note]} label="Note (optional)" maxlength="2000" />
              <.input field={@form[:team]} type="select" label="Team" options={@team_options} />
              <.input field={@form[:repo]} label="Repository (optional)" placeholder="acme/api" />
              <.button type="submit" variant="primary" class="mt-2">Add change</.button>
            </.form>
          </.card>

          <.card id="changes" title="Changes">
            <ul class="divide-y divide-border">
              <li :for={a <- @annotations} id={"change-#{a.id}"} class="py-2">
                <.link
                  patch={~p"/changes?#{%{id: a.id, days: @days}}"}
                  class={[
                    "block rounded-lg px-2 py-1.5 transition hover:bg-muted",
                    @selected && @selected.id == a.id && "bg-muted"
                  ]}
                >
                  <span class="block text-sm font-medium">{a.title}</span>
                  <span class="block text-[11px] text-muted-foreground">
                    {Calendar.strftime(a.local_at, "%b %-d, %Y %H:%M")} · {scope_label(a)}
                  </span>
                </.link>
              </li>
            </ul>
            <.empty :if={@annotations == []}>No changes yet.</.empty>
          </.card>
        </div>

        <div class="space-y-3 lg:col-span-2">
          <.card :if={@selected} id="comparison" title="What changed in the same period">
            <div class="flex flex-wrap items-start justify-between gap-3">
              <div class="min-w-0">
                <h2 class="text-xl font-bold">
                  {@selected.title}
                </h2>
                <p class="text-[11px] text-muted-foreground">
                  {Calendar.strftime(@selected.local_at, "%b %-d, %Y %H:%M")} {@timezone} · {scope_label(
                    @selected
                  )}
                </p>
                <p :if={@selected.note} class="mt-2 text-sm text-muted-foreground">
                  {@selected.note}
                </p>
              </div>
              <div class="flex items-center gap-2">
                <.pill_group>
                  <.pill
                    :for={d <- Comparison.days()}
                    id={"days-#{d}"}
                    active={d == @days}
                    patch={~p"/changes?#{%{id: @selected.id, days: d}}"}
                  >
                    {d} days
                  </.pill>
                </.pill_group>
                <.button
                  :if={Annotations.can_manage?(@current_scope, @selected.team)}
                  id="delete-change"
                  variant="ghost"
                  phx-click="delete"
                  phx-value-id={@selected.id}
                  data-confirm="Remove this change?"
                >
                  <.icon name="hero-trash-micro" class="size-4" /> Remove
                </.button>
              </div>
            </div>

            <div :if={@comparison} class="mt-4 space-y-3">
              <p
                :if={@comparison.windows.length > 0}
                id="windows"
                class="text-sm text-muted-foreground"
              >
                {windows_text(@selected, @comparison.windows)}
                <span id="window-sessions">
                  Sessions:
                  <.link
                    :for={{side, label} <- [before: "before", after: "after"]}
                    id={"window-sessions-#{side}"}
                    navigate={window_sessions(@selected, @comparison.windows, side, @access)}
                    class="mr-1 font-medium text-accent-ink hover:underline"
                  >
                    {label}
                  </.link>
                </span>
              </p>

              <.notice
                :if={
                  @comparison.windows.length > 0 and
                    @comparison.windows.length < @comparison.windows.full
                }
                id="partial"
              >
                The after window is not complete. It covers {days_text(@comparison.windows.length)} of {@days} days, so the before window covers the same {days_text(
                  @comparison.windows.length
                )}.
              </.notice>

              <.notice
                :if={@overlaps != []}
                id="overlap"
                tone={:warning}
              >
                Two changes overlap. These changes for the same teams fall inside the windows: {Enum.map_join(
                  @overlaps,
                  ", ",
                  &"#{&1.title} (#{Calendar.strftime(&1.local_at, "%b %-d")})"
                )}. The numbers show the result of all of them.
              </.notice>

              <.notice :if={@comparison.status == :not_started} id="not-started">
                The after window has not started yet. Geared compares the numbers after the change.
              </.notice>

              <.notice :if={@comparison.status == :no_before} id="no-before">
                Geared has no data for the whole before window. It compares only full windows.
              </.notice>

              <div :if={@comparison.status == :ok} class="overflow-x-auto">
                <table id="metrics" class="w-full text-sm">
                  <thead>
                    <tr>
                      <.th>Metric</.th>
                      <.th numeric>Before</.th>
                      <.th numeric>After</.th>
                      <.th numeric>Change</.th>
                      <.th numeric>Sample</.th>
                    </tr>
                  </thead>
                  <tbody class="text-xs">
                    <tr
                      :for={row <- @comparison.rows}
                      id={"metric-#{row_id(row.key)}"}
                      class="border-t border-border"
                    >
                      <td class="py-2.5 pr-4 text-sm">{row.label}</td>
                      <td class="py-2.5 pr-4 text-right tabular-nums">
                        {value(row.unit, row.before)}
                      </td>
                      <td class="py-2.5 pr-4 text-right tabular-nums">
                        {value(row.unit, row.after)}
                      </td>
                      <td class="py-2.5 pr-4 text-right">
                        <span
                          :if={row.status == :ok}
                          class={["rounded-md px-1.5 py-0.5 tabular-nums", tone_class(row)]}
                        >
                          {change_text(row.change)}
                        </span>
                        <span
                          :if={row.status == :small}
                          class="rounded-md bg-muted px-1.5 py-0.5 tabular-nums text-muted-foreground"
                        >
                          {change_text(row.change)}, too few
                        </span>
                        <span :if={row.status == :unknown} class="text-muted-foreground">
                          Not known
                        </span>
                      </td>
                      <td class="py-2.5 text-right tabular-nums text-muted-foreground">
                        {elem(row.sample, 0)} → {elem(row.sample, 1)} {row.per}
                      </td>
                    </tr>
                  </tbody>
                </table>
              </div>

              <p :if={@comparison.status == :ok} class="text-xs text-muted-foreground">
                These numbers show what changed in the same period. They do not show that this change caused it. The session lists cover whole days, so they can have more sessions than the sample. A change has color only when both windows reach the minimum sample: {min_text()}. Below the minimum, the change is gray and says too few. Code survival compares both windows at the same age after the merge. Recent merges had less time for a revert, so the escape rate of the after window can be low at first.
                <span :if={@selected.repo}>
                  The repository is a label. The numbers cover the whole team.
                </span>
              </p>
            </div>
          </.card>

          <.card :if={@impact} id="impact" title="Change impact by week">
            <.impact impact={@impact} />
          </.card>

          <.card :if={is_nil(@selected)} id="comparison-empty" title="What changed in the same period">
            <.empty>Add a change to compare the numbers before and after it.</.empty>
          </.card>
        </div>
      </div>
    </Layouts.app>
    """
  end

  attr :impact, :map, required: true

  defp impact(%{impact: %{status: :ok}} = assigns) do
    ~H"""
    <div class="space-y-3">
      <p id="impact-groups" class="text-sm text-muted-foreground">
        With the change: {@impact.team || "all teams"}. Comparison: {if(@impact.control == [],
          do: "none",
          else: Enum.join(@impact.control, ", ")
        )}. {length(@impact.weeks)} weeks.
      </p>
      <p
        :for={{method, labels} <- methods(@impact.metrics)}
        id={"impact-method-#{method}"}
        class="text-sm"
      >
        {case method do
          :comparison ->
            "Method for #{labels}: a comparison with the teams without the change."

          :own_history when is_nil(@impact.team) ->
            "Method for #{labels}: the weeks of the same teams before the change. The change applies to every team, so no team is left for a comparison."

          :own_history ->
            "Method for #{labels}: the weeks of the same teams before the change. Fewer than #{Impact.minimums().control_teams} teams without the change have enough data for a comparison."
        end}
      </p>
      <.notice :if={own_history?(@impact.metrics)} id="impact-limit" tone={:warning}>
        Without comparison teams, the effect also includes everything else that changed in the same weeks, such as the season, team changes or other changes. So it is weaker evidence than a comparison with other teams.
      </.notice>
      <.notice :if={@impact.overlaps != []} id="impact-overlap" tone={:warning}>
        Other changes fall inside these weeks: {Enum.map_join(@impact.overlaps, ", ", & &1.title)}.
      </.notice>
      <div class="flex flex-wrap gap-x-4 gap-y-1 text-xs text-muted-foreground">
        <span class="flex items-center gap-1.5">
          <span class="inline-block h-0.5 w-4 rounded" style="background: var(--chart-1)" />
          Teams with the change
        </span>
        <span
          :if={Enum.any?(@impact.metrics, fn m -> Enum.any?(m.series, & &1.expected) end)}
          class="flex items-center gap-1.5"
        >
          <span class="inline-block h-0.5 w-4 rounded" style="background: var(--muted-foreground)" />
          Comparison teams, moved to the same level before the change
        </span>
        <span :if={own_history?(@impact.metrics)} class="flex items-center gap-1.5">
          <span
            class="inline-block w-4 border-t-2 border-dashed"
            style="border-color: var(--muted-foreground)"
          /> Mean before and mean after the change
        </span>
      </div>
      <div class="space-y-5">
        <div :for={m <- @impact.metrics} id={"impact-#{m.key}"} class="min-w-0 space-y-1">
          <h3 class="text-sm font-semibold">{m.label}: {m.per}</h3>
          <p :if={m.status == :ok} class="text-xs">
            Effect <span class="font-semibold tabular-nums">{effect(m.unit, m.effect)}</span>
            <span class="text-muted-foreground">
              (95% band {effect(m.unit, m.low)} to {effect(m.unit, m.high)})
            </span>
          </p>
          <p :if={m.status == :small} class="text-xs text-muted-foreground">
            Not enough data. Team weeks with the change: {m.counts.treated_before} before, {m.counts.treated_after} after, in {m.own_weeks.before} and {m.own_weeks.after} calendar weeks. Team weeks without it: {m.counts.control_before} before, {m.counts.control_after} after. Comparison teams with a value: {m.control_teams}.
          </p>
          <StatViz.impact
            id={"impact-chart-#{m.key}"}
            metric={m}
            format={&value(m.unit, &1)}
            tick={&tick(m.unit, &1)}
            effect_format={&effect(m.unit, &1)}
          />
        </div>
      </div>
      <p class="text-xs text-muted-foreground">
        Effect with comparison teams: the change of the teams with the change minus the change of the comparison teams. Effect without comparison teams: for each team, the mean of the weeks after the change minus the mean of the weeks before it, then the average over the teams. Band: 2.5% to 97.5% of 2,000 bootstrap samples of the team weeks. A comparison needs {Impact.minimums().team_weeks} team weeks in each group before and after, and {Impact.minimums().control_teams} comparison teams. Without it, the teams with the change need values in {Impact.minimums().team_weeks} calendar weeks before and after. This does not prove that the change caused the difference.
      </p>
    </div>
    """
  end

  defp impact(assigns) do
    ~H"""
    <.notice id="impact-none">
      {case @impact.status do
        :not_started -> "No complete week after the change yet."
        :no_before -> "Geared has no complete week of data before the change."
      end}
    </.notice>
    """
  end

  # The metrics with an effect, by method, as "Leverage, Cost and Slip".
  defp methods(metrics) do
    for method <- [:comparison, :own_history],
        labels = for(m <- metrics, m.method == method, do: m.label),
        labels != [] do
      {method, and_join(labels)}
    end
  end

  defp and_join([one]), do: one

  defp and_join(labels) do
    {rest, [last]} = Enum.split(labels, -1)
    Enum.join(rest, ", ") <> " and " <> last
  end

  defp own_history?(metrics), do: Enum.any?(metrics, &(&1.method == :own_history))

  defp tick(:ratio, v), do: :erlang.float_to_binary(v * 1.0, decimals: 2)
  defp tick(:usd, v), do: "$#{round(v)}"
  defp tick(:share, v), do: "#{round(v * 100)}%"

  defp effect(_unit, nil), do: "–"

  defp effect(:ratio, v),
    do: "#{plus(v)}#{:erlang.float_to_binary(abs(v) * 1.0, decimals: 2)} per h"

  defp effect(:usd, v), do: "#{plus(v)}$#{:erlang.float_to_binary(abs(v) * 1.0, decimals: 2)}"

  defp effect(:share, v),
    do: "#{plus(v)}#{:erlang.float_to_binary(abs(v) * 100.0, decimals: 1)} pts"

  defp plus(v) when v < 0, do: "−"
  defp plus(_v), do: "+"

  attr :id, :string, required: true
  attr :tone, :atom, default: :info
  slot :inner_block, required: true

  defp notice(assigns) do
    ~H"""
    <p
      id={@id}
      class={[
        "flex items-start gap-2 rounded-lg px-3 py-2 text-sm",
        if(@tone == :warning,
          do: "bg-warning/15 text-warning",
          else: "bg-muted text-muted-foreground"
        )
      ]}
    >
      <.icon
        name={
          if(@tone == :warning,
            do: "hero-exclamation-triangle-micro",
            else: "hero-information-circle-micro"
          )
        }
        class="mt-0.5 size-4 shrink-0"
      />
      <span>{render_slot(@inner_block)}</span>
    </p>
    """
  end

  defp scope_label(%{team: nil, repo: nil}), do: "All teams"
  defp scope_label(%{team: nil, repo: repo}), do: "All teams, #{repo}"
  defp scope_label(%{team: team, repo: nil}), do: team
  defp scope_label(%{team: team, repo: repo}), do: "#{team}, #{repo}"

  # Window times in the dashboard time zone, from the local time of the
  # annotation.
  defp windows_text(annotation, %{length: length}) do
    at = annotation.local_at
    fmt = &Calendar.strftime(&1, "%b %-d %H:%M")

    "Before: #{fmt.(NaiveDateTime.add(at, -length))} to #{fmt.(at)}. After: #{fmt.(at)} to #{fmt.(NaiveDateTime.add(at, length))}."
  end

  # The sessions list of a window, for the team of the change. The list
  # takes whole local days, so it can have more sessions than the window.
  defp window_sessions(annotation, %{length: length}, side, access) do
    at = annotation.local_at

    {first, last} =
      case side do
        :before -> {NaiveDateTime.add(at, -length), NaiveDateTime.add(at, -1)}
        :after -> {at, NaiveDateTime.add(at, length - 1)}
      end

    days = %{
      from: first |> NaiveDateTime.to_date() |> Date.to_iso8601(),
      to: last |> NaiveDateTime.to_date() |> Date.to_iso8601()
    }

    Filters.path(days, access, "/sessions", team: annotation.team)
  end

  defp days_text(seconds), do: "#{Float.round(seconds / 86_400, 1)} days"

  defp min_text do
    m = Comparison.minimums()

    "#{m.sessions} sessions for the session numbers, #{m.deliveries} deliveries for Leverage, Cost and Slip, and #{m.prs} pull requests for the other numbers"
  end

  defp row_id({side, key}), do: "#{side}-#{key}"
  defp row_id(key), do: "#{key}"

  defp value(_unit, nil), do: "–"
  defp value(:ratio, v), do: "#{deliveries_per_hour(v)} per h"
  defp value(:usd, v), do: usd(v)
  defp value(:share, v), do: "#{Float.round(v * 100.0, 1)}%"
  defp value(:hours, v), do: "#{Float.round(v * 1.0, 1)} h"
  defp value(:count, v) when is_integer(v), do: "#{v}"
  defp value(:count, v), do: "#{Float.round(v * 1.0, 1)}"

  defp change_text(nil), do: "–"
  defp change_text({:points, p}), do: "#{sign(p)}#{Float.round(abs(p) * 1.0, 1)} pts"
  defp change_text({:percent, p}), do: "#{sign(p)}#{round(abs(p))}%"

  defp sign(n) when n < 0, do: "↓ "
  defp sign(_n), do: "↑ "

  defp tone_class(%{change: {_, p}, better: better}) when better != nil and p != 0 do
    if p > 0 == (better == :up),
      do: "bg-success/15 text-success",
      else: "bg-warning/15 text-warning"
  end

  defp tone_class(_row), do: "bg-muted text-muted-foreground"
end
