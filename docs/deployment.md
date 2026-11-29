# AWS への構築と検証

この手順は AWS リソースを作成する。リポジトリのローカル検証では実行しない。課金先、リージョン、送信元、受信先を確認してから利用者が実行する。

## 前提

- Terraform 1.9 以上、2.0 未満
- AWS CLI v2 と、構築先アカウントへの認証
- Docker と Linux x86_64 イメージのビルド環境
- リポジトリで提供する Python・dbt 環境

`infra/terraform.tfvars.example` を `infra/terraform.tfvars` へコピーし、値を設定する。例のメールアドレスをそのまま使わない。tfvars と Terraform state はコミットしない。共同運用時は暗号化・ロック付きのリモート backend を別途設定する。

`aws_region` は全リソースのリージョン。SES の送信元検証も同じリージョンで行う。`schedule_enabled` の初期値は false とし、結合試験が終わるまで有効にしない。

## 定義の検証

リポジトリのルートから実行する。

```sh
terraform -chdir=infra init -backend=false
terraform -chdir=infra fmt -check
terraform -chdir=infra validate
```

validate は AWS への実行や IAM 権限の実証ではない。

## コンテナの用意

初回は ECR リポジトリだけを作成する。通常運用で target 適用を繰り返さない。

```sh
terraform -chdir=infra apply -target=aws_ecr_repository.runtime
terraform -chdir=infra output -raw ecr_repository_url
```

表示された URL のレジストリ部分に AWS CLI の ECR 認証でログインする。リポジトリの Dockerfile から `linux/amd64` でビルドし、固有タグで push する。Lambda 用イメージをビルドする際は provenance を無効にし、単一アーキテクチャのイメージを使う。

```sh
docker buildx build --platform linux/amd64 --provenance=false -t retail-pipeline:initial --load .
```

ECR へのログイン、tag、push の宛先には実際のアカウントとリポジトリ URL を使う。`image_uri` には push したイメージの digest URI を設定する。ECR のタグは immutable なので、更新時は新しいタグを使う。

## インフラの適用

```sh
terraform -chdir=infra plan -out=tfplan
terraform -chdir=infra apply tfplan
```

作成されるリソースは S3、Glue の raw・analytics データベース、raw 外部テーブル、Athena workgroup、DynamoDB、Lambda、Step Functions Standard、Scheduler、EventBridge、通知失敗用 SQS、SES 送信元 identity、CloudWatch、AWS Budgets。

Terraform が SES 検証メールを送信する。送信元の検証リンクを開く。SES sandbox 内では受信先も SES コンソールまたは CLI で検証する。Gmail は受信先であり、Gmail API や Gmail のパスワードは不要。

予算通知はこのアカウント全体の実績額が設定額の80%を超えた場合に送る。コスト上限ではなく、リソースを自動停止しない。

## 手動実行と確認

```sh
terraform -chdir=infra output -raw state_machine_arn
```

出力した ARN を使って、AWS CLI の `stepfunctions start-execution` で次の JSON を input に渡す。実行 ID は Step Functions 内で生成する。

```json
{"run_date":"2026-11-29"}
```

空オブジェクトなら、ingest が UTC の当日を使用する。Scheduler の input も空オブジェクト。

1. 4ソースの raw Parquet、manifest、品質結果を S3 で確認する。
2. Athena の候補データベースに dbt モデルが作成されたことを確認する。
3. analytics データベースの `retail_fuel_monthly` ビューから結果を読む。
4. 同じ run_date の再実行で、行数と業務値が変わらないことを確認する。
5. 小さな不正入力による専用テスト環境の実行で、公開版が変わらないことを確認する。
6. 失敗・タイムアウト・中断で実行情報を含むメールが届くことを確認する。
7. SES 送信失敗を起こし、Lambda 再試行と通知失敗キューを確認する。
8. Scheduler の起動権限を専用テスト環境で失敗させ、Scheduler DLQ を確認する。

raw テーブルには injected partition projection を使う。直接問い合わせる場合も `WHERE snapshot_id = '<SHA-256>'` を指定する。スナップショットを指定しないクエリはエラーになる。dbt は manifest の各 snapshot_id を指定する。

## ロックと復旧

DynamoDB の単一 writer ロックで並行公開を防ぐ。ロックを TTL だけで自動失効させない。Lambda が停止しても Athena クエリが継続している可能性があるためである。

通常の Task 失敗では release Lambda が、当該 run_id のロックだけを対象に Athena クエリの停止とロック解除を行う。ロックを取得できなかった実行が、別実行のロックを解除してはならない。

ワークフロー全体のタイムアウト・利用者による中断では Catch に到達しない。その場合は次を手動で確認する。

1. Scheduler を無効にする。
2. 対象実行の run_id と、DynamoDB のロック所有者を照合する。
3. Lambda と Athena の処理状態、公開ビューの参照先、公開状態の記録を確認する。
4. release Lambda に `{"operation":"release","run_id":"対象のID"}` を渡す。実行中処理と競合していないことを先に確認する。
5. 原因を修正し、同じ run_date で再実行する。

EventBridge の Step Functions 状態イベントは best effort であり、完全な通知保証ではない。Scheduler DLQ、通知失敗キュー、CloudWatch Alarm と実行履歴を定期確認する。通知経路自体の障害は同じメール経路だけでは確実に知らせられない。

## 保存期間と費用

Athena 結果は7日、隔離データは90日、S3 の非現行バージョンは30日で期限切れになる。raw、manifest、公開候補の現行オブジェクトは自動削除しない。公開中の Iceberg データに S3 Lifecycle を直接適用しない。

候補データベースと Iceberg ファイルは実行ごとに増える。現行ビューと復旧用の版が参照していないことを確認してから、別途保守する。初版は自動 GC を実装しない。

Athena は専用 workgroup、engine version 3、クエリあたり1 GiB のスキャン上限を使用する。上限は月額費用の上限ではない。実測値に応じて調整する。

S3、DynamoDB PITR、CloudWatch、SES、Lambda、Step Functions などに料金が発生する。無料とは断定しない。対象リージョンの料金と実行結果から見積もる。

## 削除

S3 と ECR はデータを含むと Terraform destroy が失敗する。データを守るため force_destroy は有効にしていない。必要な成果物と公開データを保存し、利用者が明示的に削除を判断した後に行う。
