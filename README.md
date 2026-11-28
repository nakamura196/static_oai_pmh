# static_oai_pmh

OAI-PMH 2.0 for static [Jekyll](https://jekyllrb.com/) and [CollectionBuilder](https://collectionbuilder.github.io/) sites. Every response a harvester can ask for is written as a file at build time; a small Cloudflare Pages Function answers `/oai?verb=...` with the matching file. No server software, no database, and no state committed to the repository.

[日本語](README.ja.md)

## What it writes

Under `_site/oai-static/` (production builds only):

| File | Answers |
| --- | --- |
| `Identify.xml`, `ListMetadataFormats.xml`, `ListSets.xml` | the verbs of the same name |
| `ListRecords/<prefix>.xml`, `ListRecords/<prefix>/<setSpec>.xml` | `ListRecords` (whole list, or one set) |
| `ListIdentifiers/<prefix>.xml`, `ListIdentifiers/<prefix>/<setSpec>.xml` | `ListIdentifiers` |
| `GetRecord/<prefix>/<local id>.xml` | `GetRecord` |
| `endpoint.json` | settings for `functions/oai.js` |
| `state.json` | the datestamp and a hash of the records, read by the next build |

A whole list is one response (no `resumptionToken`). This suits collections of a few thousand records.

## Datestamps

**`datestamp: uniform` (default).** Every record carries the same datestamp: the time of the build in which any record, set or deletion last changed. At build time the gem computes a hash of everything a harvester sees (except datestamps), and compares it with `state.json` of the published site:

- unchanged: the previous datestamp is kept, so a harvester asking `from=<last harvest>` gets `noRecordsMatch`;
- changed: every record gets the new datestamp, so the harvester takes the whole collection again.

This is allowed by the protocol (a datestamp may change whenever a record may have changed), and because all datestamps are equal, `functions/oai.js` applies `from` and `until` exactly. CI builds start from a fresh checkout; the previous state is fetched from the live site, as in [static_resourcesync](https://github.com/nakamura196/static_resourcesync). If it cannot be fetched (first publication, a site behind a password), the records get a new datestamp, which is the safe side.

**`datestamp: column`.** Each record's datestamp comes from a column (`datestamp_column`, default `modified`), or the build time when empty. `from` and `until` are then checked for syntax only and the whole list is returned.

## Installation

`Gemfile`:

```ruby
group :jekyll_plugins do
  gem "static_oai_pmh", git: "https://github.com/nakamura196/static_oai_pmh.git", require: "static_oai_pmh/jekyll"
end
```

Copy [`functions/oai.js`](functions/oai.js) to `functions/oai.js` in the site repository (Cloudflare Pages). It needs no editing.

`_config.yml` (only `identifier_prefix` is required):

```yaml
static_oai_pmh:
  identifier_prefix: "oai:example.org:"
  admin_email: someone@example.org
  # base_url: https://example.org/oai     # default: url + baseurl + /oai
  # repository_name: ...                   # default: title
  # data: metadata-file                    # default: the `metadata` setting
  # identifier_column: objectid            # local part of the OAI identifier
  # sets: my-sets        # data file with set_id, name, description
  # set_column: item_sets                  # column listing a record's set_ids
  # deleted: my-deleted  # data file of deleted records (objectid or identifier_column, deleted = datestamp)
  # datestamp: uniform                     # or column
  # previous: live                         # live, none, or a directory with a copy of the published oai-static/
  # dir: oai-static
  # dc:                                    # oai_dc mapping, in output order (default: the 15 DC elements from same-name columns)
  #   - title: [title]
  #   - creator: [creator_ja, creator_en]  # a column ending in _xx gives xml:lang="xx"
```

Values written as Markdown links (`[label](uri)` or `<uri>`) become `xsi:type="dcterms:URI"` with the label as `title`.

`OAI_PMH_PREVIOUS=none` (or a directory) overrides `previous` for local testing.

## More formats

Add a Ruby file to `_plugins/`:

```ruby
StaticOaiPmh.register_format("mods", schema: "http://www.loc.gov/standards/mods/v3/mods-3-7.xsd",
                                     namespace: "http://www.loc.gov/mods/v3") do |record, h|
  title = h.values(record[:row], "title").first
  %(<mods xmlns="http://www.loc.gov/mods/v3"><titleInfo><title>#{h.x(title)}</title></titleInfo></mods>)
end

# derived columns, available to every format and to the dc mapping
StaticOaiPmh.on_row { |row, config| row.merge("uri" => "<https://example.org/items/#{row['objectid']}>") }
```

`register_format("oai_dc", ...)` replaces the built-in oai_dc.

## Development

```sh
bundle install
bundle exec rake test
```

## License

MIT
