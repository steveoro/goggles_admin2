import { Controller } from '@hotwired/stimulus'

/**
 * = ISO date controller (IsoDateFieldComponent, 0.20.7)
 *
 * The text field shows and submits ISO values whatever the browser locale: 'YYYY-MM-DD', or 'YYYY-MM-DD HH:MM'
 * (24 h) with the `time` value. The calendar button opens the browser's own picker (a hidden native date /
 * datetime-local input without name), whose value is always ISO.
 *
 * - normalize (change on the text field): zero-pads a year-first date typed with '-', '/' or '.' separators
 *   ('2026-1-5' => '2026-01-05'), accepts 'YYYYMMDD' and, with time, a 'T' or space separator ('2026-12-09T18:30:00Z'
 *   => '2026-12-09 18:30', seconds and zone dropped). Anything else is left as typed: the field pattern then blocks the
 *   submit. Day-first input is never guessed (dd/mm vs mm/dd is the ambiguity this field removes).
 * - open (calendar button): copies a valid text value into the picker and opens it.
 * - pick (change on the picker): writes the picked value into the text field and dispatches a bubbling 'change'.
 *
 * == Values:
 * - time: true for a date + time field
 *
 * == Targets:
 * - text: the submitted text field; picker: the hidden native input
 */
const DATE_RE = /^(\d{4})[-/.](\d{1,2})[-/.](\d{1,2})$/
const COMPACT_RE = /^(\d{4})(\d{2})(\d{2})$/
const DATE_TIME_RE = /^(\d{4})[-/.](\d{1,2})[-/.](\d{1,2})(?:[T ]+(\d{1,2}):(\d{2})(?::\d{2}(?:\.\d+)?)?(?:Z|[+-]\d{2}:?\d{2})?)?$/

const pad = (number) => String(number).padStart(2, '0')

export default class extends Controller {
  static targets = ['text', 'picker']
  static values = { time: { type: Boolean, default: false } }

  normalize () {
    const value = this.textTarget.value.trim()
    const normalized = this.timeValue ? this.normalizeDateTime(value) : this.normalizeDate(value)
    this.textTarget.value = normalized ?? value
  }

  open () {
    if (!this.hasPickerTarget || this.textTarget.disabled) return

    this.normalize()
    const text = this.textTarget.value
    const valid = this.textTarget.checkValidity() && text !== ''
    this.pickerTarget.value = valid ? text.replace(' ', 'T') : ''
    try {
      this.pickerTarget.showPicker()
    } catch (_error) {
      this.pickerTarget.focus()
      this.pickerTarget.click()
    }
  }

  pick () {
    const value = this.pickerTarget.value
    if (!value) return

    this.textTarget.value = this.timeValue ? value.replace('T', ' ').slice(0, 16) : value.slice(0, 10)
    this.textTarget.dispatchEvent(new Event('change', { bubbles: true }))
  }

  // 'YYYY-MM-DD' for a year-first date (or 'YYYYMMDD'), else null.
  normalizeDate (value) {
    const match = value.match(DATE_RE) || value.match(COMPACT_RE)
    return match ? `${match[1]}-${pad(match[2])}-${pad(match[3])}` : null
  }

  // 'YYYY-MM-DD HH:MM' for a year-first date with an optional time (midnight when missing), else null.
  normalizeDateTime (value) {
    const compact = value.match(COMPACT_RE)
    if (compact) return `${compact[1]}-${compact[2]}-${compact[3]} 00:00`

    const match = value.match(DATE_TIME_RE)
    if (!match) return null

    const time = match[4] ? `${pad(match[4])}:${match[5]}` : '00:00'
    return `${match[1]}-${pad(match[2])}-${pad(match[3])} ${time}`
  }
}
