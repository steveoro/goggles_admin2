import { Controller } from '@hotwired/stimulus'

/**
 * = check-all - StimulusJS controller =
 *
 * A "select all" checkbox for row checkboxes bound to a form through their `form` attribute (e.g. the data health
 * findings grid, whose rows live outside the bulk form). Toggling it checks / unchecks every
 * `input[type=checkbox][form=<form id>]` of the page; it shows the indeterminate state when only some rows are checked.
 *
 * == Values
 * - form: String, the DOM id of the form the row checkboxes are bound to
 *
 * == Actions
 * - toggle (on change of the "select all" checkbox)
 * - sync (on any change in the document: a row checked by hand)
 */
export default class extends Controller {
  static values = { form: String }

  connect() {
    this.sync()
  }

  get rows() {
    return Array.from(document.querySelectorAll(`input[type="checkbox"][form="${this.formValue}"]`))
      .filter((box) => box !== this.element)
  }

  toggle() {
    this.rows.forEach((box) => { box.checked = this.element.checked })
  }

  sync() {
    const rows = this.rows
    const checked = rows.filter((box) => box.checked).length
    this.element.checked = rows.length > 0 && checked === rows.length
    this.element.indeterminate = checked > 0 && checked < rows.length
  }
}
