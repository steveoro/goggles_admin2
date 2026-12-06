import { Controller } from '@hotwired/stimulus'

// Row and status badge classes per candidate status, as rendered by data_fix/_result_program_card
// ('merge' = delete with lap merge); the badge texts are the *LabelValue of the same status.
const ROW_STATUS_CLASSES = {
  correct: ['bg-primary-subtle', 'text-primary-emphasis'],
  merge: ['bg-info-subtle', 'text-info-emphasis'],
  delete: ['bg-danger-subtle', 'text-danger-emphasis'],
  keep: ['bg-body-tertiary', 'text-body-secondary']
}
const ROW_CLASSES = Object.values(ROW_STATUS_CLASSES).flat()
const BADGE_CLASSES = {
  correct: 'badge text-bg-primary',
  merge: 'badge text-bg-light text-info',
  delete: 'badge text-bg-light text-danger',
  keep: 'badge text-bg-secondary'
}

export default class extends Controller {
  static targets = [
    'candidate', 'merge', 'selectedCount', 'correctCount', 'deleteCount', 'keepCount',
    'mergeCount', 'mergeCountWrapper', 'toolbar'
  ]

  static values = {
    updateUrl: String,
    mergeUrl: String,
    bulkUrl: String,
    filePath: String,
    kind: String,
    confirmation: String,
    mergedLabel: String,
    correctLabel: String,
    deleteLabel: String,
    keepLabel: String,
    updateFailedMessage: String,
    correctionEnabled: Boolean,
    purgeEnabled: Boolean
  }

  connect () {
    this.csrfToken = document.querySelector('meta[name="csrf-token"]')?.getAttribute('content') || ''
    this.busy = false
    this.rowCache = new WeakMap()
    this.bulkButtonNodes = null
    this.totalCountNodeList = null
    this.candidateTargets.forEach((control) => { control.dataset.previousValue = control.value })
  }

  disconnect () {
    this.rowCache = new WeakMap()
    this.bulkButtonNodes = null
    this.totalCountNodeList = null
  }

  confirmCommit (event) {
    const deleteCount = this.candidateTargets.filter((control) => control.value === 'delete').length
    if (!this.purgeEnabledValue || deleteCount === 0) return

    const message = this.confirmationValue.replace('%{count}', deleteCount)
    if (!window.confirm(message)) event.preventDefault()
  }

  async choose (event) {
    event.preventDefault()
    const control = event.currentTarget
    await this.requestSelection({
      url: this.updateUrlValue,
      body: {
        file_path: this.filePathValue,
        candidate_id: control.dataset.candidateId,
        candidate_action: control.value
      },
      control,
      previousValue: control.dataset.previousValue
    })
  }

  async toggleMerge (event) {
    event.preventDefault()
    const checkbox = event.currentTarget
    await this.requestSelection({
      url: this.mergeUrlValue,
      body: {
        file_path: this.filePathValue,
        candidate_id: checkbox.dataset.candidateId,
        merge: checkbox.checked ? '1' : '0'
      },
      control: checkbox,
      isMerge: true,
      previousChecked: !checkbox.checked
    })
  }

  async bulk (event) {
    event.preventDefault()
    if (this.busy) return

    const button = event.currentTarget
    await this.requestSelection({
      url: this.bulkUrlValue,
      body: { file_path: this.filePathValue, operation: button.dataset.operation },
      bulk: true
    })
  }

  async requestSelection ({ url, body, control, isMerge = false, bulk = false, previousValue = null, previousChecked = null }) {
    if (this.busy) return

    this.busy = true
    if (control) control.disabled = true
    this.setBulkButtonsDisabled(true)

    try {
      const formData = new FormData()
      Object.entries(body).forEach(([key, value]) => formData.append(key, value))
      // (the stored-relay section of Step 5 is a second instance of this controller: its endpoints take kind=relay)
      if (this.kindValue) formData.append('kind', this.kindValue)
      const response = await fetch(url, {
        method: 'POST',
        headers: { Accept: 'application/json', 'X-CSRF-Token': this.csrfToken },
        credentials: 'same-origin',
        body: formData
      })
      const data = await response.json()
      if (!response.ok || !data.success) throw new Error(data.error || 'Selection update failed')

      if (bulk) this.applyBulkChanges(data.changes || {})
      if (control && !isMerge && data.action) control.dataset.previousValue = data.action
      if (control && isMerge) {
        const actionControl = this.actionControlFor(checkboxCandidateId(control))
        this.updateCandidateRow(actionControl || control, actionControl?.value || 'delete', data.merge)
      } else if (control) {
        this.updateCandidateRow(control, data.action, data.merge)
      }
      this.updateCounts(data)
    } catch (error) {
      window.alert(this.updateFailedMessageValue || error.message)
      if (control && isMerge && previousChecked !== null) control.checked = previousChecked
      if (control && !isMerge && previousValue) control.value = previousValue
    } finally {
      if (control) control.disabled = false
      this.setBulkButtonsDisabled(false)
      this.busy = false
    }
  }

  applyBulkChanges (changes) {
    window.requestAnimationFrame(() => {
      Object.entries(changes).forEach(([candidateId, state]) => {
        const control = this.candidateTargets.find((node) => node.dataset.candidateId === candidateId.toString())
        if (control) this.updateCandidateRow(control, state.action, state.merge)
      })
    })
  }

  updateCandidateRow (control, action, merge = false) {
    if (!control) return
    control.value = action
    const { row, rows, status, merge: mergeCheckbox, mergeTarget } = this.rowStateFor(control)
    if (!row) return

    const statusKey = this.statusKeyFor(action, merge)
    rows.forEach((node) => {
      ROW_CLASSES.forEach((klass) => node.classList.remove(klass))
      node.classList.add(...ROW_STATUS_CLASSES[statusKey])
    })

    if (mergeCheckbox) {
      mergeCheckbox.disabled = action !== 'delete'
      mergeCheckbox.checked = action === 'delete' && merge === true
    }
    if (mergeTarget) mergeTarget.style.display = action === 'keep' ? 'none' : ''

    if (status) {
      status.textContent = this.statusLabelFor(statusKey)
      status.className = BADGE_CLASSES[statusKey]
      status.dataset.dataFixOverwriteStatus = statusKey
    }
  }

  statusKeyFor (action, merge) {
    if (action === 'delete') return merge === true ? 'merge' : 'delete'
    return action === 'correct' ? 'correct' : 'keep'
  }

  statusLabelFor (statusKey) {
    return {
      correct: this.correctLabelValue,
      merge: this.mergedLabelValue,
      delete: this.deleteLabelValue,
      keep: this.keepLabelValue
    }[statusKey]
  }

  rowStateFor (control) {
    let state = this.rowCache.get(control)
    if (state) return state

    const row = control.closest('tr')
    const candidateId = control.dataset.candidateId
    state = {
      row,
      // (the candidate row plus its merge-target line, which share the candidate id and the row classes)
      rows: candidateId ? this.ownNodes(`tr[data-candidate-id="${candidateId}"]`) : [row].filter(Boolean),
      status: row?.querySelector('[data-data-fix-overwrite-status]') || null,
      merge: row?.querySelector('input[data-data-fix-overwrite-target="merge"]') || null,
      mergeTarget: row?.querySelector('[data-data-fix-overwrite-target="mergeTarget"]') || null
    }
    this.rowCache.set(control, state)
    return state
  }

  actionControlFor (candidateId) {
    return this.candidateTargets.find((node) => node.dataset.candidateId === candidateId?.toString())
  }

  updateCounts (data) {
    this.selectedCountTargets.forEach((target) => { target.textContent = data.selected_count })
    this.correctCountTargets.forEach((target) => { target.textContent = data.correct_count })
    this.deleteCountTargets.forEach((target) => { target.textContent = data.delete_count })
    this.keepCountTargets.forEach((target) => { target.textContent = data.keep_count })
    this.totalCountNodes.forEach((target) => { target.textContent = data.total_count })
    this.mergeCountWrapperTargets.forEach((target) => {
      target.style.display = data.merge_count > 0 ? '' : 'none'
      target.textContent = target.textContent.replace(/\d+/, data.merge_count)
    })
  }

  setBulkButtonsDisabled (disabled) {
    this.bulkButtons.forEach((button) => { button.disabled = disabled })
  }

  // The nodes matching +selector+ inside this controller's element but not inside a nested instance of it
  // (the page controller and the stored-relay section use the same node markup and candidate ids).
  ownNodes (selector) {
    return Array.from(this.element.querySelectorAll(selector))
      .filter((node) => node.closest('[data-controller~="data-fix-overwrite"]') === this.element)
  }

  get bulkButtons () {
    if (!this.bulkButtonNodes) this.bulkButtonNodes = this.ownNodes('button[data-operation]')
    return this.bulkButtonNodes
  }

  get totalCountNodes () {
    if (!this.totalCountNodeList) this.totalCountNodeList = this.ownNodes('[data-overwrite-total-count]')
    return this.totalCountNodeList
  }
}

function checkboxCandidateId (control) {
  return control.dataset.candidateId
}
