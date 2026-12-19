# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'POST /season_board/external_check' do
  include AdminSignInHelpers
  include ActiveJob::TestHelper

  it 'queues the operator check of the FICR and Go&Swim lists and goes back to the board' do
    sign_in_admin(prepare_admin_user)

    expect { post(season_board_external_check_path) }.to have_enqueued_job(ExternalWatchJob).with(origin: 'operator')
    expect(response).to redirect_to(season_board_path)
    expect(flash[:info]).to be_present
  end

  it 'redirects an unlogged user to the login page, queuing nothing' do
    expect { post(season_board_external_check_path) }.not_to have_enqueued_job(ExternalWatchJob)
    expect(response).to redirect_to(new_user_session_path)
  end
end
