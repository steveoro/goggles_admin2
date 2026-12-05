import { Controller } from '@hotwired/stimulus'

/**
 * = expand-row - StimulusJS controller =
 *
 * Turns a `<details>` inside a table cell into an expandable table row: when the details opens, its panel is moved into
 * a new full-width row right below the row of the cell (one `<td colspan>` spanning every column), so a wide content
 * (e.g. the side-by-side badge comparison of a data health finding) is not squeezed into one column; closing the
 * details hides that row. Without JS the panel simply opens inside the cell.
 * A lazy Turbo frame in the panel loads when the row first shows it.
 *
 * == Targets
 * - panel: the content to show below the row
 *
 * == Actions
 * - toggle (on the toggle event of the details)
 */
export default class extends Controller {
  static targets = ['panel']

  connect() {
    this.panel = this.hasPanelTarget ? this.panelTarget : null
    if (this.element.open) this.toggle()
  }

  disconnect() {
    this.detailRow?.remove()
    this.detailRow = null
  }

  toggle() {
    const row = this.element.closest('tr')
    if (!row || !this.panel) return

    if (!this.detailRow) {
      this.detailRow = document.createElement('tr')
      this.detailRow.className = 'expand-row-detail'
      const cell = document.createElement('td')
      cell.colSpan = row.cells.length
      cell.className = 'bg-body-tertiary px-3'
      cell.appendChild(this.panel)
      this.detailRow.appendChild(cell)
      row.after(this.detailRow)
    }
    this.detailRow.hidden = !this.element.open
  }
}
