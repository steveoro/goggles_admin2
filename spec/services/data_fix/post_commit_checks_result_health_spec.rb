# frozen_string_literal: true

require 'rails_helper'

RSpec.describe DataFix::PostCommitChecks do
  let(:season) { closed_health_season }
  let(:meeting) { FactoryBot.create(:meeting, season:) }

  describe '.build_post_commit_checks_report (result health checks)' do
    it 'is all green on a clean meeting' do
      program = health_individual_program(meeting)
      FactoryBot.create(:meeting_individual_result, meeting_program: program, minutes: 0, seconds: 30, hundredths: 0, rank: 1,
                                                    disqualified: false, out_of_race: false)
      report = described_class.build_post_commit_checks_report(season.id, meeting_id: meeting.id)
      expect(report[:result_health_checks][:status]).to eq('ok')
      expect(report[:result_health_checks][:checks].keys).to eq(Health::ResultChecks::CLASS_NAMES.keys)
      expect(report[:duplicate_results_check]).to include(informational_totals: { mrrs_tied: 0, mrrs_no_swimmers: 0 })
      expect(report[:overall_status]).to eq('ok')
    end

    it 'turns the report to error for a disqualified result with a rank, and labels the check with its i18n title' do
      program = health_individual_program(meeting)
      dsq = FactoryBot.create(:meeting_individual_result, meeting_program: program, minutes: 0, seconds: 30, hundredths: 0, rank: 1,
                                                          disqualified: true)
      report = described_class.build_post_commit_checks_report(season.id, meeting_id: meeting.id)
      ranks = report[:result_health_checks][:checks]['results.ranks']
      expect(report[:overall_status]).to eq('error')
      expect(ranks).to include(status: 'error', label: I18n.t('health.checks.results.ranks.title'), meetings_count: 1)
      expect(ranks[:meetings].first).to include(meeting_id: meeting.id, severity: 'error')
      expect(ranks[:meetings].first[:payload]['invalid_ids'].pluck('id')).to eq([dsq.id])
    end

    it 'scopes the result checks to the committed meeting, and never turns an empty program into a warning' do
      other = FactoryBot.create(:meeting, season:)
      health_individual_program(other) # (empty program of another meeting)
      health_individual_program(meeting) # (empty program of the committed one: info only)
      report = described_class.build_post_commit_checks_report(season.id, meeting_id: meeting.id)
      empty = report[:result_health_checks][:checks]['results.empty_programs']
      expect(empty).to include(status: 'ok', meetings_count: 1, total: 1)
      expect(empty[:meetings].pluck(:meeting_id)).to eq([meeting.id])
      expect(report[:overall_status]).to eq('ok')
    end
  end

  describe '.build_duplicate_results_check_report (informational relay lists)' do
    let(:cleaner) { Merge::DuplicateResultCleaner.new(meeting:, autofix: false) }

    before(:each) do
      allow(Merge::DuplicateResultCleaner).to receive(:new).and_return(cleaner)
      allow(cleaner).to receive_messages(meetings_to_process: [meeting], find_duplicate_mirs: [], find_duplicate_laps: [],
                                         find_duplicate_mrss: [], find_duplicate_relay_laps: [], find_duplicate_mrrs: [])
    end

    it 'lists the tied and swimmerless relay groups without making the report fail' do
      allow(cleaner).to receive_messages(find_ambiguous_mrrs: [{ mrr_ids: [1, 2] }], find_unverifiable_mrrs: [{ mrr_ids: [3, 4] }, { mrr_ids: [5, 6] }])
      report = described_class.build_duplicate_results_check_report(season)
      expect(report[:status]).to eq('ok')
      expect(report[:totals].values.sum).to eq(0)
      expect(report[:informational_totals]).to eq(mrrs_tied: 1, mrrs_no_swimmers: 2)
      expect(report[:informational_meetings]).to eq([{ meeting_id: meeting.id, meeting_description: meeting.description, mrrs_tied: 1,
                                                       mrrs_no_swimmers: 2 }])
    end

    it 'adds the informational counts to a meeting that also has real duplicates' do
      allow(cleaner).to receive_messages(find_ambiguous_mrrs: [{ mrr_ids: [1, 2] }], find_unverifiable_mrrs: [], find_duplicate_mrrs: [[2, 1]])
      report = described_class.build_duplicate_results_check_report(season)
      expect(report[:status]).to eq('error')
      expect(report[:meetings_with_findings].first[:informational]).to eq(mrrs_tied: 1, mrrs_no_swimmers: 0)
    end
  end

  describe 'Health::Checks::Results payload of results.duplicates' do
    it 'carries the informational relay counts' do
      mir = health_add_mir(meeting)
      FactoryBot.create(:meeting_individual_result, meeting_program: mir.meeting_program, badge: mir.badge,
                                                    minutes: mir.minutes, seconds: mir.seconds, hundredths: mir.hundredths)
      finding = Health::Checks::Results.new(season:, entry: health_entry(season, status: :closed)).call
                                       .find { |item| item.check_key == 'results.duplicates' }
      expect(finding.payload['informational']).to eq('mrrs_tied' => 0, 'mrrs_no_swimmers' => 0)
    end
  end
end
