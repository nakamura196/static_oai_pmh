# frozen_string_literal: true

require_relative "lib/static_oai_pmh/version"

Gem::Specification.new do |spec|
  spec.name = "static_oai_pmh"
  spec.version = StaticOaiPmh::VERSION
  spec.authors = ["Satoru Nakamura"]
  spec.summary = "Static OAI-PMH 2.0 for Jekyll and CollectionBuilder sites"
  spec.description = "Writes every OAI-PMH response as a file at build time, with a small Cloudflare Pages " \
                     "Function that answers /oai?verb=... from those files. By default every record carries " \
                     "one datestamp, renewed only when the published records change. An optional .htaccess does the same
                     routing on plain Apache."
  spec.homepage = "https://github.com/nakamura196/static_oai_pmh"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.1"
  spec.metadata["source_code_uri"] = spec.homepage
  spec.metadata["rubygems_mfa_required"] = "true"

  spec.files = Dir["lib/**/*.rb", "functions/*", "LICENSE", "README*.md"]
  spec.require_paths = ["lib"]
end
