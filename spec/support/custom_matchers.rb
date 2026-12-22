# frozen_string_literal: true

# Custom shared matchers

# Negated 'change' matcher, usable also in compound expectations
# (i.e.: ".to not_change { x }.and change { y }"):
RSpec::Matchers.define_negated_matcher :not_change, :change

# Negated 'have_enqueued_job' matcher, for compound expectations
# (i.e.: ".to have_enqueued_job(A).and(not_have_enqueued_job(B))"):
RSpec::Matchers.define_negated_matcher :not_have_enqueued_job, :have_enqueued_job
