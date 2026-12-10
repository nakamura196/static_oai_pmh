# frozen_string_literal: true

require "test_helper"
require "open3"
require "rexml/document"
require "tmpdir"

# The optional static-repository.xml (OAI Static Repository guideline, 2004-04-23)
class TestStaticRepository < Minitest::Test
  CONF = { "base_url" => "https://example.org/oai", "repository_name" => "Example",
           "identifier_prefix" => "oai:example.org:", "admin_email" => "a@example.org",
           "static_repository" => true,
           "static_repository_url" => "https://example.org/oai-static/static-repository.xml" }.freeze
  ROWS = [{ "objectid" => "a1", "title" => "First", "item_sets" => "s1" },
          { "objectid" => "a2", "title" => "Second" }].freeze
  NOW = Time.utc(2026, 11, 20, 10, 0, 0)
  SR = "http://www.openarchives.org/OAI/2.0/static-repository"
  OAI = "http://www.openarchives.org/OAI/2.0/"

  def repo(conf = {}, **kw)
    StaticOaiPmh::Repository.new(config: CONF.merge(conf), rows: ROWS, sets: [{ "set_id" => "s1", "name" => "One" }], now: NOW, **kw)
  end

  def static_xml(conf = {}, **kw)
    repo(conf, **kw).files["static-repository.xml"]
  end

  def doc(xml)
    REXML::Document.new(xml).root
  end

  def test_off_by_default
    r = StaticOaiPmh::Repository.new(config: CONF.reject { |k, _| k == "static_repository" }, rows: ROWS, now: NOW)
    refute r.files.key?("static-repository.xml")
  end

  def test_structure
    root = doc(static_xml({ "static_repository_gateway" => "https://gw.example.net/oai" }))
    assert_equal SR, root.namespace
    assert_equal %w[Identify ListMetadataFormats ListRecords], root.elements.map(&:name)
    assert_equal %w[oai_dc], root.get_elements("ListRecords").map { |e| e.attributes["metadataPrefix"] }
    assert_equal 2, root.get_elements("ListRecords/record").size
  end

  def test_identify_follows_the_specification
    id = doc(static_xml({ "static_repository_gateway" => "https://gw.example.net/oai" })).elements["Identify"]
    t = ->(n) { id.elements["oai:#{n}", "oai" => OAI].text }
    assert_equal "https://gw.example.net/oai/example.org/oai-static/static-repository.xml", t.("baseURL")
    assert_equal "no", t.("deletedRecord")
    assert_equal "YYYY-MM-DD", t.("granularity")
    assert_equal "2026-11-20", t.("earliestDatestamp")
    assert_nil id.elements["oai:compression", "oai" => OAI]
  end

  def test_gateway_trailing_slash_is_not_doubled
    xml = static_xml({ "static_repository_gateway" => "https://gw.example.net/oai/" })
    assert_includes xml, "<oai:baseURL>https://gw.example.net/oai/example.org/oai-static/static-repository.xml</oai:baseURL>"
  end

  def test_without_gateway_uses_endpoint_url_and_warns
    r = repo
    xml = r.files["static-repository.xml"]
    assert_includes xml, "<oai:baseURL>https://example.org/oai</oai:baseURL>"
    assert(r.warnings.any? { |w| w.include?("static_repository_gateway") })
  end

  def test_headers_have_dates_only_and_no_sets
    root = doc(static_xml)
    root.get_elements("ListRecords/record/header").each do |h|
      assert_nil h.attributes["status"]
      assert_match(/\A\d{4}-\d\d-\d\d\z/, h.elements["datestamp"].text)
      assert_equal %w[identifier datestamp], h.elements.map(&:name)
    end
  end

  def test_records_match_the_getrecord_files
    r = repo
    xml = r.files["static-repository.xml"]
    r.records.each do |rec|
      inner = r.files["GetRecord/oai_dc/#{rec[:local]}.xml"][%r{<metadata>.*</metadata>}m]
      assert_includes xml, inner
    end
  end

  def test_deleted_records_are_left_out_with_a_warning
    r = repo({}, deleted: [{ "objectid" => "gone", "deleted" => "2026-01-01T00:00:00Z" }])
    xml = r.files["static-repository.xml"]
    refute_includes xml, "gone"
    refute_includes xml, "status="
    assert(r.warnings.any? { |w| w.include?("deleted") })
  end

  def test_warns_above_5000_records
    rows = (1..5001).map { |i| { "objectid" => i.to_s, "title" => "t" } }
    r = StaticOaiPmh::Repository.new(config: CONF, rows: rows, now: NOW)
    r.files
    assert(r.warnings.any? { |w| w.include?("5001") })
  end

  def test_column_mode_datestamps_are_cut_to_dates
    rows = [{ "objectid" => "a", "modified" => "2026-03-04T05:06:07Z" }, { "objectid" => "b", "modified" => "2026-02-01" }]
    r = StaticOaiPmh::Repository.new(config: CONF.merge("datestamp" => "column"), rows: rows, now: NOW)
    xml = r.files["static-repository.xml"]
    assert_includes xml, "<datestamp>2026-03-04</datestamp>"
    assert_includes xml, "<oai:earliestDatestamp>2026-02-01</oai:earliestDatestamp>"
  end

  # Validates against the official schema when xmllint and a local copy of the schemas exist:
  # STATIC_REPOSITORY_XSD=/path/to/static-repository.xsd (its imports resolved locally)
  def test_validates_against_the_schema
    xsd = ENV["STATIC_REPOSITORY_XSD"].to_s
    skip "set STATIC_REPOSITORY_XSD to run" unless File.file?(xsd)
    _, status = Open3.capture2e("xmllint", "--version")
    skip "xmllint not found" unless status.success?
  rescue Errno::ENOENT
    skip "xmllint not found"
  else
    Dir.mktmpdir do |dir|
      path = File.join(dir, "static-repository.xml")
      File.write(path, static_xml({ "static_repository_gateway" => "https://gw.example.net/oai" }))
      out, st = Open3.capture2e("xmllint", "--noout", "--schema", xsd, path)
      assert st.success?, out
    end
  end
end
