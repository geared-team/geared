defmodule GearedWeb.ChangesLive do
  @moduledoc """
  The changes that people marked, and the numbers before and after the
  selected one. `Geared.Annotations` decides who sees and adds each one.
  `Geared.Annotations.Comparison` has the window rules and
  `Geared.Annotations.Reach` the reach and its gate.

  The page answers one question, so the form to add or edit a change
  opens only from its button or from Edit (`form=new`, `form=edit`), for
  the people who manage changes. Saving or Cancel closes it.

  The result opens with one status line (`Geared.Annotations.status/4`).
  Below the reach gate, the values and counts show, but the table has no
  color and the weekly impact has no effect.

  Each metric has one verdict on the page. The table shows the values and
  the change of the two windows in gray. The rows of Leverage and Cost
  also show the effect by week of `Geared.Annotations.Impact`, with
  its band and the same verdict as the status line: within noise when the
  band includes 0. The other rows have no interval, so they have no
  verdict.

  Without teams (`Geared.Accounts.teams?/0`), every change is for the
  whole org (`Geared.Annotations.scoped/2`): the numbers and the labels
  ignore the team of the change.

  A change can be for one person. Its numbers are the data of that person
  only, and it has no weekly impact, so no row has a verdict. The person
  page counts the changes for the person and links to the newest one
  (`GearedWeb.PersonLive`).
  """

  use GearedWeb, :live_view

  alias Geared.{Analytics, Annotations}
  alias Geared.Annotations.{Annotation, Comparison, Impact, Reach}
  alias GearedWeb.{Metrics, StatViz}

  @known_days 90

  # The registry metric of each weekly impact metric, for its direction.
  @impact_metrics %{leverage: :leverage, cost: :cost_per_change}

  # The weekly impact metric of each table row that has one.
  @row_impact %{ratio: :leverage, friction: :cost}

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       form: to_form(Annotations.change()),
       editing: nil,
       form_open?: false,
       known: nil,
       timezone: Analytics.timezone()
     )}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    days =
      Enum.find(Comparison.days(), 14, &(Integer.to_string(&1) == params["days"]))

    socket = assign(socket, carry: Filters.page_query(params))

    authorize(socket, Map.take(params, ["team"]), :team, fn socket ->
      socket |> load(params["id"], days) |> open_form(params["form"])
    end)
  end

  # The form opens only when asked: "new" for a new change, "edit" for the
  # selected one. A person who cannot manage changes never sees it.
  defp open_form(%{assigns: %{manage?: true}} = socket, "new"),
    do: assign(socket, form_open?: true, editing: nil, form: to_form(Annotations.change()))

  defp open_form(%{assigns: %{manage?: true, selected: %Annotation{} = a}} = socket, "edit"),
    do: assign(socket, form_open?: true, editing: a, form: to_form(Annotations.change(a)))

  defp open_form(socket, _form),
    do: assign(socket, form_open?: false, editing: nil, form: to_form(Annotations.change()))

  # The URL of the page with `query` (the change, the days and the form)
  # and the page filters of the URL (`carry`), so the menu keeps them.
  defp page_path(carry, query) do
    query =
      carry
      |> Map.merge(Map.new(query, fn {k, v} -> {to_string(k), v} end))
      |> Map.reject(fn {_k, v} -> is_nil(v) end)

    ~p"/changes?#{query}"
  end

  defp load(socket, id, days) do
    scope = socket.assigns.current_scope

    annotations =
      socket.assigns.access
      |> Annotations.list()
      |> Enum.map(&Annotations.scoped(&1, socket.assigns.teams?))

    selected =
      Enum.find(annotations, &(Integer.to_string(&1.id) == id)) || List.first(annotations)

    # The windows end at the data end of the org, as the windows of the
    # other pages (`GearedWeb.DateRange`), so missing days do not count as
    # zero. The freshness line follows the filters of the page.
    clock = DateTime.utc_now()
    now = DateRange.data_end(GearedWeb.Freshness.events(clock), clock)
    events = GearedWeb.Freshness.events(clock, socket.assigns.access)

    comparison = selected && compare(scope, selected, days, now, clock)
    overlaps = if comparison, do: Comparison.overlaps(selected, annotations, comparison.windows)
    gate = Reach.gate(comparison && comparison.reach)

    impact =
      if selected,
        do:
          selected
          |> Impact.estimate(socket.assigns.access, annotations, now)
          |> gate_impact(gate)

    manage? = Annotations.can_manage?(scope)

    assign(socket,
      days: days,
      annotations: annotations,
      selected: selected,
      comparison: comparison,
      impact: impact,
      gate: gate,
      status: comparison && Annotations.status(comparison, overlaps, impact, gate),
      manage?: manage?,
      team_options: team_options(socket.assigns.teams?),
      known: known(socket, manage?),
      synced: GearedWeb.Freshness.pull_requests(),
      events: events
    )
  end

  # The comparison of the change in the filters of its team or person,
  # or nil when the viewer may not see its data. The newest event of those
  # filters (`view_until`) says whether the data stopped inside the after
  # window.
  defp compare(scope, annotation, days, now, clock) do
    case Annotations.filters(scope, annotation) do
      {:ok, filters} ->
        filters =
          case GearedWeb.Freshness.events(clock, filters) do
            %{at: %DateTime{} = at} -> Map.put(filters, :view_until, at)
            _no_events -> filters
          end

        Comparison.compare(annotation, filters, days, now)

      :error ->
        nil
    end
  end

  # The answer: the selected change and the state of its comparison, or
  # how to start without a change.
  defp answer(nil, _count, _days, _status),
    do:
      "No change is marked yet. Mark a change, such as a new default model or a new CLAUDE.md, and Geared compares the same length of time before and after it."

  defp answer(selected, count, days, status) do
    "\"#{selected.title}\" (#{Calendar.strftime(selected.local_at, "%b %-d, %Y")}) is #{if count == 1, do: "the only marked change", else: "one of #{count} marked changes"}. " <>
      "Geared compares the #{days} days before and after it" <> status_words(status)
  end

  defp status_words(nil), do: "."
  defp status_words(:not_started), do: ", but the change has not started yet."
  defp status_words(:no_before), do: ", but it has no data for the whole time before the change."

  defp status_words(:stopped),
    do: ", but the data of the change stops before the end of the time after it."

  defp status_words({:reach_below, reach}),
    do: ". The effect waits: #{reach.users} of #{reach.active} people use the change."

  defp status_words(:few_weeks), do: ". The effect needs more complete weeks."

  defp status_words({:overlaps, _}),
    do: ". Other changes overlap, so the numbers show all of them."

  defp status_words({:verdict, _metrics, _gate}), do: ". The result by week is below."

  defp status_words(:one_person),
    do: ". The change is for one person, so the rows have no verdict."

  # The values of the data for the form, read once, in the access of the
  # viewer.
  defp known(%{assigns: %{known: %{} = known}}, _options), do: known
  defp known(_socket, false), do: nil

  defp known(socket, _options) do
    now = DateTime.utc_now()

    socket.assigns.access
    |> Map.merge(%{since: DateTime.add(now, -@known_days * 86_400), until: now})
    |> Reach.known()
  end

  # Below the reach gate, the weekly impact shows its weeks but no effect.
  defp gate_impact(%{status: :ok} = impact, :waits) do
    metrics =
      for m <- impact.metrics do
        if m.status == :ok,
          do: %{m | status: :waits, effect: nil, low: nil, high: nil},
          else: m
      end

    %{impact | metrics: metrics}
  end

  defp gate_impact(impact, _gate), do: impact

  # Without teams, every change is for the whole org.
  defp team_options(true), do: [{"All teams", ""} | Analytics.teams()]
  defp team_options(false), do: []

  @impl true
  def handle_event("validate", %{"annotation" => params}, socket) do
    changeset = Annotations.change(socket.assigns.editing || %Annotation{}, params)
    {:noreply, assign(socket, form: to_form(changeset, action: :validate))}
  end

  def handle_event("save", %{"annotation" => params}, socket) do
    scope = socket.assigns.current_scope

    result =
      case socket.assigns.editing do
        nil -> Annotations.create(scope, params)
        annotation -> Annotations.update(scope, annotation, params)
      end

    case result do
      {:ok, annotation} ->
        {:noreply,
         socket
         |> put_flash(
           :info,
           if(socket.assigns.editing, do: "Change saved.", else: "Change added.")
         )
         |> push_patch(
           to: page_path(socket.assigns.carry, %{id: annotation.id, days: socket.assigns.days})
         )}

      {:error, changeset} ->
        {:noreply, assign(socket, form: to_form(changeset, action: :insert))}
    end
  end

  def handle_event("edit", _params, socket) do
    if socket.assigns.selected && socket.assigns.manage?,
      do:
        {:noreply,
         push_patch(socket,
           to:
             page_path(socket.assigns.carry, %{
               id: socket.assigns.selected.id,
               days: socket.assigns.days,
               form: "edit"
             })
         )},
      else: {:noreply, put_flash(socket, :error, "You cannot change this change.")}
  end

  def handle_event("cancel-edit", _params, socket),
    do:
      {:noreply,
       push_patch(socket,
         to:
           page_path(socket.assigns.carry, %{
             id: socket.assigns.selected && socket.assigns.selected.id,
             days: socket.assigns.days
           })
       )}

  def handle_event("delete", %{"id" => id}, socket) do
    with %{} = annotation <-
           Enum.find(socket.assigns.annotations, &(Integer.to_string(&1.id) == id)),
         {:ok, _} <- Annotations.delete(socket.assigns.current_scope, annotation) do
      {:noreply,
       socket
       |> put_flash(:info, "Change removed.")
       |> push_patch(to: page_path(socket.assigns.carry, %{}))}
    else
      _ -> {:noreply, put_flash(socket, :error, "You cannot remove this change.")}
    end
  end

  @impl true
  def render(%{loaded: false} = assigns), do: Layouts.loading(assigns)

  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      current_path={~p"/changes"}
      query={@carry}
      ignored_teams={@ignored_teams}
    >
      <.page_header>
        Changes
        <:line>Did our change help?</:line>
      </.page_header>

      <GearedWeb.PageAnswer.answer events={@events} synced={@synced}>
        {answer(@selected, length(@annotations), @days, @status)}
      </GearedWeb.PageAnswer.answer>

      <div class="grid grid-cols-1 items-start gap-3 lg:grid-cols-3">
        <div class="space-y-3">
          <.button
            :if={@manage? && !@form_open?}
            id="new-change"
            patch={page_path(@carry, %{id: @selected && @selected.id, days: @days, form: "new"})}
            variant="primary"
          >
            <.icon name="hero-plus-micro" class="size-4" /> Add a change
          </.button>
          <.card
            :if={@form_open?}
            id="add-change"
            title={if(@editing, do: "Edit the change", else: "Add a change")}
          >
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
              <.input
                :if={@team_options != []}
                field={@form[:team]}
                type="select"
                label="Team"
                options={@team_options}
              />
              <.input
                field={@form[:person]}
                label="Person (optional)"
                list="person-values"
                autocomplete="off"
                placeholder="Everyone"
              />
              <datalist id="person-values">
                <option :for={p <- (@known && @known.person) || []} value={p} />
              </datalist>
              <.input field={@form[:repo]} label="Repository (optional)" placeholder="acme/api" />
              <.input
                field={@form[:rollout_kind]}
                type="select"
                label="Rolls out (optional)"
                options={[
                  {"Nothing that Geared can see", ""},
                  {"A skill", "skill"},
                  {"A model", "model"},
                  {"A permission rule", "rule"},
                  {"A configuration", "config"}
                ]}
              />
              <.rollout_fields form={@form} known={@known} />
              <div class="mt-2 flex items-center gap-2">
                <.button type="submit" variant="primary">
                  {if(@editing, do: "Save change", else: "Add change")}
                </.button>
                <.button
                  id="cancel-edit"
                  type="button"
                  variant="ghost"
                  phx-click="cancel-edit"
                >
                  Cancel
                </.button>
              </div>
            </.form>
          </.card>

          <.card id="changes" title="Changes">
            <ul class="divide-y divide-border">
              <li :for={a <- @annotations} id={"change-#{a.id}"} class="py-2">
                <.link
                  patch={page_path(@carry, %{id: a.id, days: @days})}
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
          <.card
            :if={@selected}
            id="comparison"
            title="What changed in the same period"
            synced={@synced}
          >
            <div class="flex flex-wrap items-start justify-between gap-3">
              <div class="min-w-0">
                <h2 class="text-xl font-bold">
                  {@selected.title}
                </h2>
                <p class="text-[11px] text-muted-foreground">
                  {Calendar.strftime(@selected.local_at, "%b %-d, %Y %H:%M")} {@timezone} · {scope_label(
                    @selected
                  )}
                  <span :if={@selected.rollout_kind} id="rollout">
                    · Rolls out {rollout_text(@selected)}
                  </span>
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
                    patch={page_path(@carry, %{id: @selected.id, days: d})}
                  >
                    {d} days
                  </.pill>
                </.pill_group>
                <.button
                  :if={@manage?}
                  id="edit-change"
                  variant="ghost"
                  phx-click="edit"
                >
                  <.icon name="hero-pencil-square-micro" class="size-4" /> Edit
                </.button>
                <.button
                  :if={@manage?}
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
              <.status status={@status} selected={@selected} />

              <p
                :if={@comparison.windows.length > 0}
                id="windows"
                class="text-sm text-muted-foreground"
              >
                {windows_text(@selected, @comparison.windows)}
                <span
                  :if={@comparison.windows.length < @comparison.windows.full}
                  id="partial"
                >
                  The after window is not complete. It covers {days_text(@comparison.windows.length)} of {@days} days, so the before window covers the same {days_text(
                    @comparison.windows.length
                  )}.
                </span>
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
                    <.reach_row selected={@selected} reach={@comparison.reach} />
                    <tr
                      :for={row <- @comparison.rows}
                      id={"metric-#{row_id(row.key)}"}
                      class="border-t border-border"
                    >
                      <td class="py-2.5 pr-4 text-sm">{row_label(row)}</td>
                      <td class="py-2.5 pr-4 text-right tabular-nums">
                        {value(row.unit, row.before)}
                      </td>
                      <td class="py-2.5 pr-4 text-right tabular-nums">
                        {value(row.unit, row.after)}
                      </td>
                      <td class="py-2.5 pr-4 text-right">
                        <.change
                          :if={row.status != :unknown}
                          change={%{text: change_text(row.change), verdict: :neutral}}
                        />
                        <span :if={row.status == :unknown} class="text-muted-foreground">
                          Not known
                        </span>
                        <.change
                          :if={weekly_change(row.key, @impact)}
                          id={"weekly-#{row_id(row.key)}"}
                          class="mt-1 block"
                          title="Effect by week, with its 95% band"
                          change={weekly_change(row.key, @impact)}
                        />
                      </td>
                      <td class="py-2.5 text-right tabular-nums text-muted-foreground">
                        {elem(row.sample, 0)} → {elem(row.sample, 1)} {row.per}
                      </td>
                    </tr>
                  </tbody>
                </table>
              </div>

              <details
                :if={@comparison.status == :ok}
                id="method"
                class="text-xs text-muted-foreground"
              >
                <summary class="cursor-pointer font-medium">How Geared compares</summary>
                <p class="mt-2">
                  These numbers show what changed in the same period. They do not show that this change caused it. The session lists cover whole days, so they can have more sessions than the sample. The change of each row is gray. The rows of {and_join(
                    Enum.map(Impact.metrics(), &elem(&1, 1))
                  )} also show the effect by week, with its 95% band and the verdict of the status line. When the band includes 0, the verdict is within noise. The other rows have no band, so they have no verdict. Below the reach gate ({Reach.gate_percent()}% of the active people in the after window, version {Reach.gate_version()}), the effect waits.
                  Tooling rows: approvals by hand and skill runs are per main session. A session counts once for each named skill that it ran. The tool failure rate is the share of the tool calls that failed. The repeated context share is the cost of the cache read tokens divided by the cost of all tokens. The model mix is the share of the spend of each of the models with the most spend in both windows.
                  <span :if={@selected.person}>
                    The change is for one person, so the numbers are the data of that person only, and Geared has no weekly band for one person.
                  </span>
                  <span :if={@selected.repo}>
                    The repository is a label. The numbers cover the whole team.
                  </span>
                </p>
              </details>
            </div>
          </.card>

          <.card
            :if={@impact && @impact.status == :ok}
            id="impact"
            title="Change impact by week"
            synced={@synced}
          >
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

  attr :form, :any, required: true
  attr :known, :map, default: nil

  defp rollout_fields(assigns) do
    kind = assigns.form[:rollout_kind].value
    known = assigns.known || %{skill: [], model: [], rule: [], config: [], person: []}

    assigns =
      assign(assigns,
        kind: kind,
        values: known_values(kind, known),
        commands: for({_tool, command} <- known.rule, command, uniq: true, do: command)
      )

    ~H"""
    <div :if={@kind in Annotation.kinds()} id="rollout-fields">
      <.input
        field={@form[:rollout_name]}
        label={name_label(@kind)}
        list="rollout-values"
        autocomplete="off"
        required
      />
      <datalist id="rollout-values">
        <option :for={{value, label} <- @values} value={value}>{label}</option>
      </datalist>
      <div :if={@kind == "rule"}>
        <.input
          field={@form[:rollout_command]}
          label="Command prefix (optional)"
          list="rollout-commands"
          autocomplete="off"
          placeholder="mix test"
        />
        <datalist id="rollout-commands">
          <option :for={c <- @commands} value={c} />
        </datalist>
      </div>
    </div>
    """
  end

  defp name_label("skill"), do: "Skill name"
  defp name_label("model"), do: "Model name"
  defp name_label("rule"), do: "Tool"
  defp name_label("config"), do: "Configuration"

  # The known values of a kind, as {value, label}.
  defp known_values("skill", known), do: Enum.map(known.skill, &{&1, &1})
  defp known_values("model", known), do: Enum.map(known.model, &{&1, &1})

  defp known_values("rule", known),
    do: for({tool, command} <- known.rule, uniq: true, do: {tool, rule_text(tool, command)})

  defp known_values("config", known),
    do: Enum.map(known.config, fn {fp, parts} -> {fp, "#{fp}: #{Enum.join(parts, ", ")}"} end)

  defp known_values(_kind, _known), do: []

  attr :selected, :map, required: true
  attr :reach, :map, default: nil

  defp reach_row(%{reach: nil} = assigns) do
    ~H"""
    <tr id="metric-reach" class="border-t border-border">
      <td class="py-2.5 pr-4 text-sm">Reach</td>
      <td colspan="4" class="py-2.5 text-right text-muted-foreground">
        Reach unknown. The change names no skill, model, rule or configuration, so the effect shows without the reach gate.
      </td>
    </tr>
    """
  end

  defp reach_row(assigns) do
    ~H"""
    <tr id="metric-reach" class="border-t border-border">
      <td class="py-2.5 pr-4 text-sm">Reach: people who {used_text(@selected)}</td>
      <td id="reach-before" class="whitespace-nowrap py-2.5 pr-4 text-right tabular-nums">
        {reach_text(@reach.before)}
      </td>
      <td id="reach-after" class="whitespace-nowrap py-2.5 pr-4 text-right tabular-nums">
        {reach_text(@reach.after)}
      </td>
      <td class="py-2.5 pr-4 text-right">
        <.change
          :if={@reach.before.active > 0 and @reach.after.active > 0}
          change={%{text: points_text(@reach), verdict: :neutral}}
        />
      </td>
      <td class="py-2.5 text-right tabular-nums text-muted-foreground">
        {@reach.before.active} → {@reach.after.active} active people
      </td>
    </tr>
    """
  end

  attr :status, :any, required: true
  attr :selected, :map, required: true

  defp status(assigns) do
    assigns = assign(assigns, kind: status_kind(assigns.status))

    ~H"""
    <div
      id="status"
      data-status={@kind}
      class={[
        "flex items-start gap-2 rounded-lg px-3 py-2 text-sm",
        if(@kind in ~w(verdict),
          do: "bg-muted text-foreground",
          else: "bg-warning/15 text-warning"
        )
      ]}
    >
      <.icon
        name={
          if(@kind == "verdict",
            do: "hero-information-circle-micro",
            else: "hero-exclamation-triangle-micro"
          )
        }
        class="mt-0.5 size-4 shrink-0"
      />
      <span>
        <%= case @status do %>
          <% :not_started -> %>
            Not started yet. Geared compares the numbers after the change.
          <% :stopped -> %>
            Data stopped. The data of the team or the person of this change stops before the end of the time after it, so the last days would count as zero and Geared shows no verdict.
          <% :no_before -> %>
            No before data. Geared has no data for the whole time before the change, and it compares only full windows.
          <% {:reach_below, reach} -> %>
            Effect waits: {reach.users} of {reach.active} people {used_text(@selected)}, the effect needs {Reach.gate_percent()}%.
          <% :one_person -> %>
            One person: the rows show the numbers of {@selected.person} before and after the change. Geared has a weekly band only for teams, so no row has a verdict.
          <% :few_weeks -> %>
            Not enough weeks. The effect needs {Impact.minimums().team_weeks} complete weeks with data before and after the change.
          <% {:overlaps, overlaps} -> %>
            Other changes overlap: {Enum.map_join(
              overlaps,
              ", ",
              &"#{&1.title} (#{Calendar.strftime(&1.local_at, "%b %-d")})"
            )}. The numbers show the result of all of them.
          <% {:verdict, metrics, gate} -> %>
            <span class="mr-1">Result by week:</span>
            <.change
              :for={m <- metrics}
              id={"status-#{m.key}"}
              class="mr-1"
              change={metric_verdict(m)}
            />
            <span :if={gate == :unknown} id="reach-unknown">Reach unknown.</span>
        <% end %>
      </span>
    </div>
    """
  end

  defp status_kind({kind, _}), do: status_kind(kind)
  defp status_kind({kind, _, _}), do: status_kind(kind)
  defp status_kind(kind), do: Atom.to_string(kind)

  # The verdict of a weekly impact metric, for the change component: better
  # or worse by the direction of the metric when the band excludes 0,
  # within noise when it includes 0.
  defp metric_verdict(%{status: :ok} = m),
    do: %{text: "#{m.label} #{effect(m.unit, m.effect)}", verdict: verdict(m)}

  defp metric_verdict(m), do: %{text: "#{m.label}: not enough weeks", verdict: :neutral}

  defp verdict(m) do
    direction = Metrics.get(@impact_metrics[m.key]).direction

    cond do
      m.low <= 0 and m.high >= 0 -> :noise
      m.effect > 0 == (direction == :up) -> :better
      true -> :worse
    end
  end

  # The effect by week of a table row, with its band and the verdict of
  # `metric_verdict/1`, or nil when the row has no weekly metric or the
  # metric has no effect.
  defp weekly_change(key, %{status: :ok, metrics: metrics}) do
    case Enum.find(metrics, &(&1.key == @row_impact[key])) do
      %{status: :ok} = m ->
        %{
          text:
            "By week #{effect(m.unit, m.effect)} (#{effect(m.unit, m.low)} to #{effect(m.unit, m.high)})",
          verdict: verdict(m)
        }

      _ ->
        nil
    end
  end

  defp weekly_change(_key, _impact), do: nil

  attr :impact, :map, required: true

  defp impact(assigns) do
    ~H"""
    <div class="space-y-3">
      <p id="impact-groups" class="text-sm text-muted-foreground">
        With the change: {@impact.team || "all teams"}. Comparison: {if(@impact.control == [],
          do: "none",
          else: Enum.join(@impact.control, ", ")
        )}. {length(@impact.weeks)} weeks.
      </p>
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
          <p :if={m.status == :waits} class="text-xs text-muted-foreground">
            The effect waits for reach.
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
      <details id="impact-method" class="text-xs text-muted-foreground">
        <summary class="cursor-pointer font-medium">How Geared estimates the effect</summary>
        <div class="mt-2 space-y-2">
          <p :for={{method, labels} <- methods(@impact.metrics)} id={"impact-method-#{method}"}>
            {case method do
              :comparison ->
                "Method for #{labels}: a comparison with the teams without the change."

              :own_history when is_nil(@impact.team) ->
                "Method for #{labels}: the weeks of the same teams before the change. The change applies to every team, so no team is left for a comparison."

              :own_history ->
                "Method for #{labels}: the weeks of the same teams before the change. Fewer than #{Impact.minimums().control_teams} teams without the change have enough data for a comparison."
            end}
          </p>
          <p :if={own_history?(@impact.metrics)} id="impact-limit">
            Without comparison teams, the effect also includes everything else that changed in the same weeks, such as the season, team changes or other changes. So it is weaker evidence than a comparison with other teams.
          </p>
          <p>
            Effect with comparison teams: the change of the teams with the change minus the change of the comparison teams. Effect without comparison teams: for each team, the mean of the weeks after the change minus the mean of the weeks before it, then the average over the teams. Band: 2.5% to 97.5% of 2,000 bootstrap samples of the team weeks. A comparison needs {Impact.minimums().team_weeks} team weeks in each group before and after, and {Impact.minimums().control_teams} comparison teams. Without it, the teams with the change need values in {Impact.minimums().team_weeks} calendar weeks before and after. The effect waits until {Reach.gate_percent()}% of the active people used what the change rolls out. This does not prove that the change caused the difference.
          </p>
        </div>
      </details>
    </div>
    """
  end

  # The metrics with a method, by method, as "Changes per human hour and Cost per change".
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

  defp scope_label(annotation) do
    [
      annotation.team || if(is_nil(annotation.person), do: "All teams"),
      annotation.person,
      annotation.repo
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(", ")
  end

  defp rule_text(tool, nil), do: tool
  defp rule_text(tool, command), do: "#{tool}(#{command} *)"

  defp rollout_text(%{rollout_kind: "skill", rollout_name: n}), do: "the skill #{n}"
  defp rollout_text(%{rollout_kind: "model", rollout_name: n}), do: "the model #{n}"

  defp rollout_text(%{rollout_kind: "rule"} = a),
    do: "the rule #{rule_text(a.rollout_name, a.rollout_command)}"

  defp rollout_text(%{rollout_kind: "config", rollout_name: n}), do: "the configuration #{n}"

  defp used_text(%{rollout_kind: "skill", rollout_name: n}), do: "used the skill #{n}"
  defp used_text(%{rollout_kind: "model", rollout_name: n}), do: "used the model #{n}"

  defp used_text(%{rollout_kind: "rule"} = a),
    do: "had decisions under the rule #{rule_text(a.rollout_name, a.rollout_command)}"

  defp used_text(%{rollout_kind: "config", rollout_name: n}),
    do: "started a session with the configuration #{n}"

  defp reach_text(%{users: users, active: 0}), do: "#{users} of 0 people"

  defp reach_text(%{users: users, active: active}),
    do: "#{users} of #{active} people, #{round(users / active * 100)}%"

  defp points_text(%{before: b, after: a}),
    do: change_text({:points, (a.users / a.active - b.users / b.active) * 100})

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

    Filters.path(days, access, "/sessions", team: annotation.team, person: annotation.person)
  end

  defp days_text(seconds), do: "#{Float.round(seconds / 86_400, 1)} days"

  defp row_id({side, key}), do: "#{side}-#{key}"
  defp row_id(key), do: "#{key}"

  defp row_label(%{metric: metric}), do: Metrics.label(metric)
  defp row_label(row), do: row.label

  defp value(_unit, nil), do: "–"
  defp value(:ratio, v), do: "#{deliveries_per_hour(v)} per h"
  defp value(:usd, v), do: usd(v)
  defp value(:share, v), do: "#{Float.round(v * 100.0, 1)}%"
  defp value(:hours, v), do: "#{Float.round(v * 1.0, 1)} h"
  defp value(:decimal, v), do: :erlang.float_to_binary(v * 1.0, decimals: 2)
  defp value(:count, v) when is_integer(v), do: "#{v}"
  defp value(:count, v), do: "#{Float.round(v * 1.0, 1)}"

  defp change_text(nil), do: "–"
  defp change_text({:points, p}), do: "#{sign(p)}#{Float.round(abs(p) * 1.0, 1)} pts"
  defp change_text({:percent, p}), do: "#{sign(p)}#{round(abs(p))}%"

  defp sign(n) when n < 0, do: "↓ "
  defp sign(_n), do: "↑ "
end
