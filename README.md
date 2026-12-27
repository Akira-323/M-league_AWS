# M-league_AWS

S3・Lambda・DynamoDB・API Gateway・CloudFront で構築した、Mリーグ成績の自動集計・公開ダッシュボードです。インフラは Terraform で管理しています。

## アーキテクチャ

```text
CSV (S3 raw)
  └─▶ Lambda (ingest: 9〜40列再計算 / 3戦未満「参考」判定)
        └─▶ DynamoDB (シーズン別スコア・メタ情報)
              └─▶ API Gateway (HTTP API)
                    └─▶ CloudFront (OAC) ──▶ S3 (web: index.html)
```

## リポジトリ構成

- `main.tf`: S3 (raw)、DynamoDB、IAM、Lambda (`ingest`, `read_api`)、HTTP API
- `web.tf`: S3 (web)、CloudFront (OAC)
- `ingest.py`: UTF-8 BOM / CP932 CSV 読み込み、再計算、ランキング確定
- `read_api.py`: DynamoDB クエリおよび JSON 返却
- `web/index.html`: 成績一覧フロントエンド
- `.gitignore`: `.terraform/`、state、ZIP、検証用CSVなどの除外設定

## 集計・表示ルール

- 集計対象列: 9〜40列目（CSVの既存合計・平均ではなく Lambda 側で再計算）
- 除外対象: `0.0`、`0`、`ー` などは不参加として集計対象外
- 参考フラグ: 参加3試合未満は「参考」扱いとし、通常ランキングの後方に分離

## デプロイ・更新手順

1. Lambda パッケージ（`ingest.zip` / `read_api.zip`）を作成
2. `terraform init` / `terraform apply` でインフラを反映
3. `web/index.html` の API エンドポイントを置換し、`Content-Type: text/html; charset=utf-8`（BOMなし UTF-8）で S3 (web) へアップロード
4. CloudFront の `/index.html` を Invalidation
5. S3 (raw) へ CSV をアップロード

## 運用メモ（トラブルシューティング）

- **文字化け**: PowerShell 5.1 の `Set-Content` 既定エンコーディングを避け、`UTF8Encoding($false)` で保存する
- **S3 読み込み権限**: `ingest` ロールに `s3:GetObject` だけでなくバケット単位の `s3:ListBucket` を付与する
- **同一キー上書き時の反映**: 自動トリガーが反応しない場合は Lambda `invoke` で再集計を実行する
