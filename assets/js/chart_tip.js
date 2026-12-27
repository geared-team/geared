// One floating panel for all charts. Keep the SVG titles as the no-script fallback.
const panel = document.createElement("div")
panel.id = "chart-tip"
panel.className = "chart-tip"
panel.setAttribute("role", "tooltip")
panel.hidden = true

const voice = document.createElement("div")
voice.className = "sr-only"
voice.setAttribute("aria-live", "polite")
let active, closeTimer

function cancelLeave() {
  clearTimeout(closeTimer)
  closeTimer = null
}

function hide() {
  cancelLeave()
  if (!active) return
  active.removeAttribute("data-tip-on")
  if (active.getAttribute("aria-describedby") === panel.id) active.removeAttribute("aria-describedby")
  active = null
  panel.hidden = true
  voice.textContent = ""
}

function leave() {
  if (closeTimer) return
  closeTimer = setTimeout(hide, 160)
}

panel.addEventListener("pointerenter", cancelLeave)
panel.addEventListener("pointerleave", leave)
document.addEventListener("pointerdown", e => {
  if (!active?.contains(e.target) && !panel.contains(e.target)) hide()
}, true)
document.addEventListener("keydown", e => {
  if (active && e.key === "Escape") {
    e.preventDefault()
    hide()
  }
}, true)
window.addEventListener("scroll", e => {
  if (!active || e.target === panel) return
  if (e.target === active.closest(".chart-plot") && document.activeElement.contains(active)) return
  hide()
}, true)
window.addEventListener("resize", hide)

function cell(text, className) {
  const el = document.createElement("div")
  el.textContent = text
  el.className = className
  return el
}

function show(mark, x, y, mode) {
  cancelLeave()
  if (mark === active) return
  hide()
  active = mark
  mark.dispatchEvent(new CustomEvent("chart:inspect", {bubbles: true, detail: mode}))
  mark.setAttribute("data-tip-on", "")
  if (!panel.isConnected) document.body.append(panel, voice)
  const [title, ...lines] = mark.dataset.tip.trim().split(/\n| · /)
  panel.replaceChildren(cell(title, "chart-tip-head"))
  for (const line of lines) {
    const split = line.lastIndexOf(": ")
    if (split < 1) {
      panel.append(cell(line, "chart-tip-line"))
    } else {
      const row = cell("", "chart-tip-row")
      row.append(cell(line.slice(0, split), "chart-tip-label"), cell(line.slice(split + 2), "chart-tip-value"))
      panel.append(row)
    }
  }
  if (mode === "touch" && mark.closest("a[href]")) panel.append(cell("Tap again to open", "chart-tip-hint"))
  panel.hidden = false
  panel.scrollTop = 0
  const {width, height} = panel.getBoundingClientRect()
  const gap = mode === "touch" ? 28 : 12
  const above = y >= height + gap + 8
  const top = above ? y - height - gap : y + gap
  const left = x - width / 2
  panel.style.left = Math.max(8, Math.min(left, innerWidth - width - 8)) + "px"
  panel.style.top = Math.max(8, Math.min(top, innerHeight - height - 8)) + "px"
  if (!mark.hasAttribute("aria-describedby")) mark.setAttribute("aria-describedby", panel.id)
  if (mode === "keyboard" && !mark.matches(":focus")) voice.textContent = mark.dataset.tip.replaceAll("\n", ", ")
}

function center(el) {
  const r = el.getBoundingClientRect()
  return [r.left + r.width / 2, r.top + r.height / 2]
}

function prepare(root) {
  for (const title of root.querySelectorAll("svg title")) {
    const mark = title.parentElement
    mark.dataset.tip = title.textContent.trim()
    title.remove()
  }
}

function expand(root, trigger) {
  hide()
  const siblings = []
  for (let el = root; el !== document.body; el = el.parentElement) {
    for (const sibling of el.parentElement.children) {
      if (sibling !== el && !sibling.inert && sibling !== panel && sibling !== voice) {
        sibling.inert = true
        siblings.push(sibling)
      }
    }
  }
  const close = root.querySelector(".chart-toolbar button")
  const escape = e => {
    if (e.key === "Escape" && !e.defaultPrevented) collapse()
  }
  function collapse() {
    hide()
    root.classList.remove("chart-expanded")
    for (const el of siblings) el.inert = false
    close.removeEventListener("click", collapse)
    window.removeEventListener("keydown", escape)
    window.removeEventListener("phx:page-loading-start", collapse)
    trigger?.focus({preventScroll: true})
  }
  root.classList.add("chart-expanded")
  const focus = root.hasAttribute("tabindex") ? root : close
  focus.focus({preventScroll: true})
  close.addEventListener("click", collapse)
  window.addEventListener("keydown", escape)
  window.addEventListener("phx:page-loading-start", collapse)
  return collapse
}

function targetAt(root, e) {
  const under = document.elementFromPoint(e.clientX, e.clientY)
  if (!under || !root.contains(under)) return null
  let target = under.closest("[data-tip]")
  if (root.id === "chart-visual" || !under.closest("svg") || under.closest("a[href]")) return target
  const touch = e.pointerType !== "mouse"
  if (target && (!touch || target.matches("circle"))) return target
  // The original chart/table switch also accepts near misses on small marks.
  let best = touch ? 16 : 40
  for (const t of under.closest("svg").querySelectorAll(target ? "circle[data-tip]" : "[data-tip]")) {
    const r = t.getBoundingClientRect()
    const d = Math.hypot(Math.max(r.left - e.clientX, 0, e.clientX - r.right), Math.max(r.top - e.clientY, 0, e.clientY - r.bottom))
    if (d < best) [best, target] = [d, t]
  }
  return target
}

function step(root, e) {
  const direction = {ArrowRight: 1, ArrowDown: 1, ArrowLeft: -1, ArrowUp: -1}[e.key]
  if (!direction || e.target !== root) return
  const marks = [...root.querySelectorAll("[data-step][data-tip]")]
    .map(el => [el, center(el)])
    .sort((a, b) => a[1][0] - b[1][0] || a[1][1] - b[1][1])
  if (!marks.length) return
  e.preventDefault()
  const i = marks.findIndex(([mark]) => mark === active)
  const last = marks.length - 1
  const next = i < 0 ? (direction > 0 ? 0 : last) : Math.max(0, Math.min(last, i + direction))
  const [mark, point] = marks[next]
  const plot = mark.closest(".chart-plot")
  if (plot) {
    const {left, right} = plot.getBoundingClientRect()
    if (point[0] < left || point[0] > right) plot.scrollLeft += point[0] - (left + right) / 2
  }
  show(mark, ...center(mark), "keyboard")
}

export default {
  mounted() {
    const root = this.el
    const seen = new Set()
    let view
    const track = action => {
      if (!root.closest("main[data-chart-events]")) return
      const current = root.closest("[data-chart-view]")?.dataset.chartView
      if (current !== view) {
        seen.clear()
        view = current
      }
      if (seen.has(action)) return
      seen.add(action)
      this.pushEvent("chart_use", {action, chart: root.id.replace(/-chart$/, "")}, () => {})
    }
    this.resize = new ResizeObserver(entries => {
      for (const {target} of entries) target.toggleAttribute("data-scroll", target.scrollWidth > target.clientWidth + 1)
    })
    this.updated()
    root.addEventListener("chart:expand", e => {
      if (e.target === root) {
        this.collapse = expand(root, e.detail.dispatcher)
        track("expand")
      }
    })
    const listen = (name, fn) => root.addEventListener(name, e => {
      if (e.target.closest('[phx-hook="ChartTip"]') === root) fn(e)
    }, true)
    listen("chart:show-table", () => track("show_table"))
    listen("chart:show-chart", () => track("show_chart"))
    listen("chart:inspect", e => track("inspect_" + e.detail))
    let preview
    listen("pointerdown", e => {
      preview = null
      if (e.pointerType === "mouse") return
      const mark = targetAt(root, e)
      if (mark && mark !== active) {
        preview = mark
        show(mark, e.clientX, e.clientY, "touch")
      }
    })
    listen("click", e => {
      if (e.detail && preview && e.target.closest("a[href]")) {
        e.preventDefault()
        e.stopImmediatePropagation()
      } else if (e.target.closest("a[href]")) {
        track("drill_down")
      }
      preview = null
    })
    listen("pointermove", e => {
      const mark = targetAt(root, e)
      if (mark) show(mark, e.clientX, e.clientY, e.pointerType === "mouse" ? "mouse" : "touch")
      else if (root.contains(active)) leave()
    })
    root.addEventListener("pointerleave", e => {
      if (e.pointerType === "mouse" && root.contains(active)) leave()
    })
    listen("focusin", e => {
      if (e.target.matches("[data-tip]:focus-visible")) show(e.target, ...center(e.target), "keyboard")
    })
    listen("focusout", () => {
      if (root.contains(active)) hide()
    })
    listen("keydown", e => step(e.target.closest("[data-series]") || root, e))
  },
  updated() {
    if (active && (!active.isConnected || this.el.contains(active))) hide()
    prepare(this.el)
    this.resize.disconnect()
    for (const plot of this.el.querySelectorAll(".chart-plot")) {
      if (plot.closest('[phx-hook="ChartTip"]') === this.el) this.resize.observe(plot)
    }
  },
  destroyed() {
    this.resize.disconnect()
    if (this.el.classList.contains("chart-expanded")) this.collapse?.()
    if (active && (!active.isConnected || this.el.contains(active))) hide()
  }
}
