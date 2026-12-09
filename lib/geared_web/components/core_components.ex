defmodule GearedWeb.CoreComponents do
  @moduledoc """
  The UI components of Geared.

  The components use the design tokens in `assets/css/app.css`. The token
  names follow shadcn/ui: `background`, `card`, `muted`, `border`,
  `primary`, `chart-1` and so on. Neon colors are for data and accents, so
  text uses `foreground`, `muted-foreground` or `accent-ink`.

  Type roles:

  - `font-display` (Familjen Grotesk 600): page titles and large
    section headings.
  - `font-sans` (Golos Text, the default): all other text, labels, tables
    and numbers. The body sets tabular figures.
  - `font-mono` (Azeret Mono): code, commands and identifiers only.
  """
  use Phoenix.Component

  alias Phoenix.LiveView.JS

  @doc "Renders flash notices."
  attr :id, :string, doc: "the optional id of flash container"
  attr :flash, :map, default: %{}, doc: "the map of flash messages to display"
  attr :title, :string, default: nil
  attr :kind, :atom, values: [:info, :error], doc: "used for styling and flash lookup"
  attr :rest, :global, doc: "the arbitrary HTML attributes to add to the flash container"

  slot :inner_block, doc: "the optional inner block that renders the flash message"

  def flash(assigns) do
    assigns = assign_new(assigns, :id, fn -> "flash-#{assigns.kind}" end)

    ~H"""
    <div
      :if={msg = render_slot(@inner_block) || Phoenix.Flash.get(@flash, @kind)}
      id={@id}
      phx-click={JS.push("lv:clear-flash", value: %{key: @kind}) |> hide("##{@id}")}
      role="alert"
      class="fixed top-4 right-4 z-50"
      {@rest}
    >
      <div class={[
        "flex w-80 sm:w-96 items-start gap-3 rounded-xl border bg-card p-4 text-sm shadow-lg",
        @kind == :info && "border-border",
        @kind == :error && "border-destructive"
      ]}>
        <.icon :if={@kind == :info} name="hero-information-circle" class="size-5 shrink-0" />
        <.icon
          :if={@kind == :error}
          name="hero-exclamation-circle"
          class="size-5 shrink-0 text-destructive"
        />
        <div class="flex-1">
          <p :if={@title} class="font-semibold">{@title}</p>
          <p class="text-muted-foreground">{msg}</p>
        </div>
        <button type="button" class="group cursor-pointer" aria-label="close">
          <.icon name="hero-x-mark" class="size-5 text-muted-foreground group-hover:text-foreground" />
        </button>
      </div>
    </div>
    """
  end

  @doc "Renders a button, or a link that looks like a button."
  attr :variant, :string, default: "outline", values: ~w(primary outline ghost)
  attr :class, :any, default: nil
  attr :rest, :global, include: ~w(href navigate patch method disabled type name value)
  slot :inner_block, required: true

  def button(assigns) do
    assigns =
      assign(assigns,
        classes: [
          "inline-flex items-center gap-2 rounded-lg px-3 py-1.5 text-xs font-semibold uppercase tracking-[0.08em] transition cursor-pointer disabled:opacity-50 disabled:cursor-wait",
          case assigns.variant do
            "primary" -> "bg-primary text-primary-foreground shadow-primary hover:glow"
            "outline" -> "border border-input hover:border-ring hover:text-accent-ink"
            "ghost" -> "text-muted-foreground hover:text-foreground"
          end,
          assigns.class
        ]
      )

    if assigns.rest[:href] || assigns.rest[:navigate] || assigns.rest[:patch] do
      ~H"""
      <.link class={@classes} {@rest}>{render_slot(@inner_block)}</.link>
      """
    else
      ~H"""
      <button class={@classes} {@rest}>{render_slot(@inner_block)}</button>
      """
    end
  end

  @doc "Renders a text input or a select with a label and error messages."
  attr :id, :any, default: nil
  attr :name, :any
  attr :label, :string, default: nil
  attr :value, :any
  attr :type, :string, default: "text"
  attr :options, :list, default: [], doc: "the options of a select, as for options_for_select/2"
  attr :field, Phoenix.HTML.FormField, doc: "a form field struct, for example: @form[:email]"
  attr :errors, :list, default: []

  attr :rest, :global,
    include: ~w(autocomplete disabled list maxlength min placeholder readonly required step)

  def input(%{field: %Phoenix.HTML.FormField{} = field} = assigns) do
    errors = if Phoenix.Component.used_input?(field), do: field.errors, else: []

    assigns
    |> assign(field: nil, id: assigns.id || field.id)
    |> assign(:errors, Enum.map(errors, &translate_error(&1)))
    |> assign_new(:name, fn -> field.name end)
    |> assign_new(:value, fn -> field.value end)
    |> input()
  end

  def input(%{type: "select"} = assigns) do
    ~H"""
    <div class="mb-2">
      <label for={@id} class="block">
        <span
          :if={@label}
          class="mb-1.5 block text-[11px] font-semibold uppercase tracking-[0.08em] text-muted-foreground"
        >
          {@label}
        </span>
        <select
          name={@name}
          id={@id}
          class="w-full rounded-lg border border-input bg-card px-3 py-2 text-sm outline-none transition placeholder:text-muted-foreground focus:border-ring focus:glow"
          {@rest}
        >
          {Phoenix.HTML.Form.options_for_select(@options, @value)}
        </select>
      </label>
      <p :for={msg <- @errors} class="mt-1.5 flex items-center gap-2 text-sm text-destructive">
        <.icon name="hero-exclamation-circle" class="size-5" />{msg}
      </p>
    </div>
    """
  end

  def input(assigns) do
    ~H"""
    <div class="mb-2">
      <label for={@id} class="block">
        <span
          :if={@label}
          class="mb-1.5 block text-[11px] font-semibold uppercase tracking-[0.08em] text-muted-foreground"
        >
          {@label}
        </span>
        <input
          type={@type}
          name={@name}
          id={@id}
          value={Phoenix.HTML.Form.normalize_value(@type, @value)}
          class={[
            "w-full rounded-lg border bg-card px-3 py-2 text-sm outline-none transition placeholder:text-muted-foreground focus:border-ring focus:glow",
            if(@errors == [], do: "border-input", else: "border-destructive")
          ]}
          {@rest}
        />
      </label>
      <p :for={msg <- @errors} class="mt-1.5 flex items-center gap-2 text-sm text-destructive">
        <.icon name="hero-exclamation-circle" class="size-5" />{msg}
      </p>
    </div>
    """
  end

  @doc "Renders the title block of a page."
  slot :inner_block, required: true, doc: "the page name or title"
  slot :line, doc: "one short line under the title, such as the question the page answers"
  slot :subtitle
  slot :actions

  def page_header(assigns) do
    ~H"""
    <header class="flex flex-wrap items-end justify-between gap-4">
      <div class="min-w-0">
        <h1 class="text-balance font-display text-3xl font-semibold leading-[1.1] tracking-[-0.03em] sm:text-4xl">
          {render_slot(@inner_block)}
        </h1>
        <p :if={@line != []} class="mt-1.5 max-w-2xl text-pretty text-base text-muted-foreground">
          {render_slot(@line)}
        </p>
        <p :if={@subtitle != []} class="mt-2 max-w-2xl text-sm text-muted-foreground">
          {render_slot(@subtitle)}
        </p>
      </div>
      <div :if={@actions != []} class="flex items-center gap-2">{render_slot(@actions)}</div>
    </header>
    """
  end

  @doc """
  Renders a card with a title. A card that uses pull request data on a
  page with other sources passes `synced`, and shows its own freshness
  line (`GearedWeb.Freshness`).
  """
  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :class, :any, default: nil
  attr :synced, :map, default: nil, doc: "the result of `GearedWeb.Freshness.pull_requests/1`"
  slot :inner_block, required: true

  def card(assigns) do
    ~H"""
    <section id={@id} class={["min-w-0 rounded-2xl border border-border bg-card p-5", @class]}>
      <h2 class="mb-4 text-base font-semibold">
        {@title}
      </h2>
      {render_slot(@inner_block)}
      <GearedWeb.Freshness.pull_requests_line
        :if={@synced}
        id={"#{@id}-synced"}
        data={@synced}
        class="mt-3"
      />
    </section>
    """
  end

  @doc """
  Renders a headline number, with its change from the previous period
  (`GearedWeb.Metrics.change/4`) when there is one.
  """
  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :value, :string, required: true
  attr :hint, :string, default: nil
  attr :change, :map, default: nil
  attr :href, :string, default: nil, doc: "the list of the rows behind the value"
  attr :synced, :map, default: nil, doc: "as on `card/1`, for a value with pull request data"

  def stat(assigns) do
    ~H"""
    <div id={@id} class="min-w-0 rounded-2xl border border-border bg-card p-5">
      <div class="text-sm font-medium text-muted-foreground">
        {@label}
      </div>
      <div class="mt-3 flex flex-wrap items-baseline gap-x-3 gap-y-1">
        <.link
          :if={@href}
          navigate={@href}
          class="text-4xl font-bold leading-none tracking-tight underline decoration-border decoration-2 underline-offset-4 transition hover:text-accent-ink hover:decoration-accent-ink sm:text-5xl"
        >
          {@value}
        </.link>
        <span :if={!@href} class="text-4xl font-bold leading-none tracking-tight sm:text-5xl">
          {@value}
        </span>
        <.change :if={@change} change={@change} />
      </div>
      <div :if={@hint} class="mt-2 text-xs text-muted-foreground">{@hint}</div>
      <GearedWeb.Freshness.pull_requests_line
        :if={@synced}
        id={"#{@id}-synced"}
        data={@synced}
        class="mt-2"
      />
    </div>
    """
  end

  @doc """
  Renders label and value rows. Each row is `{label, value, extra, color}`,
  or `{label, value, extra, color, href}` when the label links to the rows
  behind the value (`GearedWeb.Filters.path/4`).
  """
  attr :rows, :list, required: true

  def rows(assigns) do
    assigns =
      assign(assigns,
        rows:
          Enum.map(assigns.rows, fn
            {label, value, extra, color} -> {label, value, extra, color, nil}
            row -> row
          end)
      )

    ~H"""
    <dl class="divide-y divide-border text-sm">
      <div :for={{label, value, extra, color, href} <- @rows} class="flex items-center gap-2 py-2">
        <span :if={color} class="inline-block size-2.5 rounded-sm" style={"background: #{color}"} />
        <dt class="flex-1 truncate">
          <.link :if={href} navigate={href} class="hover:text-accent-ink hover:underline">
            {label}
          </.link>
          <span :if={!href}>{label}</span>
        </dt>
        <dd :if={extra} class="w-16 text-right text-xs tabular-nums text-muted-foreground">
          {extra}
        </dd>
        <dd class="w-24 text-right text-xs tabular-nums">{value}</dd>
      </div>
    </dl>
    """
  end

  @doc """
  Renders the message for a card without data. With the `range` of the
  page, it links the next step: the window of the newest data of the
  view, or a longer range (`GearedWeb.DateRange.next_step/1`).
  """
  attr :range, :map, default: nil
  slot :inner_block

  def empty(assigns) do
    assigns =
      assign(assigns, :step, assigns.range && GearedWeb.DateRange.next_step(assigns.range))

    ~H"""
    <div class="py-2 text-sm text-muted-foreground">
      <p>{render_slot(@inner_block) || "No data in this range yet."}</p>
      <.link
        :if={@step}
        patch={elem(@step, 1)}
        class="mt-2 inline-flex items-center gap-1 rounded-lg border border-border px-2.5 py-1 text-xs font-semibold text-foreground transition-colors hover:bg-muted"
      >
        {elem(@step, 0)} <.icon name="hero-arrow-right-micro" class="size-3.5" />
      </.link>
    </div>
    """
  end

  @doc """
  Renders the long explanation of a card behind a native `<details>`, so
  the card shows only its short lines (rule 10 of `docs/vision.md`).
  """
  attr :id, :string, default: nil
  attr :summary, :string, default: "How is this counted?"
  attr :class, :any, default: "mt-3"
  slot :inner_block, required: true

  def how(assigns) do
    ~H"""
    <details id={@id} class={["group text-xs text-muted-foreground", @class]}>
      <summary class="cursor-pointer select-none list-none hover:text-foreground">
        <.icon
          name="hero-chevron-right-micro"
          class="size-3.5 transition-transform group-open:rotate-90"
        /> {@summary}
      </summary>
      <div class="mt-1.5 space-y-1.5">{render_slot(@inner_block)}</div>
    </details>
    """
  end

  @doc "Renders the low confidence label of a value with `n` events of its base."
  attr :id, :string, default: nil
  attr :n, :integer, required: true

  attr :unit, :string,
    required: true,
    values: [
      "turns",
      "changes",
      "deliveries",
      "sessions",
      "human hours",
      "pull requests",
      "calls"
    ]

  attr :class, :string, default: nil

  def low_confidence(assigns) do
    ~H"""
    <span
      id={@id}
      class={["whitespace-nowrap text-[11px] font-normal text-muted-foreground", @class]}
    >
      {GearedWeb.Metrics.low_confidence_text(@n, @unit)}
    </span>
    """
  end

  @doc """
  Renders a change from the previous period of `GearedWeb.Metrics.change/4`
  with its word: green for better, red for worse, gray within noise or for
  a neutral metric.
  """
  attr :id, :string, default: nil
  attr :change, :map, required: true
  attr :class, :string, default: nil
  attr :title, :string, default: "Change from the previous period"

  def change(assigns) do
    ~H"""
    <span
      id={@id}
      title={@title}
      class={[
        "whitespace-nowrap rounded-md px-1.5 py-0.5 text-[11px] tabular-nums",
        change_class(@change.verdict),
        @class
      ]}
    >
      {GearedWeb.Metrics.change_text(@change)}
    </span>
    """
  end

  defp change_class(:better), do: "bg-success/15 text-success"
  defp change_class(:worse), do: "bg-destructive/15 text-destructive"
  defp change_class(_verdict), do: "bg-muted text-muted-foreground"

  @doc "Renders a filter choice that patches the URL."
  attr :id, :string, default: nil
  attr :active, :boolean, required: true
  attr :patch, :string, required: true
  slot :inner_block, required: true

  def pill(assigns) do
    ~H"""
    <.link
      id={@id}
      patch={@patch}
      aria-current={@active && "true"}
      class={[
        "rounded-lg px-3 py-1.5 text-xs font-semibold uppercase tracking-[0.08em] transition",
        if(@active,
          do: "bg-primary text-primary-foreground shadow-primary",
          else: "text-muted-foreground hover:bg-muted hover:text-foreground"
        )
      ]}
    >
      {render_slot(@inner_block)}
    </.link>
    """
  end

  @doc "Renders a group of pills in one rounded bar."
  slot :inner_block, required: true

  def pill_group(assigns) do
    ~H"""
    <div class="inline-flex flex-wrap items-center gap-1 rounded-xl border border-input bg-card p-1">
      {render_slot(@inner_block)}
    </div>
    """
  end

  @doc "Renders a table header cell. Numbers are right-aligned."
  attr :numeric, :boolean, default: false
  slot :inner_block, required: true

  def th(assigns) do
    ~H"""
    <th class={[
      "py-2 pr-4 text-[11px] font-semibold uppercase tracking-[0.1em] text-muted-foreground last:pr-0",
      if(@numeric, do: "text-right", else: "text-left")
    ]}>
      {render_slot(@inner_block)}
    </th>
    """
  end

  @doc """
  Renders a [Heroicon](https://heroicons.com).

      <.icon name="hero-x-mark" />
  """
  attr :name, :string, required: true
  attr :class, :any, default: "size-4"

  def icon(%{name: "hero-" <> _} = assigns) do
    ~H"""
    <span class={[@name, @class]} />
    """
  end

  ## JS Commands

  def show(js \\ %JS{}, selector) do
    JS.show(js,
      to: selector,
      time: 300,
      transition:
        {"transition-all ease-out duration-300",
         "opacity-0 translate-y-4 sm:translate-y-0 sm:scale-95",
         "opacity-100 translate-y-0 sm:scale-100"}
    )
  end

  def hide(js \\ %JS{}, selector) do
    JS.hide(js,
      to: selector,
      time: 200,
      transition:
        {"transition-all ease-in duration-200", "opacity-100 translate-y-0 sm:scale-100",
         "opacity-0 translate-y-4 sm:translate-y-0 sm:scale-95"}
    )
  end

  @doc "Translates an error message."
  def translate_error({msg, opts}) do
    Enum.reduce(opts, msg, fn {key, value}, acc ->
      String.replace(acc, "%{#{key}}", fn _ -> to_string(value) end)
    end)
  end
end
