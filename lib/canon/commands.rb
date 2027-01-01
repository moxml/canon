# frozen_string_literal: true

module Canon
  # Thor command implementations invoked by {CLI}. Children are autoloaded.
  module Commands
    autoload :DiffCommand, "canon/commands/diff_command"
    autoload :DigestCommand, "canon/commands/digest_command"
    autoload :ExplainCommand, "canon/commands/explain_command"
    autoload :FormatCommand, "canon/commands/format_command"
    autoload :MergeCommand, "canon/commands/merge_command"
    autoload :PatchCommand, "canon/commands/patch_command"
    autoload :SchemaDiffCommand, "canon/commands/schema_diff_command"
    autoload :ServeCommand, "canon/commands/serve_command"
    autoload :TrackedCommand, "canon/commands/tracked_command"
    autoload :VerifyCommand, "canon/commands/verify_command"
    autoload :VersionCommand, "canon/commands/version_command"
  end
end
