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
| `errors/<code>.xml` | error responses (only with `htaccess: true`) |

A whole list is one response (no `resumptionToken`). This suits collections of a few thousand records.

## Apache (`.htaccess`) instead of Cloudflare

On a plain Apache server (a rental/shared host) there is no place for `functions/oai.js`. With `htaccess: true` the gem also writes a `.htaccess` at the site root. Its `mod_rewrite` rules do what `functions/oai.js` does, by reading the query string: no PHP, no program. `functions/oai.js` is unchanged and still works on Cloudflare Pages.

```yaml
static_oai_pmh:
  identifier_prefix: "oai:example.org:"
  htaccess: true
  # htaccess_root: /sub     # default: the path of url + baseurl; see below
```

Upload the whole `_site/` (including `.htaccess`) and `/oai?verb=Identify` answers.

Requirements and assumptions:

- `mod_rewrite` is enabled, and the host allows `.htaccess` to use it (`AllowOverride FileInfo`, or `All`). Most shared hosts do.
- The site is served from `DOCUMENT_ROOT` plus `htaccess_root` (the path of `url` + `baseurl`, for example `/sub`). The rules check that a record or set file exists with `%{DOCUMENT_ROOT}<htaccess_root>/oai-static/...`, so set `htaccess_root` if the files live elsewhere.
- The endpoint is the path of `base_url` (default `/oai`, with or without a trailing slash), relative to `htaccess_root`.
- The rules are wrapped in `# BEGIN static_oai_pmh` / `# END static_oai_pmh`. A site cannot have its own `.htaccess` at the root and this one at once; copy the block into yours by hand if you need both. `AddType`/`AddCharset` serve every `.xml` of the site as `text/xml; charset=utf-8`.

What is checked, in the order of `functions/oai.js`: repeated arguments, unknown verb (`badVerb`), arguments the verb does not allow, `resumptionToken` (`badResumptionToken`), missing required arguments, bad `from`/`until` (syntax, different granularity, `from` later than `until`), unknown `metadataPrefix` (`cannotDisseminateFormat`), unknown identifier (`idDoesNotExist`), unknown or empty set (`noRecordsMatch`). Arguments may come in any order, and identifiers may be percent-encoded (`oai%3Aexample.org%3A1`). `noSetHierarchy` does not apply (sets are flat).

With `datestamp: uniform` the build datestamp is written into the rules, and `from`/`until` are compared with it exactly (`noRecordsMatch`), as `functions/oai.js` does. With `datestamp: column` they are checked for syntax only and the whole list is returned, as in `functions/oai.js`.

Limitations:

- Every static response, errors included, carries the `responseDate` of the build. Error responses cannot repeat the request arguments in `<request>`.
- No `resumptionToken` (a whole list is one response), and POST requests are not supported (the rules read only the query string).
- Repeated or illegal arguments are detected with regular expressions on the raw query string; unusual encodings of argument names are not decoded.
- GitHub Pages cannot serve OAI-PMH this way: it ignores the query string and runs no rewrite rules. Use Cloudflare Pages (`functions/oai.js`) or Apache.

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
  # skip_rows_with: [parentid]            # leave out rows with a value in these columns (CollectionBuilder child objects)
  # sets: my-sets        # data file with set_id, name, description
  # set_column: item_sets                  # column listing a record's set_ids
  # deleted: my-deleted  # data file of deleted records (objectid or identifier_column, deleted = datestamp)
  # datestamp: uniform                     # or column
  # previous: live                         # live, none, or a directory with a copy of the published oai-static/
  # dir: oai-static
  # htaccess: true                         # also write an Apache .htaccess (see "Apache")
  # htaccess_root: /sub                    # default: the path of url + baseurl
  # static_repository: true                # also write oai-static/static-repository.xml (see "OAI Static Repository")
  # static_repository_gateway: https://gateway.example.org/oai   # URL of the Static Repository Gateway
  # dc:                                    # oai_dc mapping, in output order (default: the 15 DC elements from same-name columns)
  #   - title: [title]
  #   - creator: [creator_ja, creator_en]  # a column ending in _xx gives xml:lang="xx"
  # formats:                               # more formats, written as mappings (see "More formats")
```

Values written as Markdown links (`[label](uri)` or `<uri>`) become `xsi:type="dcterms:URI"` with the label as `title`.

`OAI_PMH_PREVIOUS=none` (or a directory) overrides `previous` for local testing.

## OAI Static Repository

```yaml
static_oai_pmh:
  static_repository: true
  static_repository_gateway: https://gateway.example.org/oai
```

This also writes `oai-static/static-repository.xml`, one file that follows the OAI guideline [Specification for an OAI Static Repository and an OAI Static Repository Gateway](https://www.openarchives.org/OAI/2.0/guidelines-static-repository.htm) (2004-04-23). It holds `Identify`, `ListMetadataFormats` and one `ListRecords` per metadata format, and its records are the same XML as in the other files. It validates against the official [static-repository.xsd](http://www.openarchives.org/OAI/2.0/static-repository.xsd).

The file is for registering the site with a Static Repository Gateway (a service that answers OAI-PMH requests on behalf of such files). Ordinary harvesters keep using `/oai?verb=...` (the Cloudflare Pages function or the `.htaccess` router); they do not need this file. Public gateways appear to be inactive; this has not been verified, and the file has not been tested against a running gateway.

What the format cannot hold, and what is written instead:

- **Sets** are left out (no `setSpec` in the headers, section 3.2). A warning is logged when `sets` is configured.
- **Deleted records** are left out and `deletedRecord` is `no` (section 3.2). A warning is logged when `deleted` lists any.
- **Datestamps** are cut to `YYYY-MM-DD` and `granularity` is `YYYY-MM-DD` (section 3.2).
- **Size:** the format targets 1 to 5000 records (section 1). A warning is logged outside that range; the file is still written.
- **MIME type:** a Static Repository must be served as `text/xml` (section 3.2). The generated `.htaccess` does this on Apache; check what your host sends for `.xml` files (Cloudflare Pages may send `application/xml`).

`baseURL` must equal the Static Repository base URL: the gateway URL, a `/`, and the file's own URL without `https://` (section 2). With `static_repository_gateway: https://gateway.example.org/oai` and a site at `https://example.org`, it is `https://gateway.example.org/oai/example.org/oai-static/static-repository.xml`. Register the file with `https://gateway.example.org/oai?initiate=https://example.org/oai-static/static-repository.xml` (section 3.3). When `static_repository_gateway` is not set, no such URL exists, so the file's `baseURL` is the site's own `/oai` endpoint and a warning is logged: a gateway will not accept the file until the setting is added. `static_repository_url` overrides the file's own URL (for example behind a proxy). `admin_email` is required by the format.

## Mappings

Each entry of `dc:` (and of `elements:` below) is `element: spec`, in output order; an element may appear more than once. A spec is a list of columns, or a hash:

| Key | Meaning |
| --- | --- |
| `columns: [a, b]` | the values of these columns, in order (multiple values split by the separator) |
| `exclude: "^omeka-"` | leave out values matching this regular expression |
| `first: true` | only the first value |
| `value: label` | a Markdown link gives its label (a link without a label is left out) |
| `value: uri` | a Markdown link gives its URI |
| `value: year` | the part before the first `-`, when it is a number of three or more digits |
| `prefix: "Note: "` | text put before each value |
| `template: "https://example.org/items/{objectid}"` | one value; `{column}` is the first value of that column, and nothing is written when one of them is empty |

Within one entry, a value already written from an earlier column is not repeated; a value repeated within one column is kept, as in the data.

## More formats

A format with flat elements in one namespace can be written in `_config.yml`, with no code:

```yaml
static_oai_pmh:
  formats:
    curation:
      namespace: http://www.openarchives.org/OAI/2.0/curation/
      schema: http://www.openarchives.org/OAI/2.0/curation.xsd
      # root: curation            # root element (default: the prefix)
      # xmlns_prefix: curation    # namespace prefix of the elements (default: the prefix)
      elements:
        - title: {columns: [title], first: true}
        - issued: {columns: [date], first: true}
        - year: {columns: [date], first: true, value: year}
        - relation: {template: "https://example.org/s/{site}/record/{objectid}"}
        - description: {columns: [call_number], value: label, prefix: "Call Number: "}
```

This writes `<curation:curation xmlns:curation="..." xsi:schemaLocation="..."><curation:title>...</curation:title>...</curation:curation>`.

For anything else, add a Ruby file to `_plugins/`:

```ruby
StaticOaiPmh.register_format("mods", schema: "http://www.loc.gov/standards/mods/v3/mods-3-7.xsd",
                                     namespace: "http://www.loc.gov/mods/v3") do |record, h|
  title = h.values(record[:row], "title").first
  %(<mods xmlns="http://www.loc.gov/mods/v3"><titleInfo><title>#{h.x(title)}</title></titleInfo></mods>)
end

# derived columns, available to every format and to the mappings
StaticOaiPmh.on_row { |row, config| row.merge("uri" => "<https://example.org/items/#{row['objectid']}>") }
```

`register_format("oai_dc", ...)` replaces the built-in oai_dc.

## Development

```sh
bundle install
bundle exec rake test
test/apache/run.zsh      # Apache httpd in Docker, and functions/oai.js, answer the same requests
```

## License

MIT
