# AWS ETL 開発計画

> 会話ログから復元した当初の計画です。その後の議論は [2026-11-29 公開・再実行・通知設計](2026-11-29-publication-retry-notification.md) を参照してください。以下は当時の本文を残しており、未解決の保証や設計上の不足を含みます。

## 目的

マレーシアの小売・卸売統計と燃料価格を取り込み、月次で分析できる AWS ETL を作る。個人開発の費用を抑えつつ、データ消失、重複実行、外部 API 障害を検知し、復旧できる構成にする。

この計画は [InsightFlow](https://github.com/pizofreude/insightflow-retail-economic-pipeline) のデータセットと分析目的を引き継ぐ。CDC 向けの [AWS Iceberg サンプル](https://github.com/aws-samples/transactional-datalake-using-apache-iceberg-on-aws-glue) は採用しない。Aurora、DMS、Kinesis、常時稼働のストリーミングジョブは、この更新頻度では費用と運用負荷に見合わない。

## 採用する構成

```mermaid
flowchart TD
    Scheduler[EventBridge Scheduler] --> Workflow[Step Functions Standard]
    Workflow --> Ingestion[Lambda\n取得、raw 検証、S3 保存]
    Ingestion --> Raw[S3 raw\n不変保存]
    Ingestion --> Quarantine[S3 quarantine\n不正データ]
    Raw --> Transform[Lambda container\ndbt-core and dbt-athena]
    Transform --> Warehouse[S3 warehouse\nIceberg tables]
    Warehouse --> Athena[Athena\n分析用ビュー]
    Workflow --> DLQ[SQS DLQ]
    DLQ --> SNS[SNS\n障害通知]
    Workflow --> CloudWatch[CloudWatch Logs and Alarms]
    Transform --> CloudWatch
```

Terraform で全リソースを管理する。Terraform は Glue Data Catalog のデータベースと、partition projection を使う raw 外部テーブルも作る。S3 は `raw/`、`quarantine/`、`warehouse/`、`athena-results/` を分ける。raw は取得日時、データセット名、SHA-256 を含むキーで不変保存する。バケットのバージョニングを有効にし、非現行バージョンには Lifecycle を設定する。S3 Versioning は削除や上書きからの復元を可能にする一方、全バージョンに保存料金がかかるためである。[AWS の S3 Versioning ガイド](https://docs.aws.amazon.com/AmazonS3/latest/userguide/Versioning.html) を参照する。

Glue Data Catalog を Iceberg カタログにして、`warehouse` のテーブルを Athena engine version 3 から読む。毎回の実行は `run_id` を持つ。`dbt-core` と `dbt-athena` を含む Lambda コンテナが、検査成功後だけ Iceberg スナップショットをコミットする。失敗した出力は `quarantine/` に残し、分析テーブルを更新しない。

dbt Cloud は使わない。dbt-core はコンテナとしてリポジトリでバージョン固定し、Step Functions から同期実行する。`dbt-athena` は dbt Labs が保守する Athena アダプターで、Athena engine version 2 と 3 をサポートする。[dbt-athena の公式セットアップ](https://docs.getdbt.com/docs/local/connect-data-platform/athena-setup) を参照する。

dbt 実行の Lambda timeout は 900 秒にする。Lambda の上限は 900 秒であるため、実行時間が 720 秒を超えた時点で、同じコンテナを AWS CodeBuild に移す計画を作る。データモデル、dbt テスト、Step Functions の入出力は変えない。[Lambda の実行時間上限](https://docs.aws.amazon.com/lambda/latest/dg/configuration-timeout.html) を基準にする。

## データモデルと契約

対象は次の 4 ソースである。

- `iowrt`: 月次の小売・卸売総計。`date` を `ymd_date` に変更する。
- `iowrt_3d`: 月次の 3 桁 MSIC グループ別統計。`date` と `group` を `ymd_date` と `group_code` に変更する。
- `fuelprice`: 週次の RON95、RON97、ディーゼル価格。月平均に集約する。
- `msic`: 3 桁 MSIC の参照表。`group` を `group_code` に変更する。

最初に `contracts/datasets.yaml` を作る。ここを外部データの列名、型、主キー、許容値、鮮度の唯一の定義にする。dbt の `models/sources.yml` は Athena の raw テーブルを定義し、`models/schema.yml` は分析モデルのテストと説明を定義する。生成する主なテーブルは `dim_date`、`dim_retail_group`、`fct_retail_trade_monthly`、`fct_fuel_price_monthly`、`mart_retail_fuel_monthly` である。月次の燃料価格は `series_type = level` の週次価格の月平均と定義する。

## 品質保証

品質検査は取得直後、dbt 変換時、公開直前の 3 段階で実行する。各検査結果は `quality-results/run_id=<run_id>/` に JSON として保存し、`dataset`、`rule_id`、`status`、`observed_value`、`source_version` を記録する。dbt の `run_results.json`、`freshness.json`、`manifest.json` も同じ実行 ID で保存する。

- 取得直後: HTTP 成功、空ファイルでないこと、SHA-256、CSV または Parquet の読み取り、契約上の列。
- dbt 変換時: `not_null`、`unique`、`relationships`、`accepted_values`、日付粒度、MSIC 参照整合性、月次燃料価格の完全性。
- 公開直前: 前回成功版との行数差、最新日付、月別件数、数値の異常値を確認する。許容範囲外は失敗とし、Iceberg を更新しない。

開発時は pytest で取得・契約検査関数をテストし、dbt のテストで SQL モデルを検査する。実装詳細ではなく、入力ファイルに対する公開テーブル、隔離理由、例外種別を検証する。GitHub Actions は `terraform fmt -check`、`terraform validate`、Python の lint、型検査、単体テスト、`dbt parse`、契約フィクスチャの dbt 統合テストを必須にする。AWS 上の結合テストは専用の短期プレフィックスを使い、完了後に Terraform destroy できるようにする。

`dbt freshness` は `dbt build` に含まれないため、Step Functions の dbt 実行では freshness を先に実行し、失敗時は後続モデルを動かさない。freshness の結果は `freshness.json` に出力される。[dbt の freshness ドキュメント](https://docs.getdbt.com/docs/deploy/source-freshness) を基準にする。

## 監視と復旧

Step Functions の各 Task は指数バックオフ付き Retry と Catch を持つ。失敗時は run metadata とエラーを SQS DLQ に送り、SNS で通知する。Step Functions は Task の Retry と Catch を定義できる。[AWS のエラー処理ガイド](https://docs.aws.amazon.com/step-functions/latest/dg/concepts-error-handling.html) を実装時の基準にする。

CloudWatch Alarms は次を監視する。

- スケジュール起動失敗、Step Functions の失敗・タイムアウト、dbt 実行と dbt テストの失敗
- DLQ メッセージ数が 1 以上
- 品質失敗、鮮度違反、公開テーブルの更新遅延
- Lambda のエラー、スロットル、実行時間

Scheduler にも Retry と SQS DLQ を設定する。Scheduler は配信失敗を再試行し、再試行を使い切ると DLQ にイベントを送れる。[AWS の Scheduler DLQ ガイド](https://docs.aws.amazon.com/scheduler/latest/UserGuide/configuring-schedule-dlq.html) を参照する。復旧は、DLQ のメッセージを確認し、原因を修正後に同じ `run_date` で Step Functions を再実行する。raw が不変で Iceberg はスナップショットを使うため、再実行しても分析結果を二重計上しない。

## コストと可用性の判断

月次・週次バッチでは Lambda、Step Functions Standard、S3、Athena、dbt-core を使う。常時起動の EC2、ECS、Kestra、RDS、Kinesis、DMS、Glue Job は作らない。Lambda コンテナで dbt を実行するのは、SQL モデル、テスト、ドキュメントをリポジトリで管理しつつ、実行時だけ費用を払うためである。Athena の結果には Lifecycle を設定し、不要なスキャンを避けるため Parquet、年月パーティション、列を限定したクエリを使う。

Terraform は AWS Budgets の月額予算と実績通知を作る。デプロイ前に対象リージョンの AWS Pricing Calculator で Lambda、S3、Athena、CloudWatch を見積もる。リージョンはデータ利用者と料金を確認してから一つ選ぶ。マルチリージョン複製は、単一リージョンでの復旧手順を実証した後に追加する。

## 実装順序と完了条件

1. Python パッケージ、Terraform、CI、契約ファイル、ローカル fixture を追加する。CI が全チェックを実行できる状態にする。
2. `iowrt` と `fuelprice` の取得、raw 保存、契約検査、隔離処理を実装する。失敗 fixture が隔離されることを確認する。
3. dbt プロジェクト、4 ソース、Iceberg テーブル、Athena ビューを追加する。週次から月次への集約と MSIC 結合を fixture で検証する。
4. Scheduler、Step Functions、DLQ、通知、CloudWatch Alarms を追加する。外部取得失敗、dbt テスト失敗、Lambda 失敗を注入して通知と再実行を確認する。
5. Terraform の本番適用前に、runbook、費用見積もり、障害復旧テスト結果を `docs/` に追加する。

完了条件は、クリーンな環境で Terraform が構築できること、4 ソースの正常実行が Athena で確認できること、品質違反が Iceberg 公開を止めること、DLQ と通知を含む失敗注入試験が通ること、同じ `run_date` の再実行で重複が発生しないことである。

## 元リポジトリから変更する点

InsightFlow の S3、Athena、Terraform、星型スキーマ、公開データセットの選定は採用する。AWS Batch は Lambda に置き換える。Kestra と dbt Cloud は Step Functions、dbt-core、`dbt-athena`、契約駆動の Python 検査に置き換える。これにより、個人開発で管理する常時稼働サービスと外部 SaaS を減らし、SQL モデル、テスト、ドキュメントを Git でレビューできるようにする。

Iceberg の採用はデータ規模のためではない。検査成功後にスナップショットとして公開し、失敗時に直前の分析テーブルを保つためである。将来 CDC が必要になったときだけ、AWS サンプルの DMS、Kinesis、Glue Streaming の設計を別計画として評価する。
