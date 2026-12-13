# frozen_string_literal: true

require 'rails_helper'
require 'rake'

RSpec.describe 'db_restore rake tasks' do # rubocop:disable RSpec/DescribeClass
  before(:each) { Rails.application.load_tasks unless Rake::Task.task_defined?('db_restore:rebuild') }

  def invoke_task(name)
    Rake::Task[name].reenable
    Rake::Task[name].invoke
  end

  describe 'db_restore:rebuild' do
    it 'runs the terminal rebuild with ENV and exits with its status when not zero' do
      allow(DbRestore::TerminalRebuild).to receive(:new).with(env: ENV).and_return(instance_double(DbRestore::TerminalRebuild, call: 1))
      expect { invoke_task('db_restore:rebuild') }.to raise_error(SystemExit) { |error| expect(error.status).to eq(1) }
    end

    it 'returns normally on success' do
      allow(DbRestore::TerminalRebuild).to receive(:new).and_return(instance_double(DbRestore::TerminalRebuild, call: 0))
      expect { invoke_task('db_restore:rebuild') }.not_to raise_error
    end
  end
end
