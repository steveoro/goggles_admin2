# frozen_string_literal: true

module SeasonBoard
  #
  # = SeasonBoard::PhaseOneMeeting
  #
  # (0.20.48) The meeting id the Phase 1 of a Data-Fix source resolved ('<dir>/<source name without .json>-phase1.json',
  # 'data.id', else 'data.meeting_id'), set by the Phase 1 solver or by the operator's Phase 1 review: the stored link
  # tying a source without a FIN id to its row on a year pair (SeasonRows). Nil when the file is missing or unreadable.
  #
  module PhaseOneMeeting
    module_function

    # Meeting id (positive Integer) of the Phase 1 of +source_path+, or nil.
    def id_for(source_path)
      return if source_path.blank?

      id_in(phase1_path(source_path))
    end

    # Meeting id (positive Integer) held by the Phase 1 file at +path+, or nil (0.20.49: the file DiskIndex found).
    def id_in(path)
      return if path.blank? || !File.file?(path)

      data = JSON.parse(File.read(path))['data']
      id = data.is_a?(Hash) ? (data['id'] || data['meeting_id']).to_s : ''
      id.match?(/\A\d+\z/) && id.to_i.positive? ? id.to_i : nil
    rescue JSON::ParserError, SystemCallError, TypeError
      nil
    end

    # Phase 1 file of +source_path+.
    def phase1_path(source_path) = File.join(File.dirname(source_path.to_s), "#{File.basename(source_path.to_s, '.json')}-phase1.json")
  end
end
