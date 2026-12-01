# frozen_string_literal: true

require_relative "../riffer-core/lib/riffer/version"
require_relative "lib/riffer/evals/version"

Gem::Specification.new do |spec|
  spec.name = "riffer-evals"
  spec.version = Riffer::Evals::VERSION
  spec.authors = ["Jake Bottrall"]
  spec.email = ["jakebottrall@gmail.com"]

  spec.summary = "LLM-as-judge evals for Riffer agents."
  spec.description = "Measure the quality of Riffer agent outputs with evaluators, scenarios, and an " \
                     "LLM-as-judge runner."
  spec.homepage = "https://riffer.ai/guides/evals/"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.3.0"

  spec.metadata["allowed_push_host"] = "https://rubygems.org"
  spec.metadata["rubygems_mfa_required"] = "true"

  spec.metadata["homepage_uri"] = spec.homepage
  spec.metadata["source_code_uri"] = "https://github.com/janeapp/riffer/tree/main/riffer-evals"
  spec.metadata["changelog_uri"] = "https://github.com/janeapp/riffer/blob/main/riffer-evals/CHANGELOG.md"

  spec.extra_rdoc_files = ["README.md", "CHANGELOG.md", "LICENSE.txt"]
  spec.rdoc_options = ["--main", "README.md", "--title", "Riffer Evals Documentation", "--markup", "markdown"]

  gemspec = File.basename(__FILE__)
  spec.files = IO.popen(%w[git ls-files -z], chdir: __dir__, err: IO::NULL) do |ls|
    ls.readlines("\x0", chomp: true).reject do |f|
      (f == gemspec) || f.start_with?(*%w[test/ examples/])
    end
  end
  spec.require_paths = ["lib"]

  # Any riffer minor can break before 1.0, so this only allows riffer
  # releases in the same minor. It accepts every patch in that minor because
  # release-please only bumps a package that has commits: an evals-only patch
  # ships without a matching riffer patch.
  riffer_minor = Riffer::Evals::VERSION.split(".").first(2).join(".")
  spec.add_dependency "riffer", "~> #{riffer_minor}.0"
  # 2.6.8 adds Zeitwerk::Loader.for_gem_extension.
  spec.add_dependency "zeitwerk", "~> 2.6", ">= 2.6.8"
end
