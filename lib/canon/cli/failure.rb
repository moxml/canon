# frozen_string_literal: true

module Canon
  class Cli
    # Consistent error reporting for the command implementations
    # (moxml/canon#453): the message goes to stderr prefixed `Error: `
    # and the process terminates with {ExitCodes::ERROR} (2).
    #
    # Included into the command classes; `error!` is private.
    module Failure
      private

      # Report an error and terminate with the error exit status.
      #
      # @param message [String] the error text (without the `Error: ` prefix)
      # @return [void] never returns — raises SystemExit(2)
      def error!(message)
        warn "Error: #{message}"
        exit ExitCodes::ERROR
      end
    end
  end
end
