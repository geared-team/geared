defmodule GearedWeb.DatePicker do
  @moduledoc "The range toolbar and its calendar. The draft stays in the browser until Apply."
  use Phoenix.Component

  import GearedWeb.CoreComponents, only: [icon: 1]

  alias GearedWeb.DateRange

  attr :id, :string, default: "date-range"
  attr :range, :map, required: true, doc: "a `GearedWeb.DateRange`"

  def date_range(assigns) do
    r = assigns.range
    {_, name, _} = List.keyfind(DateRange.presets(), r.key, 0, {nil, "Custom", nil})

    name =
      cond do
        r.back > 0 -> "Earlier period"
        r.days -> "Last " <> name
        true -> name
      end

    assigns =
      assign(assigns,
        name: name,
        previous: DateRange.adjacent(r, -1),
        next: DateRange.adjacent(r, 1),
        end_at: DateRange.data_end(r.data_until, DateTime.utc_now())
      )

    ~H"""
    <div class="dp-toolbar">
      <.arrow id="range-previous" label="Previous period" icon="hero-chevron-left" path={@previous} />
      <div
        id={@id}
        phx-hook=".DateRange"
        data-custom={to_string(@range.key == "custom")}
        data-from={@range.from}
        data-to={@range.to}
        data-today={@range.today}
        data-min={@range.first}
        data-key={@range.key}
        data-back={@range.back}
        data-end={DateTime.to_unix(@end_at, :millisecond)}
        data-query={URI.encode_query(DateRange.query(@range))}
        data-tz={Geared.Analytics.timezone()}
      >
        <button
          type="button"
          data-trigger
          aria-haspopup="dialog"
          aria-expanded="false"
          aria-controls={"#{@id}-dialog"}
        >
          <.icon name="hero-calendar-days" class="size-4 shrink-0 text-accent-ink" />
          <span class="dp-label"><strong>{@name}</strong><span id="range-dates">{DateRange.label(
            @range
          )}</span></span>
          <.icon name="hero-chevron-down" class="size-4 shrink-0" />
        </button>
        <dialog
          id={"#{@id}-dialog"}
          data-panel
          class="dp-panel"
          aria-labelledby={"#{@id}-title"}
          phx-update="ignore"
        >
          <div class="dp-head">
            <h2 id={"#{@id}-title"}>Select date range</h2>
            <span>{Geared.Analytics.timezone()}</span>
            <button type="button" data-cancel aria-label="Close calendar"><.icon
              name="hero-x-mark"
              class="size-5"
            /></button>
          </div>
          <div class="dp-body">
            <div class="dp-shortcuts" role="group" aria-label="Quick ranges">
              <a
                :for={{key, label, days} <- DateRange.presets()}
                id={"range-#{key}"}
                href={DateRange.preset_path(@range, key)}
                data-preset={key}
                data-days={days}
                aria-current={@range.key == key && @range.back == 0 && "true"}
                class="dp-shortcut"
              >
                {if days, do: "Last " <> label, else: label}
              </a>
              <div data-calendar-ranges></div>
            </div>
            <div class="dp-main">
              <select class="dp-mobile" aria-label="Quick ranges"></select>
              <div class="dp-fields">
                <label>From<input type="date" data-start required /></label>
                <label>To<input type="date" data-end-date required /></label>
              </div>
              <div class="dp-months" aria-label="Calendar"></div>
            </div>
          </div>
          <div class="dp-foot">
            <span class="dp-summary" role="status"></span>
            <button type="button" data-cancel>Cancel</button>
            <button type="button" data-apply>Apply</button>
          </div>
        </dialog>
      </div>
      <.arrow id="range-next" label="Next period" icon="hero-chevron-right" path={@next} />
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
          this.start = this.panel.querySelector("[data-start]")
          this.end = this.panel.querySelector("[data-end-date]")
          this.mobile = this.panel.querySelector(".dp-mobile")
          this.mobile.addEventListener("change", () => {
            if (this.mobile.value !== "") this.panel.querySelectorAll(".dp-shortcut")[Number(this.mobile.value)].click()
          })
          this.apply = this.panel.querySelector("[data-apply]")
          this.wide = window.matchMedia("(min-width: 800px)")
          this.trigger.addEventListener("click", () => this.open())
          this.panel.addEventListener("click", e => this.onClick(e))
          this.panel.addEventListener("pointerover", e => this.onHover(e))
          this.panel.querySelector(".dp-months").addEventListener("pointerleave", () => this.preview(null))
          this.panel.addEventListener("keydown", e => this.onKey(e))
          this.panel.addEventListener("cancel", e => { e.preventDefault(); this.close() })
          for (const field of [this.start,this.end]) field.addEventListener("input", () => this.edit(field))
          this.onResize = () => { if (this.panel.open) this.reveal(this.focus) }
          this.wide.addEventListener("change", this.onResize)
          this.updated()
        },

        updated() {
          const d = this.el.dataset
          if (this.panel.open && this.query !== d.query) this.close()
          this.query = d.query
          this.trigger.setAttribute("aria-expanded", String(this.panel.open))
          for (const link of this.panel.querySelectorAll("[data-preset]")) {
            const url = new URL(location.href)
            url.searchParams.delete("from")
            url.searchParams.delete("to")
            url.searchParams.set("range",link.dataset.preset)
            link.href = url.pathname + url.search
            if (link.dataset.preset === d.key && d.back === "0") link.setAttribute("aria-current","true")
            else link.removeAttribute("aria-current")
          }
        },

        destroyed() {
          this.wide.removeEventListener("change", this.onResize)
        },

        open() {
          const d = this.el.dataset
          this.today = parse(d.today)
          this.min = parse(d.min)
          this.dataEnd = Number(d.end)
          this.zone = new Intl.DateTimeFormat("en-CA",{timeZone:d.tz,year:"numeric",month:"2-digit",day:"2-digit",hour:"2-digit",minute:"2-digit",hourCycle:"h23"})
          for (const field of [this.start,this.end]) {
            field.max = d.today
            field.min = d.min || ""
          }
          this.panel.querySelector("[data-calendar-ranges]").innerHTML = this.shortcuts().map(s =>
            `<button type="button" class="dp-shortcut" data-from="${s.a}" data-to="${s.b}" ${s.off ? "disabled" : ""}>${s.name}</button>`
          ).join("")
          this.mobile.replaceChildren(new Option("Custom dates", ""))
          this.panel.querySelectorAll(".dp-shortcut").forEach((el,i) => {
            const option = new Option(el.textContent.trim(), String(i))
            option.disabled = el.disabled
            this.mobile.add(option)
          })
          this.draft(parse(d.from),parse(d.to),new URLSearchParams(this.query).get("range"))
          this.panel.showModal()
          this.trigger.setAttribute("aria-expanded","true")
          this.focusDay()
        },

        close() {
          this.panel.close()
          this.trigger.setAttribute("aria-expanded","false")
          this.trigger.focus({preventScroll:true})
        },

        local(ms) {
          const v = Object.fromEntries(this.zone.formatToParts(ms).map(p=>[p.type,p.value]))
          return {day:parse(`${v.year}-${v.month}-${v.day}`), time:`${v.hour}:${v.minute}`}
        },

        preset(link) {
          const key = link.dataset.preset
          const last = this.local(this.dataEnd - 1).day
          const [y,m] = ym(last)
          if (key === "all") return this.draft(this.min ?? last,last,key)
          if (key === "this-month") return this.draft(monthStart(y,m),last,key)
          if (key === "last-month") return this.draft(monthStart(y,m-1),monthStart(y,m)-1,key)
          this.draft(this.local(this.dataEnd - Number(link.dataset.days)*DAY).day,last,key)
        },

        draft(a,b,key) {
          this.key = key
          this.from = a
          this.to = b
          this.anchor = null
          this.hover = null
          this.start.value = iso(a)
          this.end.value = iso(b)
          this.reveal(b)
        },

        reveal(n) {
          this.focus = this.clamp(n)
          this.view = addMonths(ym(this.focus),this.wide.matches ? -1 : 0)
          this.render()
        },

        edit(field) {
          this.key = null
          this.anchor = null
          this.hover = null
          this.from = parse(this.start.value)
          this.to = parse(this.end.value)
          if (field.validity.valid) this.reveal(parse(field.value))
          else this.paint()
        },

        disabled(n) {
          if (n > this.today) return true
          return this.min !== null && n < this.min
        },

        clamp(n) {
          return Math.min(Math.max(n, this.min ?? -Infinity), this.today)
        },

        shortcuts() {
          const t = this.today
          const [y, m] = ym(t)
          const weekStart = t - weekday(t)
          const quarter = monthStart(y, m - (m % 3))
          const lastQuarter = monthStart(...addMonths([y, m - (m % 3)], -3))
          return [
            ["Today", t, t],
            ["Yesterday", t - 1, t - 1],
            ["Last 7 full days", t - 7, t - 1],
            ["This week", weekStart, t],
            ["Last week", weekStart - 7, weekStart - 1],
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

          this.panel.querySelector(".dp-months").innerHTML = grids.join("")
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
          const prev = index === 0 ? `<button type="button" class="dp-nav" data-nav="-1" ${this.min !== null && first <= this.min ? "disabled" : ""} aria-label="Previous month">${LEFT}</button>` : `<span class="dp-nav-space"></span>`
          const next = index === count - 1 ? `<button type="button" class="dp-nav" data-nav="1" ${last >= this.today ? "disabled" : ""} aria-label="Next month">${RIGHT}</button>` : `<span class="dp-nav-space"></span>`
          const names = ["Mo", "Tu", "We", "Th", "Fr", "Sa", "Su"].map((d) => `<span>${d}</span>`).join("")
          return `<div class="dp-month">
            <div class="dp-month-head">${prev}<span class="dp-month-name" aria-live="polite">${monthName.format(date(first))}</span>${next}</div>
            <div class="dp-weekdays" aria-hidden="true">${names}</div>
            <div class="dp-grid" role="group" aria-label="${monthName.format(date(first))}">${cells.join("")}</div>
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
            const inside = a !== null && b !== null && n >= a && n <= b
            const col = weekday(n)
            const lastOfMonth = date(n + 1).getUTCDate() === 1
            el.classList.toggle("is-off", off)
            el.classList.toggle("is-today", n === this.today)
            el.classList.toggle("is-in", inside)
            el.classList.toggle("is-start", n === a)
            el.classList.toggle("is-end", n === b)
            el.classList.toggle("is-row-start", col === 0 || date(n).getUTCDate() === 1)
            el.classList.toggle("is-row-end", col === 6 || lastOfMonth)
            el.setAttribute("aria-disabled", String(off))
            el.setAttribute("aria-pressed", String(inside))
            el.tabIndex = n === this.focus ? 0 : -1
          }
          const summary = this.panel.querySelector(".dp-summary")
          const [key,back] = (this.key || "").split("~")
          const active = this.panel.querySelector(`[data-preset="${key}"]`)
          this.mobile.value = ""
          this.panel.querySelectorAll(".dp-shortcut").forEach((link,i) => {
            const selected = !back && (link === active || (!this.key && !picking && link.dataset.from === String(a) && link.dataset.to === String(b)))
            link.classList.toggle("is-active", selected)
            if (selected) this.mobile.value = String(i)
          })
          const invalid = !this.key && (!this.start.validity.valid || !this.end.validity.valid || a > b)
          this.apply.disabled = picking || invalid
          if (picking) summary.textContent = `${this.label(a,b)}. Select the last day.`
          else if (invalid) summary.textContent = a > b && b !== null ? "The end date must follow the start date." : "Enter two available dates."
          else if (active?.dataset.days) {
            const days = Number(active.dataset.days)
            const end = this.dataEnd - Number(back || 0)*days*DAY
            const start = this.local(end-days*DAY)
            const stop = this.local(end)
            summary.textContent = `Last ${days*24} hours from ${short.format(date(start.day))} ${start.time} to ${short.format(date(stop.day))} ${stop.time}`
          } else summary.textContent = `${this.label(a,b)} (${span(a,b)} calendar ${a===b ? "day":"days"})`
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
            this.key = null
            this.start.value = iso(n)
            this.end.value = ""
            this.anchor = n
            this.hover = n
            this.focus = n
            this.paint()
            this.focusDay()
          } else {
            this.draft(Math.min(this.anchor, n), Math.max(this.anchor, n), null)
            this.focusDay()
          }
        },

        commit() {
          const url = new URL(window.location.href)
          for (const k of ["range","from","to"]) url.searchParams.delete(k)
          const choice = new URLSearchParams(this.key ? {range:this.key} : {from:iso(this.from),to:iso(this.to)})
          choice.forEach((value,key) => url.searchParams.set(key,value))
          try { sessionStorage.setItem("geared:range", choice.toString()) } catch (_) {}
          this.close()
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
          if (e.target === this.panel || e.target.closest("[data-cancel]")) return this.close()
          if (e.target.closest("[data-apply]")) return this.commit()
          const link = e.target.closest("[data-preset]")
          if (link) {
            e.preventDefault()
            return this.preset(link)
          }
          const nav = e.target.closest("[data-nav]")
          if (nav) {
            const dir = Number(nav.dataset.nav)
            const view = addMonths(this.view,dir)
            const first = monthStart(...view)
            const end = monthStart(...addMonths(view,this.wide.matches ? 2 : 1))-1
            this.view = view
            this.focus = this.clamp(dir < 0 ? first : end)
            this.render()
            const button = this.panel.querySelector(`[data-nav="${dir}"]`)
            if (button.disabled) this.focusDay()
            else button.focus()
            return
          }
          const shortcut = e.target.closest(".dp-shortcut")
          if (shortcut && !shortcut.disabled) {
            this.draft(Number(shortcut.dataset.from), Number(shortcut.dataset.to), null)
            return
          }
          const day = e.target.closest(".dp-day")
          if (day) this.pick(Number(day.dataset.day))
        },

        onKey(e) {
          if (e.key === "Escape") {
            e.preventDefault()
            e.stopPropagation()
            return this.close()
          }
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

  defp arrow(assigns) do
    ~H"""
    <.link :if={@path} patch={@path} id={@id} class="dp-arrow" aria-label={@label} title={@label}>
      <.icon name={@icon} class="size-4" />
    </.link>
    <button :if={!@path} type="button" id={@id} class="dp-arrow" disabled aria-label={@label}>
      <.icon name={@icon} class="size-4" />
    </button>
    """
  end
end
