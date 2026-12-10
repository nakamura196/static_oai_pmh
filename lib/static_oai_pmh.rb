# frozen_string_literal: true

# Static OAI-PMH 2.0 for static sites.
#
# Every response a harvester can ask for is written as a file at build time:
#
#   Identify.xml, ListMetadataFormats.xml, ListSets.xml
#   ListRecords/<prefix>.xml          ListRecords/<prefix>/<setSpec>.xml
#   ListIdentifiers/<prefix>.xml      ListIdentifiers/<prefix>/<setSpec>.xml
#   GetRecord/<prefix>/<local id>.xml
#   endpoint.json   settings read by the small request router (functions/oai.js)
#   state.json      the datestamp and a hash of the records, read by the next build
#   errors/<code>.xml  error responses, only with "htaccess: true" (see Htaccess)
#   static-repository.xml  one file in the OAI Static Repository format, only with
#                      "static_repository: true" (see Repository#static_repository)
#
# A whole list is one response (no resumptionToken), which suits collections of
# a few thousand records.
#
# Datestamps ("datestamp" setting):
#   uniform (default)  every record carries the same datestamp. It is the time of
#                      the build in which any record, set or deletion last changed.
#                      The build compares a hash of all records with the state.json
#                      of the published site; when nothing changed, the previous
#                      datestamp is kept. When something changed, every record gets
#                      the new datestamp, so a harvester using `from` takes the
#                      whole collection again.
#   column             each record's datestamp comes from a column of the data
#                      ("datestamp_column", default "modified"), or the build time
#                      when that column is empty.

require "cgi/escape"
require "digest"
require "json"
require "net/http"
require "uri"
require_relative "static_oai_pmh/version"
require_relative "static_oai_pmh/htaccess"

module StaticOaiPmh
  OAI_NS = "http://www.openarchives.org/OAI/2.0/"
  SCHEMA_LOCATION = "http://www.openarchives.org/OAI/2.0/ http://www.openarchives.org/OAI/2.0/OAI-PMH.xsd"
  DC_OPEN = '<oai_dc:dc xmlns:oai_dc="http://www.openarchives.org/OAI/2.0/oai_dc/" ' \
            'xmlns:dc="http://purl.org/dc/elements/1.1/" ' \
            'xsi:schemaLocation="http://www.openarchives.org/OAI/2.0/oai_dc/ http://www.openarchives.org/OAI/2.0/oai_dc.xsd">'
  DEFAULT_DIR = "oai-static"
  STATE_FILE = "state.json"
  ENDPOINT_FILE = "endpoint.json"
  STATIC_REPOSITORY_FILE = "static-repository.xml"
  STATIC_REPOSITORY_NS = "http://www.openarchives.org/OAI/2.0/static-repository"
  STATIC_REPOSITORY_MAX = 5000
  ERRORS_FOR_APACHE = Htaccess::ERRORS

  # The 15 Dublin Core elements, each from the CollectionBuilder-CSV column of the same name
  DEFAULT_DC = %w[title creator subject description publisher contributor date type
                  format identifier source language relation coverage rights].map { |e| [e, [e]] }.freeze

  # Values written as Markdown links in the CSV: [label](uri) or <uri>
  LINK = /\A\[(.*)\]\((\S+)\)\z/m
  AUTOLINK = /\A<(\S+)>\z/

  Format = Struct.new(:prefix, :schema, :namespace, :block)

  @formats = {}
  @row_hooks = []

  class << self
    attr_reader :formats, :row_hooks

    # Add a metadata format, or replace one (including the built-in oai_dc).
    # The block receives (record, helper) and returns the XML that goes inside <metadata>.
    # record[:row] is the CSV row; helper offers values, x, attr, dc_value, uri_value.
    def register_format(prefix, schema:, namespace:, &block)
      raise ArgumentError, "register_format needs a block" unless block

      @formats[prefix.to_s] = Format.new(prefix.to_s, schema, namespace, block)
    end

    # Change each data row before it is used (for example to add a derived column).
    # The block receives (row, config) and returns the row to use.
    def on_row(&block)
      @row_hooks << block
    end

    # [uri, label] for a URI value, nil for a literal
    def uri_value(value)
      if (m = LINK.match(value)) then [m[2], m[1]]
      elsif (m = AUTOLINK.match(value)) then [m[1], nil]
      end
    end
  end

  register_format("oai_dc", schema: "http://www.openarchives.org/OAI/2.0/oai_dc.xsd",
                            namespace: "http://www.openarchives.org/OAI/2.0/oai_dc/") do |record, h|
    h.oai_dc(record[:row])
  end

  # Builds every response file from the data rows.
  class Repository
    attr_reader :config, :now, :datestamp

    # Messages about records the optional static-repository.xml cannot represent;
    # filled by #files
    def warnings
      @warnings ||= []
    end

    # config: the `static_oai_pmh:` settings (string keys) plus "base_url"
    # rows, deleted, sets: arrays of hashes (string keys)
    # previous: the parsed state.json of the published site, or nil
    def initialize(config:, rows:, deleted: [], sets: [], previous: nil, now: Time.now.utc)
      @config = config
      @now = now.utc.strftime("%Y-%m-%dT%H:%M:%SZ")
      @sep = config["separator"] || ";"
      @mode = (config["datestamp"] || "uniform").to_s
      raise ArgumentError, "datestamp must be uniform or column, not #{@mode}" unless %w[uniform column].include?(@mode)

      @prefix = config["identifier_prefix"].to_s
      @sets = sets
      @formats = StaticOaiPmh.formats.merge(config_formats)
      rows = rows.select { |r| present?(r["objectid"]) || present?(r[id_column]) }
      skip = Array(config["skip_rows_with"]).map(&:to_s)
      rows = rows.reject { |r| skip.any? { |c| present?(r[c]) } } # e.g. parentid: child rows of a compound object
      rows = rows.map { |r| StaticOaiPmh.row_hooks.reduce(r.to_h) { |acc, hook| hook.call(acc, config) } }
      @records = rows.map { |r| record_entry(r) } + deleted.map { |r| deleted_entry(r) }
      @records.sort_by! { |r| r[:id_sort] }
      @metadata = {}
      @records.each do |r|
        next if r[:deleted]

        @formats.each_value { |f| @metadata[[r[:local], f.prefix]] = f.block.call(r, self) }
      end
      @hash = content_hash
      @datestamp = choose_datestamp(previous)
      @records.each { |r| r[:datestamp] = @datestamp } if uniform?
    end

    def uniform?
      @mode == "uniform"
    end

    def records
      @records
    end

    def changed?
      @changed
    end

    # { "relative/path.xml" => content }
    def files
      out = {}
      out["Identify.xml"] = response("Identify", {}, identify)
      out["ListMetadataFormats.xml"] = response("ListMetadataFormats", {}, list_formats)
      out["ListSets.xml"] = response("ListSets", {}, list_sets)
      @formats.each_value do |f|
        prefix = f.prefix
        groups = [[nil, @records]] + @sets.map { |s| [s["set_id"].to_s, @records.select { |r| r[:sets].include?(s["set_id"].to_s) }] }
        groups.each do |spec, recs|
          name = spec ? "#{prefix}/#{spec}.xml" : "#{prefix}.xml"
          args = { "metadataPrefix" => prefix }
          args["set"] = spec if spec
          if recs.empty?
            %w[ListRecords ListIdentifiers].each do |verb|
              out["#{verb}/#{name}"] = error_response(verb, args, "noRecordsMatch", "No records match.")
            end
            next
          end
          out["ListRecords/#{name}"] = response("ListRecords", args, recs.map { |r| record_xml(r, prefix) }.join)
          out["ListIdentifiers/#{name}"] = response("ListIdentifiers", args, recs.map { |r| header_xml(r) }.join)
        end
        @records.each do |r|
          out["GetRecord/#{prefix}/#{r[:local]}.xml"] =
            response("GetRecord", { "identifier" => r[:identifier], "metadataPrefix" => prefix }, record_xml(r, prefix))
        end
      end
      out[STATIC_REPOSITORY_FILE] = static_repository if static_repository?
      ERRORS_FOR_APACHE.each { |code, message| out["errors/#{code}.xml"] = error_response(nil, {}, code, message) } if htaccess?
      out[STATE_FILE] = "#{JSON.pretty_generate(state)}\n"
      out[ENDPOINT_FILE] = "#{JSON.pretty_generate(endpoint)}\n"
      out
    end

    def htaccess?
      @config["htaccess"] == true
    end

    def static_repository?
      @config["static_repository"] == true
    end

    # The baseURL of the Static Repository (spec 2 "Static Repository base URL"): the
    # gateway URL, one "/", then the Static Repository URL without its "http://".
    # Without a gateway there is no such URL, so the endpoint's own base URL is
    # written (the file is then not registrable with any gateway).
    def static_base_url
      url = @config["static_repository_url"].to_s
      gateway = @config["static_repository_gateway"].to_s
      return @config["base_url"] if url.empty? || gateway.empty?

      "#{gateway.chomp('/')}/#{url.sub(%r{\A[A-Za-z][A-Za-z0-9+.-]*://}, '')}"
    end

    # One XML file in the format of the "OAI Static Repository" guideline (2004-04-23):
    # Identify, ListMetadataFormats and one ListRecords per metadata format. It has no
    # sets, no deleted records, and only YYYY-MM-DD datestamps (spec 3.1, 3.2).
    def static_repository
      recs = @records.reject { |r| r[:deleted] }
      skipped = @records.size - recs.size
      warnings << "static-repository.xml cannot hold deleted records (spec 3.2); #{skipped} left out" if skipped.positive?
      warnings << "static-repository.xml cannot express sets (spec 3.2); #{@sets.size} sets left out" unless @sets.empty?
      warnings << "static-repository.xml has #{recs.size} records; the specification targets 1-#{STATIC_REPOSITORY_MAX}" if recs.size > STATIC_REPOSITORY_MAX
      warnings << "static-repository.xml has no records; the specification targets 1-#{STATIC_REPOSITORY_MAX}" if recs.empty?
      warnings << "static-repository.xml needs admin_email (Identify requires adminEmail)" if Array(@config["admin_email"]).empty?
      if @config["static_repository_gateway"].to_s.empty?
        warnings << "static_repository_gateway is not set: baseURL is the endpoint's own URL, " \
                    "so a gateway will not accept static-repository.xml (spec 3.2, 3.3)"
      end
      lists = @formats.each_value.map do |f|
        %(  <ListRecords metadataPrefix="#{attr(f.prefix)}">\n#{recs.map { |r| "    #{record_xml(r, f.prefix, static: true)}\n" }.join}  </ListRecords>\n)
      end.join
      <<~XML
        <?xml version="1.0" encoding="UTF-8"?>
        <Repository xmlns="#{STATIC_REPOSITORY_NS}" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xsi:schemaLocation="#{STATIC_REPOSITORY_NS} #{STATIC_REPOSITORY_NS}.xsd">
          #{static_identify(recs)}
          <ListMetadataFormats>#{list_formats(ns: true)}</ListMetadataFormats>
        #{lists.chomp}
        </Repository>
      XML
    end

    # Apache rules (mod_rewrite) that do what functions/oai.js does; written at the site root
    def htaccess
      Htaccess.new(formats: @formats.keys, identifier_prefix: @prefix, datestamp: (uniform? ? @datestamp : nil),
                   dir: (@config["dir"] || DEFAULT_DIR).to_s.gsub(%r{\A/+|/+\z}, ""),
                   path: htaccess_path, root: @config["htaccess_root"].to_s).render
    end

    def state
      { "version" => 1, "datestamp_mode" => @mode, "datestamp" => (uniform? ? @datestamp : nil),
        "hash" => @hash, "records" => @records.size }
    end

    # What functions/oai.js needs to answer requests
    def endpoint
      { "base_url" => @config["base_url"], "identifier_prefix" => @prefix,
        "formats" => @formats.keys, "datestamp" => (uniform? ? @datestamp : nil) }
    end

    # ---- helpers for format blocks ----

    def values(row, cols)
      Array(cols).flat_map { |c| row[c].to_s.split(@sep).reject { |v| v.strip.empty? } }
    end

    def x(text)
      CGI.escapeHTML(text.to_s).gsub("&#39;", "'").gsub("\r", "&#13;")
    end

    def attr(text)
      x(text).gsub("\n", "&#10;")
    end

    def uri_value(value)
      StaticOaiPmh.uri_value(value)
    end

    # [label](uri) becomes <dc:x xsi:type="dcterms:URI" title="label">uri</dc:x>
    def dc_value(element, value, lang = nil)
      lang_attr = lang ? %( xml:lang="#{lang}") : ""
      if (uri, label = uri_value(value))
        title = label ? %( title="#{attr(label.strip)}") : ""
        "<dc:#{element}#{lang_attr} xsi:type=\"dcterms:URI\"#{title}>#{x(uri)}</dc:#{element}>"
      else
        "<dc:#{element}#{lang_attr}>#{x(value)}</dc:#{element}>"
      end
    end

    # The "dc" setting: a list of { element => spec }, in output order (see mapping_values).
    # An element may appear more than once. A column ending in _xx (two letters)
    # gives xml:lang="xx". Within one entry, a value already written from an earlier
    # column is not repeated.
    def oai_dc(row)
      body = dc_mapping.map do |element, spec|
        written = mapping_values(row, spec).map { |v, col| [dc_value(element, v, col.to_s[/_([a-z]{2})\z/, 1]), col] }
        skip_repeats(written)
      end.join
      "#{DC_OPEN}#{body}</oai_dc:dc>"
    end

    # A format defined in the "formats" setting: flat elements in one namespace.
    def mapped_format(row, prefix, conf)
      ns = (conf["xmlns_prefix"] || prefix).to_s
      root = (conf["root"] || prefix).to_s
      body = mapping(conf["elements"]).map do |element, spec|
        skip_repeats(mapping_values(row, spec).map { |v, col| ["<#{ns}:#{element}>#{x(v)}</#{ns}:#{element}>", col] })
      end.join
      %(<#{ns}:#{root} xmlns:#{ns}="#{attr(conf['namespace'])}" ) +
        %(xsi:schemaLocation="#{attr(conf['namespace'])} #{attr(conf['schema'])}">#{body}</#{ns}:#{root}>)
    end

    # The values of one mapping entry, as [value, column] pairs. A spec is a list of
    # columns, or a hash:
    #   columns:  [a, b]      the values of these columns, in order
    #   exclude:  "^omeka-"   leave out values matching this regular expression
    #   first:    true        only the first value
    #   value:    raw | label | uri | year
    #             label: a Markdown link gives its label (a link without one is left out)
    #             uri:   a Markdown link gives its URI
    #             year:  the part before the first "-", when it is a number of 3+ digits
    #   prefix:   "Note: "    text put before each value
    #   template: "https://example.org/items/{objectid}"
    #             one value; {column} is the first value of that column, and nothing
    #             is written when one of them is empty
    def mapping_values(row, spec)
      spec = spec.is_a?(Hash) ? spec : { "columns" => Array(spec) }
      out = if spec["template"]
              t = render_template(spec["template"].to_s, row)
              t ? [[t, nil]] : []
            else
              Array(spec["columns"]).map(&:to_s).flat_map { |c| values(row, c).map { |v| [v, c] } }
            end
      if spec["exclude"]
        re = Regexp.new(spec["exclude"].to_s)
        out = out.reject { |v, _| v.match?(re) }
      end
      out = out.first(1) if spec["first"]
      out = out.filter_map do |v, c|
        v = transform(v, spec["value"].to_s)
        v && ["#{spec['prefix']}#{v}", c]
      end
      out
    end

    private

    def present?(value)
      !value.to_s.strip.empty?
    end

    def id_column
      @config["identifier_column"] || "objectid"
    end

    def dc_mapping
      @dc_mapping ||= @config["dc"].nil? ? DEFAULT_DC : mapping(@config["dc"])
    end

    # a list of { element => spec } as [[element, spec], ...]
    def mapping(raw)
      Array(raw).flat_map { |entry| entry.map { |element, spec| [element.to_s, spec] } }
    end

    def config_formats
      (@config["formats"] || {}).to_h do |prefix, conf|
        prefix = prefix.to_s
        %w[namespace schema elements].each do |k|
          raise ArgumentError, "formats.#{prefix} needs #{k}" if conf[k].nil?
        end
        [prefix, Format.new(prefix, conf["schema"], conf["namespace"],
                            ->(record, h) { h.mapped_format(record[:row], prefix, conf) })]
      end
    end

    # Join the written values of one entry, leaving out a value already written from
    # an earlier column (a value repeated within one column is kept, as in the data).
    def skip_repeats(written)
      seen = []
      written.chunk_while { |a, b| a[1] == b[1] }.flat_map do |group|
        out = group.map(&:first).reject { |w| seen.include?(w) }
        seen += out
        out
      end.join
    end

    def render_template(template, row)
      missing = false
      text = template.gsub(/\{([^{}]+)\}/) do
        v = row[Regexp.last_match(1)].to_s.split(@sep).map(&:strip).reject(&:empty?).first
        missing = true unless v
        v.to_s
      end
      missing ? nil : text
    end

    def transform(value, mode)
      case mode
      when "", "raw" then value
      when "label"
        uri, label = uri_value(value)
        uri ? label : value
      when "uri" then uri_value(value)&.first || value
      when "year"
        year = value.strip.split("-", 2).first.to_s
        year.match?(/\A\d+\z/) && year.to_i >= 100 ? year : nil
      else raise ArgumentError, "value must be raw, label, uri or year, not #{mode}"
      end
    end

    def local_id(row)
      id = row[id_column].to_s.strip
      id.empty? ? row["objectid"].to_s.strip : id
    end

    def id_sort(local)
      local.match?(/\A\d+\z/) ? [0, local.to_i, local] : [1, 0, local]
    end

    def column_datestamp(value)
      present?(value) ? value.strip : @now
    end

    def record_entry(row)
      local = local_id(row)
      { local: local, identifier: "#{@prefix}#{local}", row: row,
        datestamp: column_datestamp(row[@config["datestamp_column"] || "modified"]),
        sets: values(row, @config["set_column"] || "item_sets"), id_sort: id_sort(local) }
    end

    def deleted_entry(row)
      local = local_id(row)
      { local: local, identifier: "#{@prefix}#{local}", deleted: true,
        datestamp: column_datestamp(row["deleted"]),
        sets: values(row, @config["set_column"] || "item_sets"), id_sort: id_sort(local) }
    end

    # Everything a harvester sees except datestamps and responseDate
    def content_hash
      d = Digest::SHA256.new
      d << list_sets << "\n" << @formats.keys.join(",") << "\n"
      @records.each do |r|
        d << r[:identifier] << "\t" << (r[:deleted] ? "deleted" : "") << "\t" << r[:sets].join(",") << "\n"
        @formats.each_key { |p| d << @metadata[[r[:local], p]].to_s << "\n" }
      end
      d.hexdigest
    end

    def choose_datestamp(previous)
      unless uniform?
        @changed = true
        return nil
      end

      if previous.is_a?(Hash) && previous["hash"] == @hash && previous["datestamp_mode"] == "uniform" &&
         previous["datestamp"].to_s.match?(/\A\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ\z/)
        @changed = false
        previous["datestamp"]
      else
        @changed = true
        @now
      end
    end

    # the path of the endpoint below the site root: the path of base_url without htaccess_root
    def htaccess_path
      path = URI(@config["base_url"].to_s).path.to_s.gsub(%r{\A/+|/+\z}, "")
      root = @config["htaccess_root"].to_s.gsub(%r{\A/+|/+\z}, "")
      path = path.delete_prefix(root).delete_prefix("/") if !root.empty? && path.start_with?(root)
      path.empty? ? "oai" : path
    end

    # verb nil: a static error file, whose request element carries no arguments
    def request_attrs(verb, args)
      return "" if verb.nil?

      { "verb" => verb }.merge(args).map { |k, v| %( #{k}="#{attr(v)}") }.join
    end

    def envelope(verb, args, inner)
      <<~XML
        <?xml version="1.0" encoding="UTF-8"?>
        <OAI-PMH xmlns="#{OAI_NS}" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xsi:schemaLocation="#{SCHEMA_LOCATION}">
          <responseDate>#{@now}</responseDate>
          <request#{request_attrs(verb, args)}>#{x(@config['base_url'])}</request>
          #{inner}
        </OAI-PMH>
      XML
    end

    def response(verb, args, body)
      envelope(verb, args, "<#{verb}>#{body}</#{verb}>")
    end

    def error_response(verb, args, code, message)
      envelope(verb, args, %(<error code="#{code}">#{x(message)}</error>))
    end

    def identify
      earliest = @records.map { |r| r[:datestamp] }.min || @now
      "<repositoryName>#{x(@config['repository_name'])}</repositoryName>" \
        "<baseURL>#{x(@config['base_url'])}</baseURL><protocolVersion>2.0</protocolVersion>" \
        "#{Array(@config['admin_email']).map { |e| "<adminEmail>#{x(e)}</adminEmail>" }.join}" \
        "<earliestDatestamp>#{earliest}</earliestDatestamp><deletedRecord>persistent</deletedRecord>" \
        "<granularity>YYYY-MM-DDThh:mm:ssZ</granularity>#{identifier_description}"
    end

    def identifier_description
      repo_id = @prefix.split(":")[1]
      '<description><oai-identifier xmlns="http://www.openarchives.org/OAI/2.0/oai-identifier" ' \
        'xsi:schemaLocation="http://www.openarchives.org/OAI/2.0/oai-identifier http://www.openarchives.org/OAI/2.0/oai-identifier.xsd">' \
        "<scheme>oai</scheme><repositoryIdentifier>#{x(repo_id)}</repositoryIdentifier><delimiter>:</delimiter>" \
        "<sampleIdentifier>#{x(@prefix)}#{x(@records.first ? @records.first[:local] : '1')}</sampleIdentifier></oai-identifier></description>"
    end

    # Identify for the static repository: the children are in the OAI-PMH namespace
    # (oai: prefix), and the values the specification fixes are written as it requires
    def static_identify(recs)
      earliest = recs.map { |r| r[:datestamp].to_s[0, 10] }.min || @now[0, 10]
      "<Identify xmlns:oai=\"#{OAI_NS}\">" \
        "<oai:repositoryName>#{x(@config['repository_name'])}</oai:repositoryName>" \
        "<oai:baseURL>#{x(static_base_url)}</oai:baseURL><oai:protocolVersion>2.0</oai:protocolVersion>" \
        "#{Array(@config['admin_email']).map { |e| "<oai:adminEmail>#{x(e)}</oai:adminEmail>" }.join}" \
        "<oai:earliestDatestamp>#{earliest}</oai:earliestDatestamp><oai:deletedRecord>no</oai:deletedRecord>" \
        "<oai:granularity>YYYY-MM-DD</oai:granularity>#{identifier_description.gsub('<description>', '<oai:description>').gsub('</description>', '</oai:description>')}</Identify>"
    end

    # ns: each metadataFormat declares the OAI-PMH namespace itself (inside the static repository file)
    def list_formats(ns: false)
      open = ns ? %(<metadataFormat xmlns="#{OAI_NS}">) : "<metadataFormat>"
      @formats.each_value.map do |f|
        "#{open}<metadataPrefix>#{f.prefix}</metadataPrefix><schema>#{f.schema}</schema>" \
          "<metadataNamespace>#{f.namespace}</metadataNamespace></metadataFormat>"
      end.join
    end

    def list_sets
      @list_sets ||= @sets.map do |s|
        desc = values(s, "description").map { |v| dc_value("description", v) }.join
        desc_xml = desc.empty? ? "" : "<setDescription>#{DC_OPEN}#{desc}</oai_dc:dc></setDescription>"
        "<set><setSpec>#{x(s['set_id'])}</setSpec><setName>#{x(s['name'])}</setName>#{desc_xml}</set>"
      end.join
    end

    # static: the header of a static repository (YYYY-MM-DD datestamp, no setSpec)
    def header_xml(r, static: false)
      return "<header><identifier>#{x(r[:identifier])}</identifier><datestamp>#{x(r[:datestamp].to_s[0, 10])}</datestamp></header>" if static

      status = r[:deleted] ? ' status="deleted"' : ""
      "<header#{status}><identifier>#{x(r[:identifier])}</identifier><datestamp>#{x(r[:datestamp])}</datestamp>" \
        "#{r[:sets].map { |s| "<setSpec>#{x(s)}</setSpec>" }.join}</header>"
    end

    def record_xml(r, prefix, static: false)
      return "<record>#{header_xml(r)}</record>" if r[:deleted]

      # inside static-repository.xml the default namespace is the static repository's
      open = static ? %(<record xmlns="#{OAI_NS}">) : "<record>"
      "#{open}#{header_xml(r, static: static)}<metadata>#{@metadata[[r[:local], prefix]]}</metadata></record>"
    end
  end

  # The state.json of the previous build: "live" (fetched from the published site),
  # "none", or a local directory that holds a copy of the published <dir>/.
  # The environment variable OAI_PMH_PREVIOUS overrides the setting.
  module Previous
    module_function

    def load(setting, live_url:, logger: nil)
      setting = ENV["OAI_PMH_PREVIOUS"] if ENV["OAI_PMH_PREVIOUS"] && !ENV["OAI_PMH_PREVIOUS"].empty?
      case setting.to_s
      when "none", "false" then nil
      when "", "live" then fetch(live_url, logger)
      else read(File.join(setting.to_s, STATE_FILE), logger)
      end
    end

    def read(path, logger)
      return nil unless File.file?(path)

      JSON.parse(File.read(path))
    rescue JSON::ParserError
      logger&.warn("OAI-PMH:", "could not parse #{path}")
      nil
    end

    def fetch(url, logger, limit = 3)
      return nil if url.nil? || url.empty?

      uri = URI(url)
      http = Net::HTTP.new(uri.host, uri.port)
      http.use_ssl = uri.scheme == "https"
      http.open_timeout = 10
      http.read_timeout = 20
      res = http.request(Net::HTTP::Get.new(uri.request_uri))
      case res
      when Net::HTTPSuccess then JSON.parse(res.body)
      when Net::HTTPRedirection
        limit.positive? ? fetch(URI.join(url, res["location"]).to_s, logger, limit - 1) : nil
      else
        logger&.info("OAI-PMH:", "no previous state at #{url} (HTTP #{res.code}); records get a new datestamp")
        nil
      end
    rescue StandardError => e
      logger&.info("OAI-PMH:", "no previous state at #{url} (#{e.class}); records get a new datestamp")
      nil
    end
  end
end
