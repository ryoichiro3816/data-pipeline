# Retail economic data pipeline

マレーシアの小売・卸売統計と燃料価格を統合し、月次分析用のデータセットを作る AWS ETL プロジェクトです。ポートフォリオとして、データ契約、品質検査、障害通知、再実行可能なインフラをコードで示します。

初版の実装コード、テスト、Terraform 定義を追加しています。AWS へのデプロイと結合検証は未実施です。開発計画には、削除前の会話ログから復元した設計と、その後の変更を記録しています。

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

## 採用技術のメリット

### dbt：変換処理とデータ品質の管理

変換処理を SQL、モデルの説明と品質テストの設定を YAML で記述し、同じプロジェクトで Git 管理できます。モデル間の依存関係に沿って処理とテストを実行するため、変更のレビューとデータ品質の維持を容易にします。

NULL、重複、参照整合性を検査するデータテストと、小さな入力・期待結果で変換ロジックを検証する単体テストを区別します。[dbt のデータテスト](https://docs.getdbt.com/docs/build/data-tests)、[単体テスト](https://docs.getdbt.com/docs/build/unit-tests)

### Iceberg：履歴の参照と復旧

スナップショットによるタイムトラベルで、過去のテーブル状態を参照できます。誤更新時の調査や復旧に利用でき、スキーマの変更や行単位の更新にも対応します。

過去の状態を読むには、対応するデータファイルの保持が必要です。同一テーブルのスナップショット間では未変更のファイルを共有できますが、履歴を残し続ければ保存容量は増えます。保持期間と不要ファイルの削除を管理し、復旧可能性と保存コストを両立します。[Iceberg の保守仕様](https://iceberg.apache.org/docs/latest/maintenance/)

初版は実行ごとに別の候補テーブルを全件作成する方式です。この方式では、スナップショット間のファイル共有による保存コスト削減を実現したとは扱いません。

### Athena：小規模・低頻度の分析に適した従量課金

サーバーを管理せず、S3 のデータを SQL で直接分析できます。今回採用するスキャン量に応じた課金では、Parquet と必要な列・パーティションの選択によって読み取り量を減らし、費用を抑えられます。週次・月次の小規模バッチに適した構成です。

処理速度と料金はデータ量、配置、クエリに依存するため、実行結果から評価します。S3、Glue Data Catalog、Lambda などの料金も別途考慮します。[Athena の概要](https://docs.aws.amazon.com/athena/latest/ug/what-is.html)、[料金](https://aws.amazon.com/athena/pricing/)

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

## 今後の展望

1. **単体テストの拡充による品質向上**：導入済みの Python テストと SQL のフィクスチャ検証を土台に、変換モデルごとの入力・期待結果を使った単体テストを拡充します。月境界、欠損値、過去データの訂正などを検証し、データテストと組み合わせて品質を高めます。
2. **BI ツールによる可視化**：蓄積した月次マートを BI ツールに接続し、小売・卸売の推移、業種別の変化、燃料価格との関係をダッシュボードで確認できるようにします。
3. **機械学習の予測モデルを構築できる環境の整備**：蓄積データから特徴量を作成し、時系列に沿った学習・評価、実験結果の記録、モデルの再現ができる環境を整えます。将来的に小売売上などの予測モデルを構築し、予測精度を評価します。
