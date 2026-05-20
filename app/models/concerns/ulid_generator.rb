# frozen_string_literal: true

module UlidGenerator
  extend ActiveSupport::Concern

  included do
    attribute primary_key, :binary, default: -> { SecureRandom.hex(16) }
  end
end
