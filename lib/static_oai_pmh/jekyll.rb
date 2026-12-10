# frozen_string_literal: true

require "jekyll"
require_relative "../static_oai_pmh"

module StaticOaiPmh
  # Jekyll / CollectionBuilder glue. Settings: `static_oai_pmh:` in _config.yml.
  module Jekyll
    module_function

    def config(site)
      raw = site.config["static_oai_pmh"]
      raw.is_a?(Hash) ? raw : {}
    end

    def site_base(site)
      "#{site.config['url'].to_s.chomp('/')}#{site.config['baseurl'].to_s.chomp('/')}"
    end

    def run(site)
      cfg = config(site)
      return if cfg["enabled"] == false
      return unless ::Jekyll.env == "production" || cfg["always"] == true

      dir = (cfg["dir"] || DEFAULT_DIR).to_s.gsub(%r{\A/+|/+\z}, "")
      cfg = cfg.merge(
        "dir" => dir,
        "base_url" => cfg["base_url"] || "#{site_base(site)}/oai",
        "static_repository_url" => cfg["static_repository_url"] || "#{site_base(site)}/#{dir}/#{STATIC_REPOSITORY_FILE}",
        "htaccess_root" => cfg["htaccess_root"] || URI(site_base(site)).path.to_s,
        "repository_name" => cfg["repository_name"] || site.config["title"],
        "separator" => cfg["separator"] || site.config["metadata-separator"] || ";"
      )
      rows = site.data[cfg["data"] || site.config["metadata"]] || []
      deleted = cfg["deleted"] ? (site.data[cfg["deleted"]] || []) : []
      sets = cfg["sets"] ? (site.data[cfg["sets"]] || []) : []
      uniform = (cfg["datestamp"] || "uniform").to_s == "uniform"
      previous = uniform ? Previous.load(cfg["previous"], live_url: "#{site_base(site)}/#{dir}/#{STATE_FILE}", logger: ::Jekyll.logger) : nil

      repo = Repository.new(config: cfg, rows: rows, deleted: deleted, sets: sets, previous: previous)
      repo.files.each { |path, content| add(site, dir, path, content) }
      add(site, "", ".htaccess", repo.htaccess) if repo.htaccess?
      note = if !uniform then "datestamps from the data"
             elsif repo.changed? then "changed: every record has the new datestamp #{repo.datestamp}"
             else "unchanged: datestamp #{repo.datestamp} kept"
             end
      note += "; with #{STATIC_REPOSITORY_FILE}" if repo.static_repository?
      ::Jekyll.logger.info "OAI-PMH:", "#{repo.records.size} records, #{sets.size} sets -> #{dir}/ (#{note})"
      repo.warnings.each { |w| ::Jekyll.logger.warn "OAI-PMH:", w }
    end

    def add(site, dir, path, content)
      sub = [dir, File.dirname(path)].reject { |d| d.empty? || d == "." }
      page = ::Jekyll::PageWithoutAFile.new(site, site.source, File.join(*sub), File.basename(path))
      page.content = content
      page.data["layout"] = nil
      page.data["sitemap"] = false
      site.pages << page
    end
  end

  class Generator < ::Jekyll::Generator
    safe true
    priority :low

    def generate(site)
      StaticOaiPmh::Jekyll.run(site)
    end
  end
end
