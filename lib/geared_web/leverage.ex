defmodule GearedWeb.Leverage do
  @moduledoc """
  The leverage report: the three answers, the leverage map, the spend flow,
  human attention, work types and trim findings. The home page shows it for
  everyone or one team, and the person page shows it for one person, from
  the same functions, so the two never disagree.
  """

  use GearedWeb, :html

  alias Geared.Analytics
  alias GearedWeb.{Answers, Viz}

  @doc "The data of the report for the filters. `period` is `Geared.Analytics.period/1`."
  def report_data(filters, period \\ nil) do
    period = period || Analytics.period(filters)

    %{
      answers: Answers.answers(period.overview.total, period.previous, period.context),
      findings: Analytics.findings(filters),
      trails: trails(filters),
      attention: Analytics.attention(filters),
      work_types: Analytics.work_types(filters),
      flow: Analytics.spend_flow(filters)
    }
  end

  # For one person, the map shows one trail with the person's name.
  defp trails(%{person: person} = filters) when is_binary(person) do
    points = filters |> Analytics.leverage_trail() |> Map.values() |> List.flatten()
    if points == [], do: %{}, else: %{(person |> String.split("@") |> hd()) => points}
  end

  defp trails(filters), do: Analytics.leverage_trail(filters)

  attr :report, :map, required: true

  def report(assigns) do
    ~H"""
    <section id="answers" class="grid gap-3 lg:grid-cols-3">
      <.answer
        id="ratio"
        label="Ratio"
        question="How much do agents deliver per hour of human attention?"
        answer={@report.answers.ratio}
      />
      <.answer
        id="friction"
        label="Friction"
        question="What does each delivered change cost?"
        answer={@report.answers.friction}
      />
      <.answer
        id="slip"
        label="Slip"
        question="Does what the agents deliver last?"
        answer={@report.answers.slip}
      />
    </section>

    <div class="grid gap-3 xl:grid-cols-2">
      <.card id="leverage" title="Leverage map: last 4 weeks">
        <Viz.leverage_map id="leverage-map" trails={@report.trails} />
        <p class="mt-2 text-xs text-muted-foreground">
          Each dot is a team in one week: human hours across, merged changes up. The rays are ratios: a team on a steeper ray gets more changes from each hour. The largest dot is this week.
        </p>
      </.card>
      <.card id="flow" title="Where the money went">
        <Viz.spend_flow id="spend-flow" flow={@report.flow} />
        <p class="mt-2 text-xs text-muted-foreground">
          All agent spend of the period, followed to the code that is still in the default branch. The cost of a session is split evenly across its pull requests.
        </p>
      </.card>
    </div>

    <div class="grid gap-3 lg:grid-cols-2">
      <.card id="attention" title="Human attention">
        <.rows rows={[
          {"Prompts", "#{@report.attention.prompts}", nil, nil},
          {"Short prompts (under #{Geared.Analytics.Attention.short_threshold()} characters)",
           "#{@report.attention.short_prompts}",
           share_label(@report.attention.short_prompts, @report.attention.prompts), nil},
          {"Approvals by hand", "#{@report.attention.approvals}",
           if(@report.attention.approvals_per_session,
             do: "#{Float.round(@report.attention.approvals_per_session, 1)} / session"
           ), nil},
          {"Agents waiting for a person",
           if(@report.attention.waits > 0,
             do: "#{Float.round(@report.attention.wait_hours, 1)} h",
             else: "–"
           ),
           if(@report.attention.median_wait_seconds,
             do: "median #{duration(@report.attention.median_wait_seconds)}"
           ), nil}
        ]} />
        <p class="mt-3 text-xs text-muted-foreground">
          A short prompt such as "continue" is a push to an agent that stopped. Waiting is the time from the end of a turn to the next prompt, from the Stop hook, up to 15 minutes each.
        </p>
      </.card>
      <.card id="work-types" title="What the sessions did">
        <.rows rows={
          for w <- @report.work_types do
            {String.capitalize(w.type), "#{w.sessions} sessions",
             if(w.spend, do: usd(w.spend), else: "–"), nil}
          end
        } />
        <.empty :if={@report.work_types == []} />
        <p class="mt-3 text-xs text-muted-foreground">
          From the tool calls of each session: code edits or commits, web reads (research), shell commands (operations), file reads only (reading), or no tools (chat).
        </p>
      </.card>
    </div>

    <.card id="trim" title="Trim: what to change">
      <ul :if={@report.findings != []} class="divide-y divide-border">
        <li :for={f <- @report.findings} id={"finding-#{f.id}"} class="flex items-start gap-3 py-3">
          <.icon name="hero-wrench-screwdriver" class="mt-0.5 size-4 shrink-0 text-accent-ink" />
          <div class="min-w-0 flex-1">
            <p class="font-medium">{f.title}</p>
            <p class="text-sm text-muted-foreground">{f.detail}</p>
            <.link
              :if={f[:savings]}
              id={"finding-#{f.id}-savings"}
              navigate={f.savings.link}
              class="mt-1 inline-block text-sm font-medium tabular-nums text-accent-ink hover:underline"
            >
              About {usd(f.savings.usd)} in this period
            </.link>
          </div>
          <.link
            navigate={f.link}
            class="shrink-0 font-mono text-xs uppercase tracking-wider text-muted-foreground hover:text-accent-ink"
          >
            See data
          </.link>
        </li>
      </ul>
      <.empty :if={@report.findings == []}>Nothing to trim in this period.</.empty>
    </.card>
    """
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :question, :string, required: true
  attr :answer, :map, required: true

  defp answer(assigns) do
    ~H"""
    <div id={@id} class="flex min-w-0 flex-col rounded-2xl border border-border bg-card p-5">
      <div class="font-mono text-[11px] uppercase tracking-[0.16em] text-accent-ink">{@label}</div>
      <p class="mt-1 text-sm text-muted-foreground">{@question}</p>
      <div class="mt-4 flex flex-wrap items-baseline gap-x-3 gap-y-1">
        <span class="font-display text-5xl font-extrabold leading-none tabular-nums [font-stretch:75%]">
          {@answer.value}
        </span>
        <span
          :if={@answer.delta}
          title="Change from the previous period"
          class={[
            "rounded-md px-1.5 py-0.5 font-mono text-[11px] tabular-nums",
            tone(elem(@answer.delta, 1))
          ]}
        >
          {elem(@answer.delta, 0)}
        </span>
      </div>
      <p class="mt-4 text-sm">{@answer.sentence}</p>
      <p :if={@answer[:caveat]} class="mt-3 flex gap-2 text-xs text-warning">
        <.icon name="hero-exclamation-triangle-micro" class="mt-0.5 size-4 shrink-0" />{@answer.caveat}
      </p>
    </div>
    """
  end

  defp tone(:good), do: "bg-success/15 text-success"
  defp tone(:bad), do: "bg-warning/15 text-warning"
  defp tone(:neutral), do: "bg-muted text-muted-foreground"
end
