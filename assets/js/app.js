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
import {hooks as colocatedHooks} from "phoenix-colocated/hris"
import topbar from "../vendor/topbar"

const csrfToken = document.querySelector("meta[name='csrf-token']").getAttribute("content")
const liveSocket = new LiveSocket("/live", Socket, {
  longPollFallbackMs: 2500,
  params: {_csrf_token: csrfToken},
  hooks: {...colocatedHooks},
})

// Show progress bar on live navigation and form submits
topbar.config({barColors: {0: "#29d"}, shadowColor: "rgba(0, 0, 0, .3)"})
window.addEventListener("phx:page-loading-start", _info => topbar.show(300))
window.addEventListener("phx:page-loading-stop", _info => topbar.hide())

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


// PWA (Sprint 6, FR-08): daftarkan service worker (cache shell statis
// saja, lihat priv/static/pwa/sw.js) dan tangani prompt pasang.
// Check-in offline tidak didukung (OI-12) — SW tidak mengantre kiriman.
if ("serviceWorker" in navigator) {
  window.addEventListener("load", () => {
    navigator.serviceWorker.register("/sw.js", {scope: "/"}).catch(() => {})
  })
}

let deferredInstallPrompt = null
window.addEventListener("beforeinstallprompt", (event) => {
  event.preventDefault()
  deferredInstallPrompt = event
  const button = document.getElementById("pwa-install-btn")
  if (button) button.hidden = false
})
document.addEventListener("click", async (event) => {
  if (event.target.id !== "pwa-install-btn" || !deferredInstallPrompt) return
  deferredInstallPrompt.prompt()
  await deferredInstallPrompt.userChoice
  deferredInstallPrompt = null
  event.target.hidden = true
})
window.addEventListener("appinstalled", () => {
  deferredInstallPrompt = null
  const button = document.getElementById("pwa-install-btn")
  if (button) button.hidden = true
})

// Sidebar collapse (desktop): toggle html[data-sidebar], simpan di
// localStorage, sinkronkan aria-expanded/label tombol. CSS yang
// mengatur lebar + label; konten melebar mengikuti flex panel.
const syncSidebarToggle = () => {
  const button = document.getElementById("sidebar-toggle")
  if (!button) return
  const collapsed = document.documentElement.getAttribute("data-sidebar") === "collapsed"
  button.setAttribute("aria-expanded", String(!collapsed))
  button.setAttribute("aria-label", collapsed ? "Lebarkan sidebar" : "Ciutkan sidebar")
}
document.addEventListener("click", (event) => {
  if (!event.target.closest("#sidebar-toggle")) return
  const collapsed = document.documentElement.getAttribute("data-sidebar") === "collapsed"
  const next = collapsed ? "expanded" : "collapsed"
  document.documentElement.setAttribute("data-sidebar", next)
  try { localStorage.setItem("hris:sidebar", next) } catch (_e) {}
  syncSidebarToggle()
})
window.addEventListener("phx:page-loading-stop", syncSidebarToggle)
syncSidebarToggle()
