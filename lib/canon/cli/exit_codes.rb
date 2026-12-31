# frozen_string_literal: true

module Canon
  class Cli
    # The exit-status contract shared by every command (moxml/canon#453):
    #
    # * {SUCCESS} (0) — the command completed and its object was met:
    #   documents are equivalent, input is canonical, the merge is clean,
    #   the digest matches.
    # * {DIFFERENCES} (1) — the command completed and its negative result
    #   was observed: documents differ, input is not canonical, merge
    #   conflicts remain, the digest does not match.
    # * {ERROR} (2) — the command could not run: usage errors (unknown
    #   command or option), missing or unreadable files, parse failures.
    #
    # `canon diff` exits {DIFFERENCES} on differing documents unless
    # `--no-exit-code` is given; `canon merge` exits {DIFFERENCES} when
    # conflicts remain; `canon format --check` and `canon digest --check`
    # exit {DIFFERENCES} when the check fails.
    module ExitCodes
      SUCCESS = 0
      DIFFERENCES = 1
      ERROR = 2
    end
  end
end
