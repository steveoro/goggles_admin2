# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Import::Solvers::MeetingRoster do
  let(:season) { GogglesDb::Season.find(242) }
  let(:category_type) { GogglesDb::CategoryType.where(season_id: season.id).first }
  let(:program) { FactoryBot.create(:meeting_program_individual) }
  let(:meeting_id) { program.meeting_event.meeting_session.meeting_id }
  let(:team) { FactoryBot.create(:team) }
  let(:other_team) { FactoryBot.create(:team) }
  # (a token keeps the names out of the seeded swimmers' way)
  let(:token) { SecureRandom.alphanumeric(6).upcase.tr('0-9', 'A-J') }
  let(:team_badges) { ->(team_id) { GogglesDb::Badge.where(team_id:).includes(:swimmer).to_a } }

  def swimmer!(last_name, first_name, year: 1980, gender: 'M', complete_name: nil)
    FactoryBot.create(:swimmer, last_name:, first_name:, complete_name: complete_name || "#{last_name} #{first_name}",
                                year_of_birth: year, gender_type: GogglesDb::GenderType.find_by(code: gender))
  end

  def badge!(swimmer, on_team = team)
    affiliation = GogglesDb::TeamAffiliation.find_by(team_id: on_team.id, season_id: season.id) ||
                  FactoryBot.create(:team_affiliation, team: on_team, season:)
    FactoryBot.create(:badge, swimmer:, category_type:, team_affiliation: affiliation, season:, team: on_team)
  end

  # An individual result of +swimmer+ for +on_team+ in the meeting.
  def result!(swimmer, on_team = team)
    badge = badge!(swimmer, on_team)
    FactoryBot.create(:meeting_individual_result, meeting_program: program, swimmer:, team: on_team, badge:,
                                                  team_affiliation: badge.team_affiliation)
  end

  def roster(meeting: meeting_id)
    described_class.new(meeting_id: meeting, team_badges:)
  end

  describe '.shortened?' do
    it 'is true for a name cut at a fixed width, in the middle of a word or not' do
      expect(described_class.shortened?('MONDINELLI ALESSAND', 'MONDINELLI ALESSANDRO')).to be(true)
      expect(described_class.shortened?('Rossi Raoul Vincenzo', 'ROSSI RAOUL VINCENZO VITTORIO')).to be(true)
      expect(described_class.shortened?("DALL'OSPEDALE VALERI", "DALL'OSPEDALE VALERIA")).to be(true)
    end

    it 'is false for the same name, a longer one, another one or a blank one' do
      expect(described_class.shortened?('MONDINELLI ALESSANDRO', 'Mondinelli Alessandro')).to be(false)
      expect(described_class.shortened?('MONDINELLI ALESSANDRO', 'MONDINELLI ALESSAND')).to be(false)
      expect(described_class.shortened?('ZANINI FRANCESCA', 'RITARDO VERONICA')).to be(false)
      expect(described_class.shortened?('ROSI MARIO', 'ROSSI MARIO')).to be(false)
      expect(described_class.shortened?(nil, 'ROSSI MARIO')).to be(false)
    end
  end

  describe '#resolve' do
    context 'with a name cut by the source, same year, same team in the meeting' do
      let!(:full) { swimmer!("MONDINELLI#{token}", 'ALESSANDRO', gender: 'M') }

      before(:each) { result!(full) }

      it 'binds the swimmer of the meeting, flags the cut and gives the DB gender to a gender-less row' do
        result = roster.resolve(name: "MONDINELLI#{token} ALESSAND", year_of_birth: 1980, gender_code: nil, team_id: team.id)

        expect(result).to be_bound
        expect(result.net).to eq(:meeting)
        expect(result.candidate.id).to eq(full.id)
        expect(result.candidate.complete_name).to eq("MONDINELLI#{token} ALESSANDRO")
        expect(result.candidate.gender_code).to eq('M')
        expect(result).to be_name_cut
      end

      it 'answers :none for another year of birth' do
        expect(roster.resolve(name: "MONDINELLI#{token} ALESSAND", year_of_birth: 1981, team_id: team.id).status).to eq(:none)
      end

      it 'keeps only the swimmers of the row team (another team: not a hit of the meeting)' do
        expect(roster.resolve(name: "MONDINELLI#{token} ALESSAND", year_of_birth: 1980, team_id: other_team.id).status).to eq(:none)
      end
    end

    it 'prefers an exact name over a prefix of a longer one' do
      exact = swimmer!("BITTO#{token}", 'ALESSANDRO')
      result!(exact)
      result!(swimmer!("BITTO#{token}", 'ALESSANDRO ANTONIO'))

      result = roster.resolve(name: "BITTO#{token} ALESSANDRO", year_of_birth: 1980, gender_code: 'M', team_id: team.id)

      expect(result).to be_bound
      expect(result.candidate.id).to eq(exact.id)
      expect(result).not_to be_name_cut
    end

    it 'reaches the swimmers of the relay legs' do
      leg_swimmer = swimmer!("PESANDO#{token}", 'LORENZO MARIA')
      badge = badge!(leg_swimmer)
      relay_event = FactoryBot.create(:meeting_event_relay, meeting_session: program.meeting_event.meeting_session)
      relay = FactoryBot.create(:meeting_relay_result, meeting_program: FactoryBot.create(:meeting_program_relay, meeting_event: relay_event),
                                                       team:, team_affiliation: badge.team_affiliation)
      FactoryBot.create(:meeting_relay_swimmer, meeting_relay_result: relay, swimmer: leg_swimmer, badge:, relay_order: 1)

      result = roster.resolve(name: "PESANDO#{token} LORENZO MA", year_of_birth: 1980, team_id: team.id)

      expect(result).to be_bound
      expect(result.candidate.id).to eq(leg_swimmer.id)
    end

    it 'answers :ambiguous with every hit when two swimmers match' do
      first = swimmer!("CARPANI#{token}", 'FEDERICA MARIA GIULIA', gender: 'F')
      second = swimmer!("CARPANI#{token}", 'FEDERICA MARIA GRAZIA', gender: 'F')
      result!(first)
      result!(second)

      result = roster.resolve(name: "CARPANI#{token} FEDERICA MARIA G", year_of_birth: 1980, gender_code: 'F', team_id: team.id)

      expect(result).to be_ambiguous
      expect(result.conflict).to eq(:several)
      expect(result.hits.map { |hit| hit.candidate.id }).to contain_exactly(first.id, second.id)
    end

    it 'answers :ambiguous on a gender conflict' do
      result!(swimmer!("DEVOS#{token}", 'SOPHIE GILBERTE', gender: 'M'))

      result = roster.resolve(name: "DEVOS#{token} SOPHIE GIL", year_of_birth: 1980, gender_code: 'F', team_id: team.id)

      expect(result).to be_ambiguous
      expect(result.conflict).to eq(:gender)
    end

    context 'with a short printed name' do
      let(:short_last) { "R#{token[0, 4]}" } # ("RABCD MARIA": 11 characters, below CUT_LENGTH)

      it 'never takes a prefix cut in the middle of a word ("ROSSI MARIA" / "ROSSI MARIANGELA")' do
        result!(swimmer!(short_last, 'MARIANGELA', gender: 'F'))

        expect(roster.resolve(name: "#{short_last} MARIA", year_of_birth: 1980, gender_code: 'F', team_id: team.id).status).to eq(:none)
      end

      it 'takes a word-boundary prefix only for the one swimmer of that year of the team in the meeting' do
        full = swimmer!(short_last, 'PAOLO EROS')
        result!(full)

        result = roster.resolve(name: "#{short_last} PAOLO", year_of_birth: 1980, gender_code: 'M', team_id: team.id)
        expect(result).to be_bound
        expect(result.candidate.id).to eq(full.id)

        result!(swimmer!("Z#{token}", 'OTHER'))
        expect(roster.resolve(name: "#{short_last} PAOLO", year_of_birth: 1980, gender_code: 'M', team_id: team.id).status).to eq(:none)
      end
    end

    context 'without the meeting in the DB' do
      it 'binds by the badges of the row team (second net)' do
        full = swimmer!("FACCHINELLI#{token}", 'KAMINSKI DANIEL')
        badge!(full)

        result = roster(meeting: nil).resolve(name: "FACCHINELLI#{token} KAMINSKI", year_of_birth: 1980, gender_code: 'M', team_id: team.id)

        expect(result).to be_bound
        expect(result.net).to eq(:team)
        expect(result.candidate.id).to eq(full.id)
        expect(result).to be_name_cut
      end

      it 'answers :none without a resolved team' do
        badge!(swimmer!("FACCHINELLI#{token}", 'KAMINSKI DANIEL'))

        expect(roster(meeting: nil).resolve(name: "FACCHINELLI#{token} KAMINSKI", year_of_birth: 1980, team_id: nil).status).to eq(:none)
      end
    end
  end
end
