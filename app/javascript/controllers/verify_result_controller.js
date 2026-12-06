import { Controller } from "@hotwired/stimulus"
import { Collapse } from "bootstrap"

/**
 * Verify Result Controller
 * Handles Phase 5 duplicate detection with 4-tier classification:
 *   - perfect_matches:  auto-fixed on verify click (same event + timing + team)
 *   - partial_matches:  "Fix with this" buttons (same event + team, different timing)
 *   - team_mismatches:  informational with red background (same event, different team)
 *   - other_events:     informational (different events in same meeting)
 *
 * Usage:
 *   <div data-controller="verify-result">
 *     <button data-action="click->verify-result#verify"
 *             data-verify-result-import-key-param="..."
 *             data-verify-result-result-type-param="individual"
 *             data-verify-result-target-panel-param="#result-0-1-verify">
 *       Verify
 *     </button>
 *   </div>
 */
export default class extends Controller {
  connect() {
    this.csrfToken = document.querySelector('meta[name="csrf-token"]')?.getAttribute('content') || ''
    this._handleFixClick = this._onFixClick.bind(this)
    this.element.addEventListener('click', this._handleFixClick)
  }

  disconnect() {
    this.element.removeEventListener('click', this._handleFixClick)
  }

  // --- Actions ---

  verify(event) {
    event.preventDefault()
    const btn = event.currentTarget
    const importKey = btn.dataset.verifyResultImportKeyParam
    const resultType = btn.dataset.verifyResultResultTypeParam || 'individual'
    const targetSelector = btn.dataset.verifyResultTargetPanelParam
    const filePath = btn.dataset.verifyResultFilePathParam || ''
    const panel = document.querySelector(targetSelector)
    if (!panel) return

    // (through Bootstrap, so that the panel triggers stay in sync)
    Collapse.getOrCreateInstance(panel, { toggle: false }).show()

    const self = this
    const url = '/data_fix/verify_result?import_key=' + encodeURIComponent(importKey) + '&result_type=' + encodeURIComponent(resultType) + '&file_path=' + encodeURIComponent(filePath)
    fetch(url, {
      method: 'GET',
      headers: {
        'Accept': 'application/json'
      }
    })
    .then(function(response) {
      return response.json()
    })
    .then(function(data) {
      const container = panel.querySelector('td > div') || panel.querySelector('div')
      if (container) container.innerHTML = self._renderVerifyPanel(data, importKey, resultType, filePath)
    })
    .catch(function(xhr) {
      const msg = 'Verification failed'
      const container = panel.querySelector('td > div') || panel.querySelector('div')
      if (container) {
        container.innerHTML = '<div class="text-danger"><i class="fa fa-exclamation-triangle"></i> ' + msg + '</div>'
      }
    })
  }

  // --- Delegated handler for dynamically-rendered "Fix with this" buttons ---

  _onFixClick(event) {
    const btn = event.target.closest('.fix-with-this-btn')
    if (!btn) return

    event.preventDefault()
    event.stopPropagation()

    const importKey = btn.dataset.importKey
    const existingId = btn.dataset.existingId
    const resultType = btn.dataset.resultType || 'individual'
    const mode = btn.dataset.mode || 'overwrite' // (echoed back by the server, no longer changes what is copied)

    // (the mode no longer changes what is copied: only the ids of the stored row, never rank, flags or points)
    const modeLabel = resultType === 'relay'
      ? 'Link this staged relay to the stored relay ID: ' + existingId + '? Only the relay id is copied from the stored row.'
      : 'Link this staged result to the stored result ID: ' + existingId + '? Only the ids (program, swimmer, team, badge and result) ' +
        'are copied from the stored row; rank, flags and points are not.'

    if (!confirm(modeLabel)) return

    btn.disabled = true
    btn.innerHTML = '<i class="fa fa-spinner fa-spin"></i> Fixing...'

    const formData = new FormData()
    formData.append('import_key', importKey)
    formData.append('existing_id', existingId)
    formData.append('result_type', resultType)
    formData.append('file_path', decodeURIComponent(btn.dataset.filePath || ''))
    formData.append('mode', mode)

    fetch('/data_fix/confirm_result_duplicate', {
      method: 'PATCH',
      headers: {
        'X-CSRF-Token': this.csrfToken
      },
      body: formData
    })
    .then(function(response) {
      return response.json()
    })
    .then(function(data) {
      // (a refusal answers { error: ... }: the stored row was not linked)
      if (data && data.error) throw new Error(data.error)
      const row = btn.closest('tr') || btn.closest('div')
      if (row) {
        row.innerHTML =
          '<td colspan="6"><div class="text-success"><i class="fa fa-check-circle"></i> ' +
          'Linked to the stored row (ID: ' + existingId + '). Refreshing...</div></td>'
      }
      setTimeout(function() { window.location.reload() }, 800)
    })
    .catch(function(error) {
      const msg = (error && error.message && error.message !== 'Failed to fetch') ? error.message : 'Failed to fix'
      btn.disabled = false
      btn.innerHTML = '<i class="fa fa-wrench"></i> Fix with this'
      alert('Error: ' + msg)
    })
  }

  // --- Private: render verification panel HTML (4-tier) ---

  _renderVerifyPanel(data, importKey, resultType, filePath) {
    let html = ''

    // --- MERGE TARGET GUARD ---
    if (data.merge_target) {
      html += '<div class="alert alert-warning mb-2">'
      html += '<i class="fa fa-exclamation-triangle"></i> <strong>Merge target:</strong> '
      html += this._escapeHtml(data.merge_message || 'This result is assigned to a merge.')
      html += '</div>'
    }

    // --- TIER 0: Auto-fixed (perfect match applied by backend) ---
    if (data.auto_fixed) {
      const pm = (data.perfect_matches && data.perfect_matches[0]) || {}
      html += '<div class="alert alert-success mb-2">'
      html += '<i class="fa fa-check-circle"></i> <strong>Auto-fixed:</strong> '
      html += 'matched existing result <strong>ID ' + data.auto_fixed_id + '</strong>'
      if (pm.timing) html += ' (' + pm.timing + ', ' + (pm.team_name || 'N/A') + ')'
      html += '<br><small>Refreshing in 3 seconds...</small>'
      html += '</div>'
      setTimeout(function() { window.location.reload() }, 3000)
      // Still show other tiers below for reference
    }

    // --- TIER 1: Perfect matches (already auto-fixed if exactly 1; show info if >1) ---
    if (!data.auto_fixed && !data.merge_target && data.perfect_matches && data.perfect_matches.length > 1) {
      html += '<div class="alert alert-danger mb-2">'
      html += '<i class="fa fa-ban"></i> <strong>' + data.perfect_matches.length +
              ' perfect matches found!</strong> This indicates DB duplicates — manual cleanup required.'
      html += '</div>'
      html += this._renderMatchTable(data.perfect_matches, importKey, resultType, 'disabled', filePath)
    }

    // --- TIER 2: Partial matches (same event + team, different timing) ---
    if (data.partial_matches && data.partial_matches.length > 0) {
      const multiplePartials = data.partial_matches.length > 1
      if (multiplePartials) {
        html += '<div class="alert alert-danger mb-2">'
        html += '<i class="fa fa-ban"></i> <strong>' + data.partial_matches.length +
                ' existing results found for same event + team!</strong><br>' +
                'This indicates DB duplicates — manual cleanup required (use rake tasks to merge/fix).'
        html += '</div>'
      } else {
        html += '<div class="mb-2"><strong class="text-warning">' +
                '<i class="fa fa-exclamation-triangle"></i> Partial match found ' +
                '(same event &amp; team, different timing):</strong></div>'
      }

      // Import row: "Fix with this" links the staged row to the stored one (ids only)
      if (!multiplePartials && !data.auto_fixed && !data.merge_target) {
        html += '<table class="table table-sm table-bordered mb-1"><tbody>'
        html += '<tr class="table-info"><td><strong>Import row</strong> (this timing)</td>'
        html += '<td class="text-end">'
        html += '<button class="btn btn-sm btn-outline-primary fix-with-this-btn" ' +
                'data-import-key="' + importKey + '" data-file-path="' + encodeURIComponent(filePath || '') + '" ' +
                'data-existing-id="' + data.partial_matches[0].id + '" ' +
                'data-result-type="' + resultType + '" data-mode="keep_timing">' +
                '<i class="fa fa-wrench"></i> Fix with this</button>'
        html += ' <small class="text-body-secondary ms-1">→ link to the stored row (ids only)</small>'
        html += '</td></tr></tbody></table>'
      }

      // Existing rows
      html += this._renderMatchTable(
        data.partial_matches, importKey, resultType,
        (data.merge_target || multiplePartials) ? 'disabled' : 'overwrite', filePath
      )
    }


    // --- CATEGORY CORRECTIONS: same event/team, different category — reconciliation-owned, no manual buttons ---
    const correctionRows = (data.category_corrections || []).concat(data.category_timing_corrections || [])
    if (correctionRows.length > 0) {
      html += '<div class="alert alert-info mb-2">'
      html += '<i class="fa fa-exchange-alt"></i> <strong>' + correctionRows.length +
              ' category correction match(es):</strong> same swimmer, team, event and timing identity in another category. '
      html += 'Use authoritative overwrite reconciliation; manual duplicate fixing is disabled for these rows.'
      html += '</div>'
      html += '<table class="table table-sm table-bordered mb-2">' +
              '<thead><tr><th>ID</th><th>Cat.</th><th>Rank</th><th>Timing</th><th>Team (ID)</th><th>Note</th></tr></thead><tbody>'
      correctionRows.forEach(function(row) {
        html += '<tr><td>' + row.id + '</td><td>' + (row.category || 'N/A') + '</td>'
        html += '<td>' + (row.disqualified ? 'DSQ' : row.rank) + '</td><td>' + row.timing + '</td>'
        html += '<td>' + (row.team_name || 'N/A') + ' (ID: ' + row.team_id + ')</td>'
        html += '<td><span class="badge text-bg-info">CATEGORY CORRECTION</span></td></tr>'
      })
      html += '</tbody></table>'
    }

    // --- TIER 3: Team mismatches (same event, different team) — bg-light-red, no buttons ---
    if (data.team_mismatches && data.team_mismatches.length > 0) {
      html += '<div class="mb-2"><strong class="text-danger">' +
              '<i class="fa fa-exclamation-triangle"></i> ' + data.team_mismatches.length +
              ' result(s) with different team (same event):</strong></div>'
      html += '<table class="table table-sm table-bordered mb-2">' +
              '<thead><tr><th>ID</th><th>Rank</th><th>Timing</th><th>Team (ID)</th><th>Note</th></tr></thead><tbody>'

      data.team_mismatches.forEach(function(tm) {
        html += '<tr class="bg-light-red"><td>' + tm.id + '</td>'
        html += '<td>' + (tm.disqualified ? 'DSQ' : tm.rank) + '</td>'
        html += '<td>' + tm.timing + '</td>'
        html += '<td>' + (tm.team_name || 'N/A') + ' (ID: ' + tm.team_id + ')</td>'
        html += '<td><span class="badge text-bg-danger">TEAM MISMATCH</span></td></tr>'
      })
      html += '</tbody></table>'
    }

    // --- TIER 4: Other events (informational) ---
    if (data.other_events && data.other_events.length > 0) {
      html += '<div class="mb-2"><strong class="text-info"><i class="fa fa-info-circle"></i> ' +
              data.other_events.length + ' other result(s) for this swimmer in same meeting:</strong></div>'
      html += '<table class="table table-sm table-bordered mb-2">' +
              '<thead><tr><th>ID</th><th>Event</th><th>Cat.</th><th>Rank</th><th>Timing</th><th>Team (ID)</th></tr></thead><tbody>'

      data.other_events.forEach(function(oe) {
        const teamCls = oe.team_mismatch ? 'text-danger fw-bold' : ''
        html += '<tr><td>' + oe.id + '</td>'
        html += '<td>' + (oe.event || 'N/A') + '</td>'
        html += '<td>' + (oe.category || 'N/A') + '</td>'
        html += '<td>' + (oe.disqualified ? 'DSQ' : oe.rank) + '</td>'
        html += '<td>' + oe.timing + '</td>'
        html += '<td class="' + teamCls + '">' + (oe.team_name || 'N/A') + ' (ID: ' + oe.team_id + ')'
        if (oe.team_mismatch) html += ' <span class="badge text-bg-danger">TEAM MISMATCH</span>'
        html += '</td></tr>'
      })
      html += '</tbody></table>'
    }

    // --- Relay duplicates (legacy format from check_relay) ---
    if (data.duplicates && data.duplicates.length > 0) {
      html += '<div class="mb-2"><strong class="text-danger"><i class="fa fa-exclamation-triangle"></i> ' +
              data.duplicates.length + ' relay duplicate(s) found:</strong></div>'
      html += this._renderMatchTable(data.duplicates, importKey, resultType, data.merge_target ? 'disabled' : 'overwrite', filePath)
    }

    // --- No matches at all ---
    const hasAny = (data.auto_fixed) ||
                   (data.merge_target) ||
                   (data.perfect_matches && data.perfect_matches.length > 0) ||
                   (data.partial_matches && data.partial_matches.length > 0) ||
                   (data.category_corrections && data.category_corrections.length > 0) ||
                   (data.category_timing_corrections && data.category_timing_corrections.length > 0) ||
                   (data.team_mismatches && data.team_mismatches.length > 0) ||
                   (data.other_events && data.other_events.length > 0) ||
                   (data.duplicates && data.duplicates.length > 0)
    if (!hasAny) {
      html += '<div class="text-success"><i class="fa fa-check-circle"></i> No existing results found. This result will be created as new.</div>'
    }

    // --- Swimmer badges ---
    if (data.swimmer_badges && data.swimmer_badges.length > 0) {
      html += '<div class="mt-2"><small><strong>Swimmer badges this season:</strong> '
      data.swimmer_badges.forEach(function(b, i) {
        if (i > 0) html += ', '
        html += b.team_name + ' (team ID: ' + b.team_id + ', badge ID: ' + b.badge_id + ')'
      })
      if (data.swimmer_badges.length > 1) html += ' <span class="badge text-bg-danger">MULTIPLE BADGES</span>'
      html += '</small></div>'
    }

    return html
  }

  // --- Private: render a table of match rows with optional "Fix with this" buttons ---
  // buttonMode: 'overwrite' | 'keep_timing' (both link the stored row, ids only) | 'disabled' | null (no button)

  _renderMatchTable(matches, importKey, resultType, buttonMode, filePath) {
    let html = '<table class="table table-sm table-bordered mb-2">' +
               '<thead><tr><th>ID</th><th>Rank</th><th>Timing</th><th>Team (ID)</th>'
    if (buttonMode) html += '<th>Action</th>'
    html += '</tr></thead><tbody>'

    matches.forEach(function(m) {
      html += '<tr><td>' + m.id + '</td>'
      html += '<td>' + (m.disqualified ? 'DSQ' : m.rank) + '</td>'
      html += '<td>' + m.timing
      if (m.timing_diff_hundredths) html += ' <small class="text-muted">(diff: ' + m.timing_diff_hundredths + '/100)</small>'
      html += '</td>'
      html += '<td>' + (m.team_name || 'N/A') + ' (ID: ' + m.team_id + ')</td>'
      if (buttonMode) {
        html += '<td>'
        if (buttonMode === 'disabled') {
          html += '<button class="btn btn-sm btn-outline-secondary" disabled>' +
                  '<i class="fa fa-ban"></i> Manual fix required</button>'
        } else {
          const mode = buttonMode // 'overwrite' or 'keep_timing'
          const label = '<i class="fa fa-wrench"></i> Fix with this'
          const hint = '→ Link to the stored row (ids only; rank, flags and points are not copied)'
          html += '<button class="btn btn-sm btn-outline-success fix-with-this-btn" ' +
                  'data-import-key="' + importKey + '" data-file-path="' + encodeURIComponent(filePath || '') + '" data-existing-id="' + m.id + '" ' +
                  'data-result-type="' + resultType + '" data-mode="' + mode + '">' +
                  label + '</button>'
          html += ' <small class="text-body-secondary ms-1">' + hint + '</small>'
        }
        html += '</td>'
      }
      html += '</tr>'
    })
    html += '</tbody></table>'
    return html
  }

  _escapeHtml(str) {
    const div = document.createElement('div')
    div.appendChild(document.createTextNode(str))
    return div.innerHTML
  }
}
