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

一覧は 1 回の応答で全件を返します（`resumptionToken` は出しません）。数千件までのコレクションを想定しています。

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

## 形式を足す

`_plugins/` に Ruby のファイルを置き、`StaticOaiPmh.register_format` で形式を足します。`StaticOaiPmh.on_row` で、各行に派生の列を足せます。例は [README.md](README.md#more-formats) にあります。`register_format("oai_dc", ...)` で、組み込みの oai_dc を置き換えられます。

## 開発

```sh
bundle install
bundle exec rake test
```

## ライセンス

MIT
