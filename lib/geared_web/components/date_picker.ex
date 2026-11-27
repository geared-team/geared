defmodule GearedWeb.DatePicker do
  @moduledoc """
  The custom range control of the range row: a pill that opens a calendar
  of whole days in the dashboard time zone.

  The calendar runs in the browser, so the hover preview and the keyboard
  do not wait for the server. The second day, or a shortcut, patches the
  URL once with `from` and `to` (see `GearedWeb.DateRange`). The other
  parameters of the URL stay.

  A range that the person picks in the range row (a preset or the
  calendar) stays for the tab: `app.js` adds it to the links to other
  pages.
  """

  use Phoenix.Component

  import GearedWeb.CoreComponents, only: [icon: 1]

  alias GearedWeb.DateRange

  attr :id, :string, default: "date-range"
  attr :range, :map, required: true, doc: "a `GearedWeb.DateRange`"

  def date_range(assigns) do
    custom? = assigns.range.key == "custom"
    assigns = assign(assigns, custom?: custom?, label: DateRange.label(assigns.range))

    ~H"""
    <div
      id={@id}
      phx-hook=".DateRange"
      phx-update="ignore"
      class="shrink-0 max-md:order-first md:relative"
      data-custom={to_string(@custom?)}
      data-from={Date.to_iso8601(@range.from)}
      data-to={Date.to_iso8601(@range.to)}
      data-today={Date.to_iso8601(@range.today)}
      data-min={@range.first && Date.to_iso8601(@range.first)}
      data-label={@label}
      data-query={URI.encode_query(DateRange.query(@range))}
      data-tz={Geared.Analytics.timezone()}
    >
      <button
        type="button"
        data-trigger
        data-active={to_string(@custom?)}
        aria-haspopup="dialog"
        aria-expanded="false"
        title={@label}
        class={[
          "inline-flex items-center gap-1.5 rounded-lg px-3 py-1.5 text-xs font-semibold uppercase tracking-[0.08em] transition",
          "text-muted-foreground hover:bg-muted hover:text-foreground",
          "data-[active=true]:bg-primary data-[active=true]:text-primary-foreground data-[active=true]:shadow-primary data-[active=true]:normal-case data-[active=true]:tracking-normal",
          "aria-expanded:bg-muted aria-expanded:text-foreground"
        ]}
      >
        <.icon name="hero-calendar-days" class="size-4" />
        <span data-trigger-label>{if @custom?, do: @label, else: "Dates"}</span>
      </button>
      <div data-panel hidden role="dialog" aria-label="Choose the first and last day" class="dp-panel">
      </div>
    </div>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".DateRange">
      const DAY = 86400000
      const parse = (s) => {
        if (!s) return null
        const [y, m, d] = s.split("-").map(Number)
        return Date.UTC(y, m - 1, d) / DAY
      }
      const date = (n) => new Date(n * DAY)
      const iso = (n) => date(n).toISOString().slice(0, 10)
      const fmt = (opts) => new Intl.DateTimeFormat("en-US", {timeZone: "UTC", ...opts})
      const monthName = fmt({month: "long", year: "numeric"})
      const longDay = fmt({weekday: "long", month: "long", day: "numeric", year: "numeric"})
      const short = fmt({month: "short", day: "numeric"})
      const shortYear = fmt({month: "short", day: "numeric", year: "numeric"})
      const weekday = (n) => (date(n).getUTCDay() + 6) % 7 // Monday is 0
      const monthStart = (y, m) => Date.UTC(y, m, 1) / DAY
      const ym = (n) => [date(n).getUTCFullYear(), date(n).getUTCMonth()]
      const addMonths = ([y, m], k) => [y + Math.floor((m + k) / 12), (((m + k) % 12) + 12) % 12]
      const span = (a, b) => b - a + 1
      const ICON = (d) =>
        `<svg viewBox="0 0 20 20" fill="currentColor" aria-hidden="true" class="size-4"><path fill-rule="evenodd" d="${d}" clip-rule="evenodd"/></svg>`
      const LEFT = ICON("M11.78 5.22a.75.75 0 0 1 0 1.06L8.06 10l3.72 3.72a.75.75 0 1 1-1.06 1.06l-4.25-4.25a.75.75 0 0 1 0-1.06l4.25-4.25a.75.75 0 0 1 1.06 0Z")
      const RIGHT = ICON("M8.22 5.22a.75.75 0 0 1 1.06 0l4.25 4.25a.75.75 0 0 1 0 1.06l-4.25 4.25a.75.75 0 0 1-1.06-1.06L11.94 10 8.22 6.28a.75.75 0 0 1 0-1.06Z")

      export default {
        mounted() {
          this.trigger = this.el.querySelector("[data-trigger]")
          this.panel = this.el.querySelector("[data-panel]")
          this.wide = window.matchMedia("(min-width: 768px)")
          this.isOpen = false

          this.trigger.addEventListener("click", () => (this.isOpen ? this.close(true) : this.open()))
          this.panel.addEventListener("click", (e) => this.onClick(e))
          this.panel.addEventListener("pointerover", (e) => this.onHover(e))
          this.panel.addEventListener("pointerleave", () => this.preview(null))
          this.panel.addEventListener("keydown", (e) => this.onKey(e))
          this.onOutside = (e) => {
            if (this.isOpen && !this.el.contains(e.target)) this.close(false)
          }
          this.onEscape = (e) => {
            if (this.isOpen && e.key === "Escape") {
              e.preventDefault()
              this.close(true)
            }
          }
          this.onResize = () => this.isOpen && this.render()
          document.addEventListener("pointerdown", this.onOutside)
          document.addEventListener("keydown", this.onEscape)
          this.wide.addEventListener("change", this.onResize)
          this.query = this.el.dataset.query
          this.read()
        },

        // A new range closes the calendar. Another render, such as new data,
        // keeps it open with the day already picked.
        updated() {
          const query = this.el.dataset.query
          this.read()
          if (query !== this.query) this.close(false)
          this.query = query
        },

        destroyed() {
          document.removeEventListener("pointerdown", this.onOutside)
          document.removeEventListener("keydown", this.onEscape)
          this.wide.removeEventListener("change", this.onResize)
        },

        read() {
          const d = this.el.dataset
          this.custom = d.custom === "true"
          this.from = parse(d.from)
          this.to = parse(d.to)
          this.today = parse(d.today)
          this.min = parse(d.min)
          this.trigger.dataset.active = String(this.custom)
          this.trigger.title = d.label
          this.trigger.querySelector("[data-trigger-label]").textContent = this.custom ? d.label : "Dates"
        },

        open() {
          this.isOpen = true
          this.anchor = null
          this.hover = null
          this.focus = this.to
          const months = this.wide.matches ? 2 : 1
          this.view = addMonths(ym(this.to), 1 - months)
          this.trigger.setAttribute("aria-expanded", "true")
          this.panel.hidden = false
          this.render()
          this.place()
          this.focusDay()
        },

        close(refocus) {
          if (!this.isOpen) return
          this.isOpen = false
          this.panel.hidden = true
          this.trigger.setAttribute("aria-expanded", "false")
          if (refocus) this.trigger.focus()
        },

        // Keeps the panel inside the window on a wide screen. On a narrow
        // screen, CSS shows it as a sheet at the bottom.
        place() {
          this.panel.style.left = ""
          if (!this.wide.matches) return
          const rect = this.panel.getBoundingClientRect()
          const over = rect.right - (window.innerWidth - 16)
          if (over > 0) this.panel.style.left = `${-over}px`
        },

        disabled(n) {
          if (n > this.today) return true
          return this.min !== null && n < this.min
        },

        clamp(n) {
          return Math.min(Math.max(n, this.min ?? -Infinity), this.today)
        },

        // Calendar shortcuts. The pills of the page are the rolling ones.
        shortcuts() {
          const t = this.today
          const [y, m] = ym(t)
          const weekStart = t - weekday(t)
          const thisMonth = monthStart(y, m)
          const lastMonth = monthStart(...addMonths([y, m], -1))
          const quarter = monthStart(y, m - (m % 3))
          const lastQuarter = monthStart(...addMonths([y, m - (m % 3)], -3))
          return [
            ["This week", weekStart, t],
            ["Last week", weekStart - 7, weekStart - 1],
            ["This month", thisMonth, t],
            ["Last month", lastMonth, thisMonth - 1],
            ["This quarter", quarter, t],
            ["Last quarter", lastQuarter, quarter - 1],
          ].map(([name, a, b]) => {
            const lo = this.min === null ? a : Math.max(a, this.min)
            return {name, a: lo, b, off: b < lo}
          })
        },

        label(a, b) {
          const f = ym(a)[0] === ym(this.today)[0] && ym(b)[0] === ym(this.today)[0] ? short : shortYear
          return a === b ? f.format(date(a)) : `${f.format(date(a))} – ${f.format(date(b))}`
        },

        render() {
          const months = this.wide.matches ? 2 : 1
          const grids = []
          for (let i = 0; i < months; i++) grids.push(this.month(addMonths(this.view, i), i, months))

          const shortcuts = this.shortcuts()
            .map(
              (s) => `<button type="button" class="dp-shortcut" data-from="${s.a}" data-to="${s.b}" ${s.off ? "disabled" : ""}>
                <span>${s.name}</span><span class="dp-shortcut-dates">${s.off ? "" : this.label(s.a, s.b)}</span>
              </button>`
            )
            .join("")

          this.panel.innerHTML = `
            <div class="dp-shortcuts" role="group" aria-label="Shortcuts">${shortcuts}</div>
            <div class="dp-main">
              <div class="dp-months">${grids.join("")}</div>
              <div class="dp-foot">
                <span class="dp-summary" aria-live="polite"></span>
                <span class="dp-tz">Days in ${this.el.dataset.tz}</span>
              </div>
            </div>`
          this.paint()
        },

        month([y, m], index, count) {
          const first = monthStart(y, m)
          const last = monthStart(...addMonths([y, m], 1)) - 1
          const cells = []
          for (let i = 0; i < weekday(first); i++) cells.push(`<span class="dp-blank"></span>`)
          for (let n = first; n <= last; n++) {
            cells.push(
              `<button type="button" class="dp-day" data-day="${n}" tabindex="-1" aria-label="${longDay.format(date(n))}"><span>${date(n).getUTCDate()}</span></button>`
            )
          }
          const prev = index === 0 ? `<button type="button" class="dp-nav" data-nav="-1" aria-label="Previous month">${LEFT}</button>` : `<span class="dp-nav-space"></span>`
          const next = index === count - 1 ? `<button type="button" class="dp-nav" data-nav="1" aria-label="Next month">${RIGHT}</button>` : `<span class="dp-nav-space"></span>`
          const names = ["Mo", "Tu", "We", "Th", "Fr", "Sa", "Su"].map((d) => `<span>${d}</span>`).join("")
          return `<div class="dp-month">
            <div class="dp-month-head">${prev}<span class="dp-month-name">${monthName.format(date(first))}</span>${next}</div>
            <div class="dp-weekdays" aria-hidden="true">${names}</div>
            <div class="dp-grid" role="grid">${cells.join("")}</div>
          </div>`
        },

        // The selection to show: the range being picked, or the current window.
        selection() {
          if (this.anchor === null) return [this.from, this.to]
          const other = this.hover ?? this.anchor
          return [Math.min(this.anchor, other), Math.max(this.anchor, other)]
        },

        paint() {
          const [a, b] = this.selection()
          const picking = this.anchor !== null
          for (const el of this.panel.querySelectorAll(".dp-day")) {
            const n = Number(el.dataset.day)
            const off = this.disabled(n)
            const inside = n >= a && n <= b
            const col = weekday(n)
            const lastOfMonth = date(n + 1).getUTCDate() === 1
            el.classList.toggle("is-off", off)
            el.classList.toggle("is-today", n === this.today)
            el.classList.toggle("is-in", inside)
            el.classList.toggle("is-start", n === a)
            el.classList.toggle("is-end", n === b)
            el.classList.toggle("is-picking", picking)
            el.classList.toggle("is-row-start", col === 0 || date(n).getUTCDate() === 1)
            el.classList.toggle("is-row-end", col === 6 || lastOfMonth)
            el.setAttribute("aria-disabled", String(off))
            el.setAttribute("aria-selected", String(inside))
            el.tabIndex = n === this.focus ? 0 : -1
          }
          const summary = this.panel.querySelector(".dp-summary")
          if (picking) {
            summary.innerHTML = `<strong>${this.label(a, b)}</strong> <span>· ${span(a, b)} ${span(a, b) === 1 ? "day" : "days"} · pick the last day</span>`
          } else {
            summary.innerHTML = this.custom
              ? `<strong>${this.label(this.from, this.to)}</strong> <span>· ${span(this.from, this.to)} days · pick the first day</span>`
              : `<span>Pick the first day</span>`
          }
        },

        focusDay() {
          this.panel.querySelector(`[data-day="${this.focus}"]`)?.focus({preventScroll: true})
        },

        // Moves the focus, and the months when the day is not on screen.
        move(n) {
          this.focus = this.clamp(n)
          const months = this.wide.matches ? 2 : 1
          const first = monthStart(...this.view)
          const last = monthStart(...addMonths(this.view, months)) - 1
          if (this.anchor !== null) this.hover = this.focus
          if (this.focus < first || this.focus > last) {
            this.view = this.focus < first ? ym(this.focus) : addMonths(ym(this.focus), 1 - months)
            this.render()
          } else {
            this.paint()
          }
          this.focusDay()
        },

        pick(n) {
          if (this.disabled(n)) return
          if (this.anchor === null) {
            this.anchor = n
            this.hover = n
            this.focus = n
            this.paint()
            this.focusDay()
          } else {
            this.commit(Math.min(this.anchor, n), Math.max(this.anchor, n))
          }
        },

        commit(a, b) {
          const url = new URL(window.location.href)
          url.searchParams.delete("range")
          url.searchParams.set("from", iso(a))
          url.searchParams.set("to", iso(b))
          try { sessionStorage.setItem("geared:range", `from=${iso(a)}&to=${iso(b)}`) } catch (_) {}
          this.close(true)
          this.js().patch(url.pathname + url.search)
        },

        preview(n) {
          if (this.anchor === null) return
          this.hover = n
          this.paint()
        },

        onHover(e) {
          const day = e.target.closest(".dp-day")
          if (day && !this.disabled(Number(day.dataset.day))) this.preview(Number(day.dataset.day))
        },

        onClick(e) {
          const nav = e.target.closest("[data-nav]")
          if (nav) {
            this.view = addMonths(this.view, Number(nav.dataset.nav))
            this.render()
            return
          }
          const shortcut = e.target.closest(".dp-shortcut")
          if (shortcut && !shortcut.disabled) {
            this.commit(Number(shortcut.dataset.from), Number(shortcut.dataset.to))
            return
          }
          const day = e.target.closest(".dp-day")
          if (day) this.pick(Number(day.dataset.day))
        },

        onKey(e) {
          const day = e.target.closest(".dp-day")
          if (!day) return
          const n = this.focus
          const [y, m] = ym(n)
          const shiftMonth = (k) => {
            const [ny, nm] = addMonths([y, m], k)
            const end = monthStart(...addMonths([ny, nm], 1)) - 1
            return Math.min(monthStart(ny, nm) + date(n).getUTCDate() - 1, end)
          }
          const moves = {
            ArrowLeft: n - 1,
            ArrowRight: n + 1,
            ArrowUp: n - 7,
            ArrowDown: n + 7,
            Home: n - weekday(n),
            End: n + 6 - weekday(n),
            PageUp: shiftMonth(e.shiftKey ? -12 : -1),
            PageDown: shiftMonth(e.shiftKey ? 12 : 1),
          }
          if (e.key in moves) {
            e.preventDefault()
            this.move(moves[e.key])
          } else if (e.key === "Enter" || e.key === " ") {
            e.preventDefault()
            this.pick(n)
          }
        },
      }
    </script>
    """
  end
end
