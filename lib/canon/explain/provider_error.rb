# frozen_string_literal: true

module Canon
  module Explain
    # Raised when an explanation provider fails or returns an unusable
    # response. Error messages never include credentials or request
    # headers.
    class ProviderError < Canon::Error; end
  end
end
