defmodule GearedWeb.Table do
  @moduledoc """
  One pattern for the long tables of the pages:

  - The page shows 50 rows of the full, sorted list, with page links at
    the bottom and the total count. The URL holds `page`, `sort` and `dir`,
    next to the range and the filters, so a link and the back button give
    the same rows.
  - A table is a list of columns: `%{key, label, numeric, csv}`. `key` is
    the sort key, or nil for a column without a sort. `csv` gives the raw
    value of a row. A column can have a `sort` function when its CSV value
    does not sort (`sort/3`). The HTML table and the CSV export read the
    same list, so their headers are the same.
  - "Export CSV" (`GearedWeb.ExportController`) downloads all rows of the
    same query. "Copy as text" copies the visible page as a Markdown table.

  The rows come from SQL with `limit/1` and `offset/1`, or from a list in
  memory with `slice/2`.
  """

  use GearedWeb, :html

  @per 50

  defstruct page: 1, per: @per, sort: nil, dir: "desc", total: 0

  @doc """
  The table state of the URL `params`. `columns` give the sort keys and
  `{sort, dir}` is the sort without a valid `sort` param. Another sort key
  without a `dir` param starts with text from A to Z and numbers from the
  largest.
  """
  def params(params, columns, {default_sort, default_dir}) do
    keys = for %{key: key} <- columns, key, do: key
    sort = if params["sort"] in keys, do: params["sort"], else: default_sort

    dir =
      cond do
        params["dir"] in ~w(asc desc) -> params["dir"]
        sort == default_sort -> default_dir
        true -> columns |> Enum.find(&(&1.key == sort)) |> first_dir()
      end

    page =
      case Integer.parse(params["page"] || "") do
        {n, ""} when n > 0 -> n
        _ -> 1
      end

    %__MODULE__{page: page, sort: sort, dir: dir}
  end

  defp first_dir(%{numeric: numeric}), do: if(numeric, do: "desc", else: "asc")

  def limit(%__MODULE__{per: per}), do: per
  def offset(%__MODULE__{page: page, per: per}), do: (page - 1) * per

  @doc """
  The page of `fetch`, a function of the table state that returns a map
  with the `rows` of the page and the `total` count. Returns that map and
  the table state with the total. A page after the last one, for example
  after a change of the range, gives the first page.
  """
  def fetch(%__MODULE__{} = t, fetch) do
    case fetch.(t) do
      %{rows: []} when t.page > 1 -> fetch(%{t | page: 1}, fetch)
      %{total: total} = page -> {page, %{t | total: total}}
    end
  end

  @doc "The rows of the page of a sorted list in memory, and the table state."
  def slice(rows, %__MODULE__{} = t) do
    {page, t} = fetch(t, &%{rows: Enum.slice(rows, offset(&1), &1.per), total: length(rows)})
    {page.rows, t}
  end

  @doc """
  Sorts rows in memory by the column of the sort key: by its `sort`
  function when it has one, else by its `csv` value. A row without a value
  sorts last in both directions. Rows with the same value keep their order.
  """
  def sort(rows, %__MODULE__{sort: sort, dir: dir}, columns) do
    column = Enum.find(columns, &(&1.key == sort))
    value = column[:sort] || column.csv
    {valued, empty} = Enum.split_with(rows, &(value.(&1) != nil))
    order = if dir == "asc", do: :asc, else: :desc

    sorter =
      if match?([%DateTime{} | _], Enum.map(Enum.take(valued, 1), value)),
        do: {order, DateTime},
        else: order

    Enum.sort_by(valued, value, sorter) ++ empty
  end

  @doc """
  The rows as CSV, with the labels of `columns` as headers: a stream of
  lines, so the export can send a large file in parts. A nil is an empty
  cell. A text that starts with `=`, `+`, `-` or `@` gets a `'` first, so
  a spreadsheet does not run it as a formula.

  Every export writes its numbers here, so no CSV has a raw float or
  exponent notation: a column with `USD` in its label is money, rounded
  to cents (`5024.22`), and every other decimal number, such as a share
  or hours, is rounded to 4 decimals (`0.1235`). A value that rounds to
  zero is `0.00` or `0.0`, never `-0.00`.
  """
  def csv(columns, rows) do
    places = Enum.map(columns, &if(String.contains?(&1.label, "USD"), do: 2, else: 4))
    header = line(Enum.map(columns, & &1.label), places)

    Stream.concat(
      [header],
      Stream.map(rows, fn row -> columns |> Enum.map(& &1.csv.(row)) |> line(places) end)
    )
  end

  @doc """
  The CSV text of one value, with the rules of `csv/2`: `places` decimals
  for a float, ISO 8601 for a date and a time, and a text that starts with
  `=`, `+`, `-` or `@` gets a `'` first.
  """
  def csv_text(value, places \\ 4), do: IO.iodata_to_binary(cell(value, places))

  defp line(values, places),
    do: [
      values |> Enum.zip(places) |> Enum.map_intersperse(",", fn {v, p} -> cell(v, p) end),
      "\r\n"
    ]

  defp cell(v, places) when is_float(v) do
    v = if Float.round(v, places) == 0, do: 0.0, else: v
    opts = if places == 2, do: [decimals: 2], else: [:compact, decimals: places]
    :erlang.float_to_binary(v, opts)
  end

  defp cell(v, _places), do: cell(v)

  defp cell(nil), do: ""
  defp cell(v) when is_integer(v), do: Integer.to_string(v)
  defp cell(%Date{} = d), do: Date.to_iso8601(d)
  defp cell(%DateTime{} = t), do: t |> DateTime.truncate(:second) |> DateTime.to_iso8601()

  defp cell(%NaiveDateTime{} = t),
    do: t |> NaiveDateTime.truncate(:second) |> NaiveDateTime.to_iso8601()

  defp cell(true), do: "true"
  defp cell(false), do: "false"

  defp cell(v) when is_binary(v) do
    v = if String.starts_with?(v, ~w(= + - @)), do: "'" <> v, else: v

    if String.contains?(v, [",", "\"", "\n", "\r"]),
      do: ["\"", String.replace(v, "\"", "\"\""), "\""],
      else: v
  end

  @doc "The URL of the current page with `changes` to its query."
  def with_query(%{path: path, query: query}, changes) do
    query =
      Enum.reduce(changes, query, fn
        {k, nil}, q -> Map.delete(q, to_string(k))
        {k, v}, q -> Map.put(q, to_string(k), v)
      end)

    if query == %{}, do: path, else: path <> "?" <> URI.encode_query(query)
  end

  @doc "A whole number with thousands separators: 3057 is \"3,057\"."
  def count(n), do: n |> Integer.to_string() |> String.replace(~r/\B(?=(\d{3})+$)/, ",")

  @doc """
  A header cell. With a sort key, the label links to the sort by that
  column: first in its first direction, then in the other. A new sort
  starts on the first page.
  """
  attr :column, :map, required: true
  attr :table, __MODULE__, required: true
  attr :range, :map, required: true, doc: "the `GearedWeb.DateRange` of the page, for the URL"

  def header(assigns) do
    %{column: column, table: t} = assigns

    next =
      cond do
        column.key != t.sort -> first_dir(column)
        t.dir == "desc" -> "asc"
        true -> "desc"
      end

    active = column.key != nil and column.key == t.sort

    icon =
      cond do
        not active -> "hero-chevron-up-down-micro"
        t.dir == "asc" -> "hero-chevron-up-micro"
        true -> "hero-chevron-down-micro"
      end

    assigns = assign(assigns, next: next, active: active, icon: icon)

    ~H"""
    <.th
      numeric={@column.numeric}
      aria-sort={if @active, do: direction(@table.dir)}
      data-identifier={!@column.numeric}
    >
      <.link
        :if={@column.key}
        patch={with_query(@range, sort: @column.key, dir: @next, page: nil)}
        id={"sort-#{@column.key}"}
        aria-label={"#{@column.label}, sort #{direction(@next)}"}
        class={[
          "inline-flex items-center gap-1 rounded-sm py-1 transition-colors hover:text-accent-ink focus-visible:outline-2 focus-visible:-outline-offset-2 focus-visible:outline-accent-ink",
          @column.numeric && "flex-row-reverse",
          @active && "text-foreground"
        ]}
      >
        {@column.label}
        <.icon
          name={@icon}
          class={["size-4 shrink-0", @active && "text-accent-ink"]}
        />
      </.link>
      <span :if={!@column.key}>{@column.label}</span>
    </.th>
    """
  end

  defp direction("asc"), do: "ascending"
  defp direction("desc"), do: "descending"

  @doc """
  Add `phx-hook="MobileTable"` to a table with an ID and one header row.
  Put this button in the first cell of each expandable row.
  Mark the other cells to show when collapsed with `data-summary`.
  Use `data-wide` for a field that needs both columns.
  """
  attr :id, :string, required: true
  attr :label, :string, required: true

  def mobile_toggle(assigns) do
    ~H"""
    <button
      type="button"
      id={@id}
      class="mobile-toggle hidden"
      aria-label={"Details for #{@label}"}
      aria-expanded="false"
      phx-click={JS.toggle_attribute({"aria-expanded", "true", "false"})}
    >
      <.icon name="hero-chevron-down-micro" class="size-5" />
    </button>
    """
  end

  @doc "The row count and the page links, under the table."
  attr :id, :string, required: true
  attr :table, __MODULE__, required: true
  attr :range, :map, required: true

  def pager(assigns) do
    t = assigns.table
    last = max(div(t.total + t.per - 1, t.per), 1)
    pages = Enum.uniq([1 | Enum.to_list(max(t.page - 2, 1)..min(t.page + 2, last)//1)] ++ [last])

    assigns =
      assign(assigns,
        first: min(offset(t) + 1, t.total),
        last_row: min(offset(t) + t.per, t.total),
        last: last,
        pages: pages
      )

    ~H"""
    <nav
      id={@id}
      aria-label="Pages"
      class="mt-3 flex flex-wrap items-center justify-between gap-2 text-xs text-muted-foreground"
    >
      <span class="tabular-nums">
        Showing {count(@first)} to {count(@last_row)} of {count(@table.total)}
      </span>
      <span :if={@last > 1} class="flex items-center gap-1">
        <.page_link :if={@table.page > 1} range={@range} page={@table.page - 1} label="Previous" />
        <%= for {p, i} <- Enum.with_index(@pages) do %>
          <span :if={i > 0 and p - Enum.at(@pages, i - 1) > 1} class="px-1">…</span>
          <.page_link range={@range} page={p} label={count(p)} current={p == @table.page} />
        <% end %>
        <.page_link :if={@table.page < @last} range={@range} page={@table.page + 1} label="Next" />
      </span>
    </nav>
    """
  end

  attr :range, :map, required: true
  attr :page, :integer, required: true
  attr :label, :string, required: true
  attr :current, :boolean, default: false

  defp page_link(assigns) do
    ~H"""
    <.link
      patch={with_query(@range, page: if(@page == 1, do: nil, else: @page))}
      aria-current={@current && "page"}
      class={[
        "rounded-md px-2 py-1 tabular-nums transition",
        if(@current,
          do: "bg-accent-ink/10 text-accent-ink",
          else: "hover:bg-muted hover:text-foreground"
        )
      ]}
    >
      {@label}
    </.link>
    """
  end

  def export_path(table, query) do
    query = Map.drop(query, ["page", "sample"])
    query = if Geared.Tenant.id() == :demo, do: Map.put(query, "sample", "1"), else: query
    "/export/#{table}?" <> URI.encode_query(query)
  end

  @doc """
  "Export CSV" and "Copy as text" for the table with the DOM ID `for`.
  The export link has the query of the page, so the CSV has the same
  range, filters and sort.
  """
  attr :for, :string, required: true
  attr :export, :string, required: true, doc: "the table name of `GearedWeb.ExportController`"
  attr :range, :map, required: true
  attr :total, :integer, required: true

  def tools(assigns) do
    ~H"""
    <div class="flex flex-wrap items-center gap-2">
      <.button
        id={"#{@for}-export"}
        href={export_path(@export, @range.query)}
      >
        <.icon name="hero-arrow-down-tray-micro" class="size-4" />
        Export {count(@total)} {if @total == 1, do: "row", else: "rows"} as CSV
      </.button>
      <.copy id={"#{@for}-copy"} table={@for} />
    </div>
    """
  end

  @doc """
  "Copy as text": copies the Markdown of the table with the DOM ID
  `table`, or the text of the element with the DOM ID `text`. The button
  reads the element at the click, so the text follows each patch of the
  page.
  """
  attr :id, :string, required: true
  attr :table, :string, default: nil
  attr :text, :string, default: nil

  def copy(assigns) do
    ~H"""
    <span id={@id} phx-hook=".CopyTable" phx-update="ignore" data-table={@table} data-text={@text}>
      <.button type="button">
        <.icon name="hero-clipboard-document-micro" class="size-4" />
        <span data-label>Copy as text</span>
      </.button>
    </span>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".CopyTable">
      // Copies the rows of a table as a Markdown table, or the text of an
      // element. When the browser refuses the clipboard, the text shows
      // selected in a box instead.
      export default {
        mounted() {
          this.el.querySelector("button").addEventListener("click", () => this.copy())
        },
        markdown() {
          if (this.el.dataset.text) return document.getElementById(this.el.dataset.text).textContent
          const table = document.getElementById(this.el.dataset.table)
          // A header shows in capitals with CSS, so it uses the source text.
          const text = (cell) =>
            (cell.tagName === "TH" ? cell.textContent : cell.innerText)
              .replace(/\s+/g, " ").trim().replace(/\|/g, "\\|")
          // Read innerText with all fields visible, including block separators.
          table.setAttribute("data-copying", "")
          const rows = [...table.querySelectorAll("tr")].map((tr) => [...tr.cells].map(text))
          table.removeAttribute("data-copying")
          const line = (cells) => `| ${cells.join(" | ")} |`
          const [head, ...body] = rows
          return [line(head), line(head.map(() => "---")), ...body.map(line)].join("\n")
        },
        copy() {
          const markdown = this.markdown()
          const label = this.el.querySelector("[data-label]")
          const done = () => {
            label.textContent = "Copied"
            setTimeout(() => (label.textContent = "Copy as text"), 2000)
          }
          const select = () => {
            let box = this.el.querySelector("textarea")
            if (!box) {
              box = document.createElement("textarea")
              box.readOnly = true
              box.className = "mt-2 block h-40 w-full max-w-xl rounded-lg border border-input bg-card p-2 font-mono text-xs"
              this.el.appendChild(box)
            }
            box.value = markdown
            box.select()
            label.textContent = "Press Ctrl+C or ⌘C"
          }
          if (navigator.clipboard) navigator.clipboard.writeText(markdown).then(done, select)
          else select()
        }
      }
    </script>
    """
  end

  @doc """
  "Download CSV" for the table with the DOM ID `table`. Each cell of the
  table carries its CSV text in `data-csv` (`GearedWeb.Charts.td/1`), so
  the hook only joins the cells and the server keeps the rules of
  `csv/2`.
  """
  attr :id, :string, required: true
  attr :table, :string, required: true
  attr :name, :string, required: true, doc: "the file name, without `.csv`"

  def download(assigns) do
    ~H"""
    <span id={@id} phx-hook=".DownloadCsv" phx-update="ignore" data-table={@table} data-name={@name}>
      <.button type="button">
        <.icon name="hero-arrow-down-tray-micro" class="size-4" /> Download CSV
      </.button>
    </span>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".DownloadCsv">
      export default {
        mounted() {
          this.el.querySelector("button").addEventListener("click", () => {
            const table = document.getElementById(this.el.dataset.table)
            const rows = [...table.querySelectorAll("tr")]
              .map((tr) => [...tr.cells].map((cell) => cell.dataset.csv ?? "").join(","))
            const blob = new Blob([rows.join("\r\n") + "\r\n"], {type: "text/csv"})
            const link = document.createElement("a")
            link.href = URL.createObjectURL(blob)
            link.download = `${this.el.dataset.name}.csv`
            link.click()
            setTimeout(() => URL.revokeObjectURL(link.href), 1000)
          })
        }
      }
    </script>
    """
  end
end
