defmodule GearedWeb.Leverage do
  @moduledoc """
  The findings that several pages share, so the pages never disagree:
  `trim/1` shows the findings of `Geared.Analytics.Trim`, what to change,
  with links to the data. `area_findings/3` gives the findings of the area
  of a page, and `with_range/2` keeps the window of the page in their links.
  """

  use GearedWeb, :html

  require Phoenix.LiveView

  alias Geared.Analytics.FindingReport
  alias GearedWeb.DateRange

  def assign_findings(socket, filters, paths) do
    scope = socket.assigns.current_scope
    query = DateRange.query(socket.assigns.range)

    Phoenix.LiveView.assign_async(
      socket,
      :findings,
      Geared.Tenant.wrap(fn ->
        with {:ok, findings} <- FindingReport.load(scope, filters) do
          {:ok, %{findings: area_findings(findings, paths, query)}}
        end
      end),
      reset: true
    )
  end

  @doc """
  The findings of the area of a page: the trim findings whose link opens
  one of `paths`, with links that open the window of `range_query`.
  """
  def area_findings(findings, paths, range_query) do
    findings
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

  attr :findings, :map, required: true
  slot :fallback
  slot :inner_block, required: true

  def async_findings(assigns) do
    ~H"""
    <.async_result :let={findings} assign={@findings}>
      <:loading>
        <.card id="trim" title="What to change">
          <p class="py-6 text-center text-sm text-muted-foreground">Loading the findings...</p>
          {render_slot(@fallback)}
        </.card>
      </:loading>
      <:failed>
        <.card id="trim" title="What to change">
          <p>Geared could not load the findings.</p>
          {render_slot(@fallback)}
        </.card>
      </:failed>
      {render_slot(@inner_block, findings)}
    </.async_result>
    """
  end

  @doc "The trim findings: what to change, with links to the data."
  attr :findings, :list, required: true
  attr :compact, :boolean, default: false
  attr :title, :string, default: "What to change"
  attr :synced, :map, default: nil, doc: "the long sessions finding reads merged pull requests"

  attr :here, :string,
    required: true,
    doc: "the path of the page, so a finding has no link back to the page that shows it"

  slot :inner_block, doc: "content under the findings"

  slot :detail,
    doc:
      "content under each finding, in place of the savings link, for the page that holds the savings"

  def trim(assigns) do
    ~H"""
    <.card id="trim" title={@title} synced={@synced}>
      <ul :if={@findings != []} class="divide-y divide-border">
        <li
          :for={f <- @findings}
          id={"finding-#{f.id}"}
          class={if !@compact, do: "flex items-start gap-3 py-3"}
        >
          <%= if @compact do %>
            <.link
              navigate={f.link}
              class="flex w-full items-center justify-between gap-3 py-3 text-sm hover:text-accent-ink"
            >
              <span class="min-w-0 wrap-anywhere font-medium">
                {f.title}
                <span :if={support(f)} class="block text-xs font-normal text-muted-foreground">{support(
                  f
                )}</span>
              </span>
              <.icon name="hero-chevron-right-micro" class="size-4 shrink-0 text-muted-foreground" />
            </.link>
          <% else %>
            <.icon name="hero-wrench-screwdriver" class="mt-0.5 size-4 shrink-0 text-accent-ink" />
            <div class="min-w-0 flex-1">
              <p class="font-medium">{f.title}</p>
              <p class="text-sm text-muted-foreground">{f.detail}</p>
              <.how :if={f[:more]} id={"finding-#{f.id}-how"} class="mt-1">
                <p>{f.more}</p>
              </.how>
              {render_slot(@detail, f)}
              <.link
                :if={f[:savings] && @detail == []}
                id={"finding-#{f.id}-savings"}
                navigate={f.savings.link}
                class="mt-1 inline-block text-sm font-medium tabular-nums text-accent-ink hover:underline"
              >
                About {usd(f.savings.usd)} in this period, an estimate at list prices
              </.link>
            </div>
            <.link
              :if={!Filters.same_page?(f.link, @here)}
              navigate={f.link}
              class="shrink-0 text-xs font-semibold text-muted-foreground hover:text-accent-ink"
            >
              See data
            </.link>
          <% end %>
        </li>
      </ul>
      <.empty :if={@findings == []}>Nothing to trim in this period.</.empty>
      {render_slot(@inner_block)}
    </.card>
    """
  end

  defp support(%{kind: :permission, count: n}), do: "#{n} manual approvals"
  defp support(%{kind: :tool_failure, count: n}), do: "#{n} failed calls"
  defp support(%{kind: :hook_coverage, count: n}), do: "#{n} sessions without hooks"
  defp support(%{savings: %{usd: amount}}), do: "Estimated savings: #{usd(amount)}"
  defp support(_), do: nil
end
