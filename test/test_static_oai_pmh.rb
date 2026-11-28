# frozen_string_literal: true

require "test_helper"
require "tmpdir"

class TestStaticOaiPmh < Minitest::Test
  CONF = { "base_url" => "https://example.org/oai", "repository_name" => "Example",
           "admin_email" => "a@example.org", "identifier_prefix" => "oai:example.org:" }.freeze
  ROWS = [
    { "objectid" => "b2", "title" => "Second", "creator" => "[Someone](https://example.org/p/1)", "item_sets" => "s1" },
    { "objectid" => "a1", "title" => "First & <one>", "date" => "1920", "modified" => "2020-01-02T03:04:05Z" }
  ].freeze
  SETS = [{ "set_id" => "s1", "name" => "Set one" }].freeze
  T1 = Time.utc(2026, 1, 1, 0, 0, 0)
  T2 = Time.utc(2026, 2, 1, 0, 0, 0)

  def repo(rows: ROWS, previous: nil, now: T1, conf: {})
    StaticOaiPmh::Repository.new(config: CONF.merge(conf), rows: rows, sets: SETS, previous: previous, now: now)
  end

  def test_writes_every_response
    files = repo.files
    %w[Identify.xml ListMetadataFormats.xml ListSets.xml ListRecords/oai_dc.xml ListRecords/oai_dc/s1.xml
       ListIdentifiers/oai_dc.xml GetRecord/oai_dc/a1.xml GetRecord/oai_dc/b2.xml state.json endpoint.json].each do |f|
      assert files.key?(f), "missing #{f}"
    end
    dc = files["GetRecord/oai_dc/a1.xml"]
    assert_includes dc, "<dc:title>First &amp; &lt;one&gt;</dc:title>"
    assert_includes files["GetRecord/oai_dc/b2.xml"],
                    '<dc:creator xsi:type="dcterms:URI" title="Someone">https://example.org/p/1</dc:creator>'
    assert_includes files["ListRecords/oai_dc/s1.xml"], "oai:example.org:b2"
    refute_includes files["ListRecords/oai_dc/s1.xml"], "oai:example.org:a1"
  end

  def test_uniform_new_datestamp_without_previous
    r = repo
    assert r.changed?
    assert_equal ["2026-01-01T00:00:00Z"], r.files["ListIdentifiers/oai_dc.xml"].scan(%r{<datestamp>([^<]+)}).flatten.uniq
  end

  def test_uniform_keeps_datestamp_when_unchanged
    state = JSON.parse(repo.files["state.json"])
    r = repo(previous: state, now: T2)
    refute r.changed?
    assert_equal "2026-01-01T00:00:00Z", r.datestamp
    assert_includes r.files["ListRecords/oai_dc.xml"], "<responseDate>2026-02-01T00:00:00Z</responseDate>"
  end

  def test_uniform_renews_every_datestamp_when_one_record_changes
    state = JSON.parse(repo.files["state.json"])
    rows = ROWS.map(&:dup)
    rows[0]["title"] = "Second (changed)"
    r = repo(rows: rows, previous: state, now: T2)
    assert r.changed?
    stamps = r.files["ListIdentifiers/oai_dc.xml"].scan(%r{<datestamp>([^<]+)}).flatten
    assert_equal ["2026-02-01T00:00:00Z"] * 2, stamps
  end

  def test_column_mode
    r = repo(conf: { "datestamp" => "column" })
    stamps = r.files["ListIdentifiers/oai_dc.xml"].scan(%r{<datestamp>([^<]+)}).flatten
    assert_equal %w[2020-01-02T03:04:05Z 2026-01-01T00:00:00Z], stamps
    assert_nil JSON.parse(r.files["endpoint.json"])["datestamp"]
  end

  def test_dc_mapping_with_language_suffix
    rows = [{ "objectid" => "x", "title" => "T", "creator_ja" => "山田", "creator_en" => "Yamada" }]
    r = repo(rows: rows, conf: { "dc" => [{ "title" => ["title"] }, { "creator" => %w[creator_ja creator_en] }] })
    xml = r.files["GetRecord/oai_dc/x.xml"]
    assert_includes xml, '<dc:creator xml:lang="ja">山田</dc:creator><dc:creator xml:lang="en">Yamada</dc:creator>'
  end

  def test_registered_format_and_row_hook
    StaticOaiPmh.register_format("test", schema: "s", namespace: "n") { |rec, h| "<t>#{h.x(rec[:row]['extra'])}</t>" }
    StaticOaiPmh.on_row { |row, _conf| row.merge("extra" => "from hook") }
    files = repo.files
    assert_includes files["GetRecord/test/a1.xml"], "<t>from hook</t>"
    assert_includes files["ListMetadataFormats.xml"], "<metadataPrefix>test</metadataPrefix>"
  ensure
    StaticOaiPmh.formats.delete("test")
    StaticOaiPmh.row_hooks.clear
  end

  def test_deleted_records
    r = StaticOaiPmh::Repository.new(config: CONF, rows: ROWS, sets: SETS, now: T1,
                                     deleted: [{ "objectid" => "z9", "deleted" => "2025-01-01T00:00:00Z" }])
    assert_includes r.files["ListRecords/oai_dc.xml"], '<record><header status="deleted"><identifier>oai:example.org:z9</identifier>'
  end

  def test_previous_from_directory
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "state.json"), repo.files["state.json"])
      prev = StaticOaiPmh::Previous.load(dir, live_url: nil)
      refute repo(previous: prev, now: T2).changed?
    end
  end
end
