# frozen_string_literal: true

# Writes a small site (oai-static/ and .htaccess) for the Apache integration test.
# usage: ruby test/apache/build_fixture.rb OUTDIR uniform|column [ROOT]
$LOAD_PATH.unshift File.expand_path("../../lib", __dir__)
require "fileutils"
require "static_oai_pmh"

out, mode, root = ARGV
abort "usage: build_fixture.rb OUTDIR uniform|column [ROOT]" unless out && %w[uniform column].include?(mode)

root = root.to_s
conf = { "base_url" => "http://localhost:8080#{root}/oai", "repository_name" => "Fixture",
         "admin_email" => "a@example.org", "identifier_prefix" => "oai:example.org:",
         "datestamp" => mode, "htaccess" => true, "htaccess_root" => root }
rows = [
  { "objectid" => "1", "title" => "One", "item_sets" => "s1", "modified" => "2020-01-01T00:00:00Z" },
  { "objectid" => "2", "title" => "Two", "item_sets" => "s1" },
  { "objectid" => "a.b-3", "title" => "Three" }
]
sets = [{ "set_id" => "s1", "name" => "Set one" }, { "set_id" => "empty", "name" => "Empty set" }]
repo = StaticOaiPmh::Repository.new(config: conf, rows: rows, sets: sets, now: Time.utc(2026, 11, 20, 10, 0, 0))

FileUtils.rm_rf(out)
repo.files.each do |path, content|
  full = File.join(out, root, "oai-static", path)
  FileUtils.mkdir_p(File.dirname(full))
  File.write(full, content)
end
File.write(File.join(out, root, ".htaccess"), repo.htaccess)
FileUtils.chmod_R("a+rX", out)
