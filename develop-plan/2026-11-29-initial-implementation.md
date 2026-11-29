# 初版の実装計画

## 目的と範囲

4ソースの取得、契約検査、raw 保存、dbt 変換、候補検査、公開ビュー切り替え、障害通知を実装する。構成図をルートの architecture.html に出力する。AWS への適用や実メール送信は行わない。

[前の設計議論](2026-11-29-publication-retry-notification.md) を具体化する。

## 設計判断

公開テーブルへの直接 merge と、実行ごとの候補テーブル構築を比較する。初版は後者を採用する。最終マート一つを固定名の公開ビューで参照し、検査後だけ CREATE OR REPLACE VIEW する。実行ごとの候補を変更せず保存し、再実行で加算しない。

入力は4ソースのスナップショットを manifest に固定する。S3 raw はデータセットと snapshot_id で分割する。DynamoDB の単一 writer ロックで並行公開を防ぎ、古い run_date の公開を拒否する。再試行は同じ manifest を使う。

燃料価格は level の ron95、ron97、diesel（半島部）を発表日の月で単純平均する。実行日が属する月は除外する。週次間隔が7日を超えた月は公開しない。2018年末の月次発表期間などを含むため、初版の分析開始日は2020-01-01とする。MSIC は digits=3 かつ canonical の行を使う。

## 変更対象

src/retail_pipeline、contracts、tests/fixtures、dbt、infra、Dockerfile、pyproject.toml、Makefile、GitHub Actions、README、docs、architecture.html。

## 作業順序

1. 契約と Python データ形状を固定する。
2. Python の取得・検査・ローカル実行・テストを実装する。
3. 独立した担当で dbt、Terraform、HTML を実装する。
4. インターフェースを統合し、テスト、lint、型検査、dbt parse、Terraform validate と HTML の確認を実行する。
5. 実行結果と未検証範囲を docs に記録する。

## 検証と完了条件

正常・重複・型不正・参照不一致・月境界・未完了月・欠損週の fixture をテストする。失敗時に公開を変更しないことと再実行で結果が同じことを検証する。AWS 結合検証と Gmail 到達はデプロイ後の検証として区別する。

## 未解決事項

AWS アカウント、リージョン、送信元・通知先メール、予算は利用者の設定とする。AWS 実行時間・実コスト・権限・到達性は未測定。Lambda 上限に収まらない場合は実測後に CodeBuild への移行を検討する。
