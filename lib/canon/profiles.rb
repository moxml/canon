# frozen_string_literal: true

module Canon
  # Format- and business-document profile presets built on canon's
  # canonical-form, digest and comparison primitives. Each profile is a
  # documented, deterministic contract layered over the core engines;
  # the engines themselves stay untouched.
  module Profiles
    autoload :Einvoice, "canon/profiles/einvoice"
  end
end
