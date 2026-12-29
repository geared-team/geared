// If you want to use Phoenix channels, run `mix help phx.gen.channel`
// to get started and then uncomment the line below.
// import "./user_socket.js"

// You can include dependencies in two ways.
//
// The simplest option is to put them in assets/vendor and
// import them using relative paths:
//
//     import "../vendor/some-package.js"
//
// Alternatively, you can `npm install some-package --prefix assets` and import
// them using a path starting with the package name:
//
//     import "some-package"
//
// If you have dependencies that try to import CSS, esbuild will generate a separate `app.css` file.
// To load it, simply add a second `<link>` to your `root.html.heex` file.

// Include phoenix_html to handle method=PUT/DELETE in forms and buttons.
import "phoenix_html"
// Establish Phoenix Socket and LiveView configuration.
import {Socket} from "phoenix"
import {LiveSocket} from "phoenix_live_view"
import {hooks as colocatedHooks} from "phoenix-colocated/geared"
import topbar from "../vendor/topbar"
import ChartTip from "./chart_tip"
import MobileTable from "./mobile_tables"

const csrfToken = document.querySelector("meta[name='csrf-token']").getAttribute("content")
const liveSocket = new LiveSocket("/live", Socket, {
  longPollFallbackMs: 2500,
  params: {_csrf_token: csrfToken},
  hooks: {...colocatedHooks, ChartTip, MobileTable},
})

// Show progress bar on live navigation and form submits
topbar.config({barColors: {0: "#29d"}, shadowColor: "rgba(0, 0, 0, .3)"})
window.addEventListener("phx:page-loading-start", _info => topbar.show(300))
window.addEventListener("phx:page-loading-stop", ({detail}) => {
  topbar.hide()
  if (detail?.kind === "element" || !location.hash) return
  const target = document.getElementById(location.hash.slice(1))
  const details = target?.closest("details:not([open])")
  if (details) {
    details.open = true
    target.scrollIntoView()
  }
})

// The date range follows the tab. A range that the person picks in the
// range row stays for the tab: a preset here, the calendar in
// GearedWeb.DatePicker. A link to another page without a range gets it.
// The link keeps its own href, so a later range replaces this one.
const RANGE_KEYS = ["range", "from", "to"]
const carryRange = (e) => {
  const link = e.target.closest?.("a[data-phx-link]")
  if (!link) return
  if (link.closest("#range-row")) {
    if (e.type === "pointerdown") return
    const params = new URL(link.href).searchParams
    const picked = new URLSearchParams()
    for (const key of RANGE_KEYS) if (params.has(key)) picked.set(key, params.get(key))
    try { sessionStorage.setItem("geared:range", picked.toString()) } catch (_) {}
    return
  }
  let saved
  try { saved = sessionStorage.getItem("geared:range") } catch (_) { return }
  // A new href from the server replaces the one that this function set.
  if (link.getAttribute("href") !== link.dataset.carriedHref) link.dataset.ownHref = link.getAttribute("href")
  const url = new URL(link.dataset.ownHref, window.location.origin)
  if (saved && !RANGE_KEYS.some((k) => url.searchParams.has(k))) {
    new URLSearchParams(saved).forEach((v, k) => url.searchParams.set(k, v))
  }
  link.dataset.carriedHref = url.pathname + url.search + url.hash
  link.setAttribute("href", link.dataset.carriedHref)
}
for (const type of ["pointerdown", "click"]) document.addEventListener(type, carryRange, true)
document.addEventListener("keydown", (e) => e.key === "Enter" && carryRange(e), true)

// connect if there are any LiveViews on the page
liveSocket.connect()

// expose liveSocket on window for web console debug logs and latency simulation:
// >> liveSocket.enableDebug()
// >> liveSocket.enableLatencySim(1000)  // enabled for duration of browser session
// >> liveSocket.disableLatencySim()
window.liveSocket = liveSocket

// The lines below enable quality of life phoenix_live_reload
// development features:
//
//     1. stream server logs to the browser console
//     2. click on elements to jump to their definitions in your code editor
//
if (process.env.NODE_ENV === "development") {
  window.addEventListener("phx:live_reload:attached", ({detail: reloader}) => {
    // Enable server log streaming to client.
    // Disable with reloader.disableServerLogs()
    reloader.enableServerLogs()

    // Open configured PLUG_EDITOR at file:line of the clicked element's HEEx component
    //
    //   * click with "c" key pressed to open at caller location
    //   * click with "d" key pressed to open at function component definition location
    let keyDown
    window.addEventListener("keydown", e => keyDown = e.key)
    window.addEventListener("keyup", _e => keyDown = null)
    window.addEventListener("click", e => {
      if(keyDown === "c"){
        e.preventDefault()
        e.stopImmediatePropagation()
        reloader.openEditorAtCaller(e.target)
      } else if(keyDown === "d"){
        e.preventDefault()
        e.stopImmediatePropagation()
        reloader.openEditorAtDef(e.target)
      }
    }, true)

    window.liveReloader = reloader
  })
}


document.addEventListener("keydown", (event) => {
  if (event.key !== "Escape" || event.defaultPrevented || event.repeat) return
  const back = document.getElementById("chart-back")
  if (!back || document.querySelector('dialog[open], [aria-haspopup="dialog"][aria-expanded="true"], #nav-menu-button[aria-expanded="true"]')) return
  if (!event.target.closest("input, textarea, select, [contenteditable]")) back.click()
})
