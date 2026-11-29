# Retail economic data pipeline

マレーシアの小売・卸売統計と燃料価格を統合し、月次分析用のデータセットを作る AWS ETL プロジェクトです。ポートフォリオとして、データ契約、品質検査、障害通知、再実行可能なインフラをコードで示します。

現在は設計・計画段階です。実装コード、マニフェスト、ビルド・テストコマンドはまだありません。この README と開発計画は、削除前の内容が残っている会話ログから復元しました。

## 開発計画

- [2026-11-19 AWS ETL 開発計画](develop-plan/2026-11-19-aws-etl-plan.md): 当初の構成と実装順序
- [2026-11-29 公開・再実行・通知設計](develop-plan/2026-11-29-publication-retry-notification.md): 計画レビュー後の議論と未解決事項

開発依頼ごとの計画は `develop-plan/YYYY-MM-DD-<summary>.md` として追加します。AI 向けの作成・管理ルールは [AGENTS.md](AGENTS.md#開発計画の作成と管理) にまとめています。

## 構成方針

```mermaid
flowchart TD
    Scheduler[EventBridge Scheduler] --> Workflow[Step Functions Standard]
    Workflow --> Ingest[Lambda: 取得・契約検査]
    Ingest --> Raw[S3 raw: 不変保存]
    Ingest --> Quarantine[S3 quarantine: 品質違反]
    Workflow --> Transform[Lambda container: dbt-core + dbt-athena]
    Raw --> Transform
    Transform --> Candidate[Athena + Iceberg: 候補テーブル]
    Candidate --> Quality[データテスト・公開前検査]
    Quality --> Publish[成功時のみ公開ビューを更新]
    Workflow --> Events[EventBridge: 実行失敗イベント]
    Events --> Notify[通知用 Lambda]
    Notify --> SES[SES]
    SES --> Gmail[Gmail の受信箱]
```

これは設計案です。公開の単位、再実行時の更新方式、通知方式の最終確定と復旧方法は後継計画の未解決事項です。

Terraform で AWS リソースと raw 外部テーブルの定義を管理します。Glue Data Catalog をカタログとし、Athena engine version 3 と Iceberg を使います。変換モデルとテストは dbt で管理し、dbt-core と dbt-athena を Lambda コンテナから実行する方針です。

## データソース

- [卸売・小売統計の総計](https://storage.dosm.gov.my/iowrt/iowrt.parquet)
- [卸売・小売統計の3桁 MSIC グループ別データ](https://storage.dosm.gov.my/iowrt/iowrt_3d.parquet)
- [石油・ディーゼル価格](https://storage.data.gov.my/commodities/fuelprice.parquet)
- [MSIC 分類表](https://storage.dosm.gov.my/dictionaries/msic.parquet)

燃料価格を月次に集約し、小売統計と結合します。対象系列、月境界、未完了月、欠損値の扱いは実装前にデータ契約で定義します。データセットと分析目的の参照元は [InsightFlow](https://github.com/pizofreude/insightflow-retail-economic-pipeline) です。

## 品質と復旧

取得直後、dbt 変換時、公開直前に検査します。スキーマ、必須値、型、主キーの一意性、MSIC 参照整合性、鮮度、前回成功版との差分を検査し、結果を実行 ID ごとに保存します。

CI では小さなフィクスチャによるコードと SQL の検証を行い、各実行では今回取得したデータの品質を検証します。候補テーブルを検査した後に公開先を切り替える方針です。不変 raw や Iceberg の採用だけでは重複防止を保証できないため、入力版、キー、書き込み方式、同時実行制御を設計します。

## 費用の方針

個人開発のため、常時稼働の EC2、ECS、Kestra、RDS、Kinesis、DMS は使わない方針です。Lambda、Step Functions、S3、Athena の従量課金を中心にし、AWS Budgets と保存期間の設定を Terraform で管理します。通知は無料と断定せず、SES、Lambda、ログなどを含めて見積もります。

## 実装の流れ

1. Python、Terraform、契約、フィクスチャと、それらを検証する CI を追加する。
2. 4ソースの取得、raw 保存、契約検査、隔離を実装する。
3. dbt、Iceberg、月次集計、MSIC 結合、公開切り替えと対応する CI を追加する。
4. スケジューリング、再実行制御、通知と失敗注入試験を追加する。
5. 運用手順、費用見積もり、復旧試験結果を `docs/` に残す。
