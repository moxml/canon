# frozen_string_literal: true

module Canon
  module Explain
    # Builds the deterministic prompt sent to an explanation provider from
    # the structured change summary payload. Only the summary payload is
    # included — never the compared documents.
    module Prompt
      # The instruction preamble of every provider prompt.
      INSTRUCTIONS = <<~TEXT.strip.freeze
        You are given a deterministic change summary produced by canon from
        comparing two documents. Explain the changes between the documents in
        plain language for a human reader. Use only the structured data below;
        do not invent changes that are not listed. Respond with the
        explanation text only.
      TEXT

      module_function

      # @param payload [Hash] the (possibly redacted) summary payload
      # @return [String] instructions plus the JSON encoding of the payload
      def build(payload)
        "#{INSTRUCTIONS}\n\n#{Canon::JsonParsing.generate(payload)}"
      end
    end
  end
end
