defmodule GearedWeb.Leverage do
  @moduledoc """
  The findings and the attention cards that several pages share, so the
  pages never disagree:

  - `trim/1`: the findings of `Geared.Analytics.Trim`, what to change, with
    links to the data. `area_findings/3` gives the findings of the area of
    a page, and `with_range/2` keeps the window of the page in their links.
  - `attention_cards/1`: the session modes, human attention and the work
    types of the sessions, for the attention page (`attention_data/2`).
  """

  use GearedWeb, :html

  alias Geared.Analytics
  alias GearedWeb.Metrics

  @doc """
  The data of `attention_cards/1`: human attention, work types and the
  session modes. `total` is the total of `Geared.Analytics.overview/1`.
  """
  def attention_data(filters, total) do
    Analytics.concurrently(%{
      attention: fn -> Analytics.attention(filters) end,
      work_types: fn -> Analytics.work_types(filters) end,
      modes: fn -> Analytics.mode_split(filters, total) end
    })
  end

  @doc """
  The findings of the area of a page: the trim findings whose link opens
  one of `paths`, with links that open the window of `range_query`.
  """
  def area_findings(filters, paths, range_query) do
    filters
    |> Analytics.findings()
    |> Enum.filter(&(URI.parse(&1.link).path in paths))
    |> Enum.map(&with_range(&1, range_query))
  end

  @doc """
  The finding with links that open the window of `range_query`, also a
  custom range that `Geared.Analytics.Trim` cannot name.
  """
  def with_range(finding, range_query) when range_query == %{}, do: finding

  def with_range(finding, range_query) do
    finding
    |> Map.update!(:link, &range_link(&1, range_query))
    |> Map.update!(:savings, fn
      %{link: link} = savings -> %{savings | link: range_link(link, range_query)}
      nil -> nil
    end)
  end

  defp range_link(link, range_query) do
    uri = URI.parse(link)

    query =
      (uri.query || "")
      |> URI.decode_query()
      |> Map.drop(~w(range from to))
      |> Map.merge(range_query)

    URI.to_string(%{uri | query: URI.encode_query(query)})
  end

  @doc "The session modes, human attention and the work types of the sessions."
  attr :attention, :map, required: true
  attr :work_types, :list, required: true
  attr :modes, :map, required: true
  attr :synced, :map, default: nil, doc: "as on `GearedWeb.CoreComponents.card/1`"
  attr :link, :boolean, default: true, doc: "false on the attention page itself"

  def attention_cards(assigns) do
    ~H"""
    <.card id="modes" title="Interactive and autonomous sessions" synced={@synced}>
      <div class="space-y-3">
        <.mode_bar
          :for={
            {label, key, format} <- [
              {"Sessions", :sessions, &Integer.to_string/1},
              {"Spend", :spend, &usd/1},
              {"Deliveries", :deliveries, &Integer.to_string/1}
            ]
          }
          id={"modes-#{key}"}
          label={label}
          interactive={@modes.interactive[key]}
          autonomous={@modes.autonomous[key]}
          format={format}
        />
      </div>
      <p class="mt-3 text-xs text-muted-foreground">
        <span class="mr-1 inline-block size-2.5 rounded-sm bg-accent-ink" />Interactive: a person works in the session.
        <span class="ml-3 mr-1 inline-block size-2.5 rounded-sm bg-muted-foreground/50" />Autonomous: the agent runs alone, for example <code>claude -p</code>,
        <code>codex exec</code>
        or a CI job.
      </p>
      <.how id="modes-how">
        <p>
          Changes per human hour count only the delivered changes of interactive sessions: merged pull requests and direct pushes. Geared calls a session autonomous only when the agent says so and no person acted in it.
        </p>
      </.how>
    </.card>

    <div class="grid gap-3 lg:grid-cols-2">
      <.card id="attention" title="Prompts and waits">
        <.rows rows={[
          {"Prompts", "#{@attention.prompts}", nil, nil},
          {"Short prompts (under #{Geared.Analytics.Timing.short_threshold()} characters)",
           "#{@attention.short_prompts}", share_label(@attention.short_prompts, @attention.prompts),
           nil},
          {Metrics.name(:approvals_by_hand), "#{@attention.approvals}",
           if(@attention.approvals_per_session,
             do: "#{Float.round(@attention.approvals_per_session, 1)} / session"
           ), nil},
          {"Agent waiting for a reply",
           if(@attention.waits > 0,
             do: "#{Float.round(@attention.wait_hours, 1)} h",
             else: "–"
           ),
           if(@attention.median_wait_seconds,
             do: "median #{duration(@attention.median_wait_seconds)}"
           ), nil},
          {"Agent waiting for a permission decision",
           if(@attention.permission_waits > 0,
             do: "#{Float.round(@attention.permission_wait_hours, 1)} h",
             else: "–"
           ),
           if(@attention.median_permission_wait_seconds,
             do: "median #{duration(@attention.median_permission_wait_seconds)}"
           ), nil}
        ]} />
        <.how id="human-attention-how">
          <p>
            A short prompt such as "continue" is a push to an agent that stopped. Waiting for a reply is the time from the end of a turn to the next human prompt or the end of the session. A wait of more than 15 minutes is time away, so it does not count.
          </p>
          <p id="permission-wait-note">
            Waiting for a permission decision is the time from a permission prompt to the decision by hand, inside a turn. It is not part of the wait for a reply. {@attention.permission_waits} of {@attention.permission_prompts} prompts have a wait time. The others miss the PermissionRequest hook or the OpenTelemetry decision.
          </p>
        </.how>
        <.link
          :if={@link}
          id="attention-link"
          navigate={~p"/attention"}
          class="mt-2 inline-block text-sm font-medium text-accent-ink hover:underline"
        >
          See where human hours go
        </.link>
      </.card>
      <.card id="work-types" title="What the sessions did">
        <.rows rows={
          for w <- @work_types do
            {String.capitalize(w.type), "#{w.sessions} sessions",
             if(w.spend, do: usd(w.spend), else: "–"), nil}
          end
        } />
        <.empty :if={@work_types == []} />
        <p class="mt-3 text-xs text-muted-foreground">
          From the tool calls of each session: code edits or commits, web reads (research), shell commands (operations), file reads only (reading), or no tools (chat).
        </p>
      </.card>
    </div>
    """
  end

  @doc "The trim findings: what to change, with links to the data."
  attr :findings, :list, required: true
  attr :title, :string, default: "What to change"
  attr :synced, :map, default: nil, doc: "the long sessions finding reads merged pull requests"
  slot :inner_block, doc: "content under the findings"

  def trim(assigns) do
    ~H"""
    <.card id="trim" title={@title} synced={@synced}>
      <ul :if={@findings != []} class="divide-y divide-border">
        <li :for={f <- @findings} id={"finding-#{f.id}"} class="flex items-start gap-3 py-3">
          <.icon name="hero-wrench-screwdriver" class="mt-0.5 size-4 shrink-0 text-accent-ink" />
          <div class="min-w-0 flex-1">
            <p class="font-medium">{f.title}</p>
            <p class="text-sm text-muted-foreground">{f.detail}</p>
            <.how :if={f[:more]} id={"finding-#{f.id}-how"} class="mt-1">
              <p>{f.more}</p>
            </.how>
            <.link
              :if={f[:savings]}
              id={"finding-#{f.id}-savings"}
              navigate={f.savings.link}
              class="mt-1 inline-block text-sm font-medium tabular-nums text-accent-ink hover:underline"
            >
              About {usd(f.savings.usd)} in this period, an estimate at list prices
            </.link>
          </div>
          <.link
            navigate={f.link}
            class="shrink-0 text-xs font-semibold uppercase tracking-[0.08em] text-muted-foreground hover:text-accent-ink"
          >
            See data
          </.link>
        </li>
      </ul>
      <.empty :if={@findings == []}>Nothing to trim in this period.</.empty>
      {render_slot(@inner_block)}
    </.card>
    """
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :interactive, :any, required: true
  attr :autonomous, :any, required: true
  attr :format, :any, required: true

  defp mode_bar(assigns) do
    total = assigns.interactive + assigns.autonomous
    assigns = assign(assigns, share: if(total > 0, do: assigns.interactive / total * 100))

    ~H"""
    <div id={@id}>
      <div class="flex items-baseline justify-between gap-2 text-sm">
        <span>{@label}</span>
        <span class="text-xs tabular-nums">
          <span class="text-accent-ink">{@format.(@interactive)}</span>
          <span class="text-muted-foreground">·</span>
          <span class="text-muted-foreground">{@format.(@autonomous)}</span>
        </span>
      </div>
      <div class="mt-1 flex h-2 overflow-hidden rounded-full bg-muted">
        <div :if={@share} class="bg-accent-ink" style={"width: #{@share}%"} />
        <div :if={@share} class="flex-1 bg-muted-foreground/50" />
      </div>
    </div>
    """
  end
end
