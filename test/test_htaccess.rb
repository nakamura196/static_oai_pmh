# frozen_string_literal: true

require "test_helper"

class TestHtaccess < Minitest::Test
  CONF = { "base_url" => "https://example.org/oai", "repository_name" => "Example",
           "identifier_prefix" => "oai:example.org:", "htaccess" => true }.freeze
  ROWS = [{ "objectid" => "a1", "title" => "First" }].freeze
  NOW = Time.utc(2026, 11, 20, 10, 0, 0)

  def repo(conf = {})
    StaticOaiPmh::Repository.new(config: CONF.merge(conf), rows: ROWS, sets: [], now: NOW)
  end

  def test_off_by_default
    r = StaticOaiPmh::Repository.new(config: CONF.reject { |k, _| k == "htaccess" }, rows: ROWS, now: NOW)
    refute r.htaccess?
    assert r.files.keys.none? { |f| f.start_with?("errors/") }
  end

  def test_error_files_are_written_without_request_arguments
    files = repo.files
    %w[badVerb badArgument badResumptionToken cannotDisseminateFormat idDoesNotExist noRecordsMatch].each do |code|
      xml = files["errors/#{code}.xml"]
      assert_includes xml, %(<error code="#{code}">)
      assert_includes xml, "<request>https://example.org/oai</request>"
    end
  end

  def test_block_is_marked_and_routes_the_endpoint
    text = repo.htaccess
    assert text.start_with?("# BEGIN static_oai_pmh\n")
    assert text.end_with?("# END static_oai_pmh\n")
    assert_includes text, "RewriteRule ^oai/?$ oai-static/Identify.xml [L]"
    assert_includes text, "AddType text/xml .xml"
    assert_includes text, "RewriteBase /\n"
    assert_includes text, "RewriteCond %{DOCUMENT_ROOT}/oai-static/GetRecord/oai_dc/%1.xml \"-f\""
  end

  def test_identifiers_match_encoded_and_raw
    text = repo.htaccess
    assert_includes text, "identifier=oai(?::|%3[Aa])example[.]org(?::|%3[Aa])([A-Za-z0-9._-]+)"
  end

  def test_uniform_embeds_the_datestamp
    text = repo.htaccess
    assert_includes text, '">2026-11-20T10:00:00Z"'
    assert_includes text, '">2026-11-20"'
    assert_includes text, '"<2026-11-20T10:00:00Z"'
  end

  def test_column_mode_has_no_datestamp_rules
    text = repo("datestamp" => "column").htaccess
    refute_includes text, "noRecordsMatch.xml [L]\nRewriteCond %{ENV"
    refute_includes text, "2026-11-20"
    assert_includes text, "from=(?!"
  end

  def test_root_and_path
    text = repo("htaccess_root" => "/sub", "base_url" => "https://example.org/sub/oai", "dir" => "data").htaccess
    assert_includes text, "RewriteBase /sub/\n"
    assert_includes text, "RewriteRule ^oai/?$ data/Identify.xml [L]"
    assert_includes text, "%{DOCUMENT_ROOT}/sub/data/GetRecord/oai_dc/%1.xml"
  end

  def test_every_format_and_verb_is_covered
    StaticOaiPmh.register_format("mods", schema: "s", namespace: "n") { |_r, _h| "<mods/>" }
    text = repo.htaccess
    assert_includes text, "oai-static/ListRecords/mods.xml"
    assert_includes text, "oai-static/ListIdentifiers/oai_dc.xml"
    assert_includes text, "metadataPrefix=(?:oai_dc|mods)"
  ensure
    StaticOaiPmh.formats.delete("mods")
  end
end
