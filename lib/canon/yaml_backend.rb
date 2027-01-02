# frozen_string_literal: true

require "moxml"

module Canon
  # The resolved YAML engine of the moxml YAML face (moxml/canon#556).
  #
  # Engine selection is owned by moxml now: canon talks to YAML only
  # through `Moxml::YAML`, whose face resolves to the yeptris engine
  # (FFI over libyeptris — the YAML counterpart of the leptris XML
  # stack). This module is the compatibility reporter for the rest of
  # canon and the conformance ledger: `active` answers `:yeptris`,
  # `yeptris?` is true and `psych?` is false. The former
  # `CANON_YAML_BACKEND=psych` override is gone: the Psych-compatible
  # value semantics (YAML 1.1 booleans, Date/Time timestamps, Symbol
  # scalars) are the moxml face's `schema: :psych` mode, not a second
  # parser engine.
  module YamlBackend
    VALID_BACKENDS = %i[yeptris].freeze

    class << self
      # The engine serving the moxml YAML face.
      def active
        :yeptris
      end

      def psych?
        false
      end

      def yeptris?
        true
      end

      # No per-Ractor selection state remains; retained for callers and
      # specs that reset between examples.
      def reset!
        nil
      end

      # Whether the moxml YAML face is loadable in this process.
      def yeptris_available?
        Moxml::YAML.parse("", schema: :psych)
        true
      rescue StandardError
        false
      end
    end
  end
end
