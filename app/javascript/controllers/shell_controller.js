import { Controller } from '@hotwired/stimulus'

const COOKIE = 'sidebar'
const COLLAPSED_CLASS = 'app-shell--collapsed'
const STATUS_REFRESH_MS = 5 * 60 * 1000 // (status frame reload while the page stays open)
const STATUS_PING_DELAY = 1000 // (debounce of the reload on app notifications: one reload per burst)

/**
 * = shell - StimulusJS controller =
 *
 * Bound to the layout's <body> (together with `tooltips`):
 * - toggleSidebar: collapses/expands the sidebar on large screens (icons only), storing the state in the
 *   'sidebar' cookie ('collapsed' / 'expanded') read server-side by ShellHelper#sidebar_collapsed?, so that
 *   the next page renders in the right state with no flash. (Below lg the sidebar is a Bootstrap offcanvas,
 *   opened through data-bs-toggle="offcanvas".)
 * - before a Turbo cache snapshot, closes the offcanvas sidebar so that a restored page never shows it open;
 * - reloads the top bar status frame (turbo-frame#shell-status) every 5 minutes while the page stays open, and
 *   about a second after every "app-notification" document event (app_notifications_channel.js: a DB sync check
 *   stored, a FIN watcher alert or check feedback, Season board pings...), debounced, so that the pills follow a
 *   finished check without a page reload (the 5-minute timer stays the fallback when Solid Cable is missing).
 *
 * == Actions ==
 * - toggleSidebar
 */
export default class extends Controller {
  connect () {
    this.onBeforeCache = this.onBeforeCache.bind(this)
    this.onNotification = this.onNotification.bind(this)
    document.addEventListener('turbo:before-cache', this.onBeforeCache)
    document.addEventListener('app-notification', this.onNotification)
    this.statusTimer = setInterval(() => this.reloadStatus(), STATUS_REFRESH_MS)
  }

  disconnect () {
    document.removeEventListener('turbo:before-cache', this.onBeforeCache)
    document.removeEventListener('app-notification', this.onNotification)
    clearInterval(this.statusTimer)
    clearTimeout(this.statusPing)
  }

  toggleSidebar () {
    const shell = this.element.querySelector('.app-shell')
    if (!shell) return

    const collapsed = shell.classList.toggle(COLLAPSED_CLASS)
    document.cookie = `${COOKIE}=${collapsed ? 'collapsed' : 'expanded'}; path=/; max-age=31536000; SameSite=Lax`
    this.element.querySelectorAll('[aria-controls="app-sidebar"][data-action~="shell#toggleSidebar"]')
      .forEach((button) => button.setAttribute('aria-expanded', collapsed ? 'false' : 'true'))
  }

  onBeforeCache () {
    const sidebar = document.getElementById('app-sidebar')
    if (sidebar) sidebar.classList.remove('show', 'showing', 'hiding')
    document.querySelectorAll('.offcanvas-backdrop').forEach((node) => node.remove())
  }

  reloadStatus () {
    if (document.visibilityState === 'visible') this.reloadStatusFrame()
  }

  // (Also in a hidden tab: the pills are right when the operator comes back.)
  onNotification () {
    clearTimeout(this.statusPing)
    this.statusPing = setTimeout(() => this.reloadStatusFrame(), STATUS_PING_DELAY)
  }

  // Reloads the status frame (nothing without the frame, its src or Turbo's frame element).
  reloadStatusFrame () {
    const frame = document.getElementById('shell-status')
    if (frame && frame.src && typeof frame.reload === 'function') frame.reload()
  }
}
