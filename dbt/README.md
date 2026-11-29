# dbt models

4ソースの固定スナップショットから、実行ごとの候補マートを作成します。`dbt build` 自体は公開ビューを更新しません。実行側はすべてのテストが成功した後に公開先を切り替えます。

## 入出力

raw テーブルは `iowrt`、`iowrt_3d`、`fuelprice`、`msic` です。すべての読み取りで `snapshots` 変数の `snapshot_id` を指定します。取得済みの別スナップショットは集計しません。

MSIC の3桁正規コードへの絞り込みと `group` から `group_code` への改名は Python で行います。文字列の日付を dbt で date 型へ変換します。

出力モデルは次のとおりです。

| モデル | 粒度と意味 |
|---|---|
| dim_date | 小売統計に存在する完了月 |
| dim_retail_group | MSIC の3桁グループ。総計を表す ALL を追加 |
| fct_retail_trade_monthly | 月・グループごとの絶対値。総計と業種別は別行 |
| fct_fuel_price_monthly | 発表月ごとの level 価格の単純平均 |
| mart_retail_fuel_monthly | 月・グループごとの小売指標と燃料価格 |

ALL は業種別統計と合算しないでください。総計を別の観測として持つための区分です。

## 集計と品質検査

分析開始日の初期値は `2020-01-01` です。小売統計は `series = abs`、燃料価格は `series_type = level` を使用します。実行日が属する月は出力しません。RON95、RON97、半島部ディーゼルの発表値を発表月で単純平均し、補助制度別の列は集計しません。

小売統計が存在する各月について、月初以前と翌月初以降の燃料価格観測が必要です。その月にかかる観測間隔が7日を超えると失敗します。補間はしません。翌月の発表がまだない場合も、月末の欠損と区別できないため公開を保留します。

空のマート、重複キー、MSIC 未一致、燃料価格欠損、負の小売絶対値、不正な月粒度もテストします。成長率の負数は絶対値の非負検査の対象外です。

取得元の鮮度検査は Python の契約検査で論理実行日を基準に行います。このプロジェクトは `dbt source freshness` を実行前提にしません。

## Athena 実行時の設定

| 環境変数 | 用途 |
|---|---|
| AWS_REGION | 実行先リージョン |
| ATHENA_WORKGROUP | 専用 Athena workgroup |
| ATHENA_OUTPUT_LOCATION | Athena 結果出力先 S3 URI |
| ATHENA_DATA_LOCATION | モデル出力先 S3 URI |
| RAW_DATABASE | Terraform が管理する raw Glue データベース |
| CANDIDATE_DATABASE | 今回だけが書き込む候補 Glue データベース |

profiles.yml の初期値は parse 用です。実行時は環境変数を設定してください。認証は boto3 の標準認証情報チェーンを使用します。

`run_date` と各ソースのスナップショットを JSON で渡します。

```sh
dbt build --project-dir dbt --profiles-dir dbt --target athena \
  --vars '{"run_date":"2026-11-29","snapshots":{"iowrt":"id1","iowrt_3d":"id2","fuelprice":"id3","msic":"id4"}}'
```

## AWS を使用しない検証

開発依存関係をインストールした後、リポジトリのルートで実行します。

```sh
python scripts/check_dbt.py
```

DuckDB ターゲットで同じモデル SQL とデータテストを実行します。fixture の期待する平均値、月境界、当月除外、再実行の同一結果を確認し、不正データでテストが失敗することも確認します。

この検証は Athena の IAM、Iceberg のコミット、Glue の作成、公開ビューの更新を検証しません。それらは AWS での結合検証に含めます。
