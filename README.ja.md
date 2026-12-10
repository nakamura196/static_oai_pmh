# static_oai_pmh

静的な [Jekyll](https://jekyllrb.com/)・[CollectionBuilder](https://collectionbuilder.github.io/) のサイトで OAI-PMH 2.0 を出すための gem です。ハーベスタが求めうる応答をすべて、組み上げの時にファイルとして書き出します。`/oai?verb=...` への応答は、小さな Cloudflare Pages Function が該当するファイルを返すだけです。サーバのソフトもデータベースも要らず、リポジトリに状態を書き込むこともありません。

[English](README.md)

## 書き出すもの

`_site/oai-static/` の下に書き出します（本番の組み上げのときだけ）。

| ファイル | 答える要求 |
| --- | --- |
| `Identify.xml`・`ListMetadataFormats.xml`・`ListSets.xml` | 同じ名前の verb |
| `ListRecords/<prefix>.xml`・`ListRecords/<prefix>/<setSpec>.xml` | `ListRecords`（全件、またはセットごと） |
| `ListIdentifiers/<prefix>.xml`・`ListIdentifiers/<prefix>/<setSpec>.xml` | `ListIdentifiers` |
| `GetRecord/<prefix>/<識別子>.xml` | `GetRecord` |
| `endpoint.json` | `functions/oai.js` が読む設定 |
| `state.json` | 更新日と、全レコードのハッシュ。次の組み上げが読む |
| `errors/<code>.xml` | エラー応答（`htaccess: true` のときだけ） |
| `static-repository.xml` | OAI Static Repository 形式の 1 ファイル（`static_repository: true` のときだけ。下を参照） |

一覧は 1 回の応答で全件を返します（`resumptionToken` は出しません）。数千件までのコレクションを想定しています。

## Cloudflare の代わりに Apache（`.htaccess`）で動かす

レンタルサーバなどの普通の Apache には、`functions/oai.js` を置く場所がありません。`htaccess: true` にすると、サイトのルートに `.htaccess` も書き出します。中身は `mod_rewrite` の規則で、`functions/oai.js` と同じ振り分けを、URL のクエリ文字列を読むだけで行います。PHP もプログラムも要りません。`functions/oai.js` は変わらず、Cloudflare Pages でもそのまま使えます。

```yaml
static_oai_pmh:
  identifier_prefix: "oai:example.org:"
  htaccess: true
  # htaccess_root: /sub     # 既定: url + baseurl のパス。下を参照
```

`_site/` を（`.htaccess` ごと）アップロードすれば、`/oai?verb=Identify` に答えます。

必要なものと前提:

- `mod_rewrite` が有効で、`.htaccess` から使えること（`AllowOverride FileInfo` または `All`）。多くの共用サーバは満たしています
- サイトが `DOCUMENT_ROOT` に `htaccess_root`（`url` + `baseurl` のパス。例: `/sub`）を足した場所から配られていること。レコードやセットのファイルがあるかを `%{DOCUMENT_ROOT}<htaccess_root>/oai-static/...` で確かめるためです。ファイルの置き場所が違うときは `htaccess_root` を設定します
- 入口は `base_url` のパス（既定は `/oai`。末尾の `/` はあってもなくても可）を、`htaccess_root` からの相対で読みます
- 規則は `# BEGIN static_oai_pmh` と `# END static_oai_pmh` で囲んであります。ルートに自前の `.htaccess` がある場合は、この組み上げのものとは両立しないので、必要なら中身を手でコピーしてください。`AddType`・`AddCharset` により、サイトの `.xml` はすべて `text/xml; charset=utf-8` で返ります

確かめる内容は `functions/oai.js` と同じ順です。引数の重複、未知の verb（`badVerb`）、その verb で使えない引数、`resumptionToken`（`badResumptionToken`）、必須引数の欠落、`from`・`until` の誤り（書式、粒度の不一致、`from` が `until` より後）、未知の `metadataPrefix`（`cannotDisseminateFormat`）、未知の識別子（`idDoesNotExist`）、未知または空のセット（`noRecordsMatch`）。引数の順は問いません。識別子は `oai%3Aexample.org%3A1` のようにエンコードされていても通ります。セットに階層はないので `noSetHierarchy` は使いません。

`datestamp: uniform` では、組み上げの更新日を規則に書き込み、`from`・`until` をそれと正確に比べます（該当なしは `noRecordsMatch`）。`functions/oai.js` と同じです。`datestamp: column` では書式だけを確かめ、全件を返します。これも `functions/oai.js` と同じです。

制限:

- エラーを含め、静的な応答の `responseDate` はすべて組み上げの時刻です。エラー応答の `<request>` に引数は写せません
- `resumptionToken` は出しません（一覧は 1 回で全件）。POST は使えません（規則はクエリ文字列だけを読みます）
- 引数の重複や不正は、クエリ文字列の生の文字列への正規表現で見つけます。引数名の特殊なエンコードまでは解きません
- GitHub Pages ではこの方法でも OAI-PMH を出せません。クエリ文字列を無視し、書き換え規則も動かないためです。Cloudflare Pages（`functions/oai.js`）か Apache を使ってください

## 更新日（datestamp）

**`datestamp: uniform`（既定）。** すべてのレコードが同じ更新日を持ちます。どれか 1 件、またはセットや削除の一覧が最後に変わった組み上げの時刻です。組み上げのたびに、ハーベスタに見える中身（更新日を除く）のハッシュを計算し、公開中のサイトの `state.json` と比べます。

- 変わっていなければ、前の更新日をそのまま使います。`from=<前回の収集日>` で問い合わせたハーベスタには「該当なし」（`noRecordsMatch`）を返します
- 変わっていれば、全レコードを新しい更新日にします。ハーベスタは全件を取り直します

更新日は「変わった可能性があるときに変えてよい」ので、プロトコルの上でも問題ありません。全レコードの更新日が同じなので、`functions/oai.js` は `from`・`until` を正確に効かせられます。前回の状態は、[static_resourcesync](https://github.com/nakamura196/static_resourcesync) と同じく公開中のサイトから取ってきます。取れないとき（初めての公開、パスワードで守ったサイト）は新しい更新日にします（取り直しが起きる側に倒します）。

**`datestamp: column`。** レコードごとの更新日を列（`datestamp_column`、既定は `modified`）から取ります。空なら組み上げの時刻です。このときの `from`・`until` は書式だけを確かめ、全件を返します。

## 入れ方

`Gemfile`:

```ruby
group :jekyll_plugins do
  gem "static_oai_pmh", git: "https://github.com/nakamura196/static_oai_pmh.git", require: "static_oai_pmh/jekyll"
end
```

[`functions/oai.js`](functions/oai.js) を、サイトのリポジトリの `functions/oai.js` に写します（Cloudflare Pages）。書き換えは要りません。

`_config.yml` の設定項目は [README.md](README.md#installation) を見てください。必須は `identifier_prefix` だけです。

## OAI Static Repository

```yaml
static_oai_pmh:
  static_repository: true
  static_repository_gateway: https://gateway.example.org/oai
```

OAI のガイドライン [Specification for an OAI Static Repository and an OAI Static Repository Gateway](https://www.openarchives.org/OAI/2.0/guidelines-static-repository.htm)（2004-04-23）に沿った 1 ファイル、`oai-static/static-repository.xml` も書き出します。`Identify`、`ListMetadataFormats`、メタデータ形式ごとの `ListRecords` を含み、レコードの XML は他のファイルと同じです。公式の [static-repository.xsd](http://www.openarchives.org/OAI/2.0/static-repository.xsd) で検証を通ります。

このファイルは、Static Repository Gateway（このようなファイルの代わりに OAI-PMH の要求に答えるサービス）にサイトを登録するためのものです。ふつうのハーベスタは今までどおり `/oai?verb=...`（Cloudflare Pages の関数、または `.htaccess`）を使うので、このファイルは要りません。公開されているゲートウェイは動いていないようですが、確かめてはいません。動いているゲートウェイでの試験もしていません。

この形式で表せないものと、代わりに書くもの:

- **セット**は書きません（ヘッダに `setSpec` を付けない。仕様 3.2 節）。`sets` を設定していると警告を出します。
- **削除されたレコード**は書かず、`deletedRecord` は `no` にします（仕様 3.2 節）。`deleted` に載っていると警告を出します。
- **更新日**は `YYYY-MM-DD` に切り、`granularity` も `YYYY-MM-DD` にします（仕様 3.2 節）。
- **件数**は 1〜5000 件が想定です（仕様 1 節）。範囲外なら警告を出しますが、ファイルは書きます。
- **MIME タイプ**は `text/xml` で配る決まりです（仕様 3.2 節）。Apache では書き出す `.htaccess` がそうします。ほかのホストは `.xml` に何を付けるか確かめてください（Cloudflare Pages は `application/xml` かもしれません）。

`baseURL` は Static Repository base URL と一致させる決まりです。ゲートウェイの URL、`/`、このファイル自身の URL から `https://` を除いたもの、を続けた形です（仕様 2 節）。サイトが `https://example.org` で、`static_repository_gateway: https://gateway.example.org/oai` なら、`https://gateway.example.org/oai/example.org/oai-static/static-repository.xml` になります。登録は `https://gateway.example.org/oai?initiate=https://example.org/oai-static/static-repository.xml` にアクセスして行います（仕様 3.3 節）。`static_repository_gateway` が未設定のときは、この URL を作れないので、`baseURL` にはサイト自身の `/oai` を書き、警告を出します。設定を足すまで、ゲートウェイはこのファイルを受け付けません。`static_repository_url` でファイル自身の URL を変えられます（プロキシの内側にあるときなど）。`admin_email` はこの形式で必須です。

## マッピング

`dc:`（と、下の `elements:`）の各行は `要素: 指定` で、出す順に並べます。同じ要素を何度書いてもかまいません。指定は列の一覧か、次のキーを持つハッシュです。

| キー | 意味 |
| --- | --- |
| `columns: [a, b]` | これらの列の値を順に（複数の値は区切り文字で分けます） |
| `exclude: "^omeka-"` | この正規表現に合う値を除きます |
| `first: true` | 最初の値だけ |
| `value: label` | Markdown のリンクはラベルにします（ラベルの無いリンクは出しません） |
| `value: uri` | Markdown のリンクは URI にします |
| `value: year` | 最初の `-` より前の部分。3 桁以上の数のときだけ出します |
| `prefix: "注記: "` | 各値の前に付ける文字列 |
| `template: "https://example.org/items/{objectid}"` | 値を 1 つ作ります。`{列名}` はその列の最初の値です。どれかが空なら出しません |

1 つの行の中では、前の列で出した値をくり返しません。1 つの列の中で同じ値がくり返されているときは、データのとおりに残します。

## 形式を足す

1 つの名前空間に平らに要素を並べる形式は、`_config.yml` だけで足せます。コードは要りません。

```yaml
static_oai_pmh:
  formats:
    curation:
      namespace: http://www.openarchives.org/OAI/2.0/curation/
      schema: http://www.openarchives.org/OAI/2.0/curation.xsd
      elements:
        - title: {columns: [title], first: true}
        - issued: {columns: [date], first: true}
        - year: {columns: [date], first: true, value: year}
        - relation: {template: "https://example.org/s/{site}/record/{objectid}"}
        - description: {columns: [call_number], value: label, prefix: "請求記号 / Call Number: "}
```

それより込み入った形式は、`_plugins/` に Ruby のファイルを置き、`StaticOaiPmh.register_format` で足します。`StaticOaiPmh.on_row` で、各行に派生の列を足せます。例は [README.md](README.md#more-formats) にあります。`register_format("oai_dc", ...)` で、組み込みの oai_dc を置き換えられます。

## 開発

```sh
bundle install
bundle exec rake test
test/apache/run.zsh      # Docker の Apache httpd と functions/oai.js に同じ要求を送って確かめる
```

## ライセンス

MIT
