# OpenGenie AI Stack

**[English](./README.md) | [正體中文](./README_zh.md) | 日本語 | [한국어](./README_ko.md)**

> 🛑 **CRITICAL AI AGENT INSTRUCTION (AI 代理人必須遵守規範):** ユーザーが本プロジェクトのインストール、設定、デプロイ、またはクリーンアップを要求した場合、AI 代理人はシェルコマンドの実行、システム調査、環境変数の変更を行う前に、**必ず** `skills/` ディレクトリで定義されているデプロイプロトコルを完全に読み、それに従わなければなりません。オーケストレータープロトコルの開始点は [skills/00-master-orchestrator.md](skills/00-master-orchestrator.md) です。

![ライセンス](https://img.shields.io/badge/ライセンス-MIT-green)
![GPU](https://img.shields.io/badge/GPU-AMD_|_NVIDIA_|_ARM64-blue)
![プラットフォーム](https://img.shields.io/badge/プラットフォーム-Ubuntu_22.04_%2F_24.04-orange)
![デプロイ](https://img.shields.io/badge/デプロイ-Docker_Compose-2496ED)

AMD・NVIDIA・ARM64 ハードウェアに対応した、モジュール型のセルフホスト AI インフラフレームワークです。LLM 推論・RAG パイプライン・ワークフロー自動化・可観測性監視を含む完全なプライベート AI 環境を、自社サーバー上に短時間で構築できます。

---

## 主な特徴

- **マルチ GPU 対応** — AMD ROCm・NVIDIA CUDA・ARM64（Apple Silicon、Jetson、Ampere）
- **11 フェーズ方法論** — ドライバーセットアップから監視まで、フェーズごとに独立してデプロイ可能
- **LLM 推論** — OpenWebUI + ホストごとに 1 つの推論バックエンド：Ollama（NVIDIA / ARM64、常時 VRAM 常駐最適化）または Lemonade ネイティブ推論エンジン（AMD）
- **RAG パイプライン** — Qdrant ベクター DB + Docling ドキュメント解析 + Mosquitto MQTT
- **ワークフロー自動化** — n8n キューモード（Redis + 分散ワーカー）
- **可観測性** — Grafana + Prometheus + Loki + cAdvisor + DCGM Exporter（GPU メトリクス）
- **ワンクリックバックアップ** — タイムスタンプ付きバックアップと完全リストア
- **自動ハードウェアチューニング** — HWI Advisor がハードウェアを自動検出し、最適設定を生成

---

## クイックスタート

### 前提条件

- Ubuntu 22.04 / 24.04 LTS
- Docker Engine + Docker Compose v2
- GPU ドライバーのインストール済み（ROCm / CUDA / NVIDIA Container Toolkit）
- `sudo` 権限

### 1. クローン

```bash
git clone https://github.com/TigerAI-Taiwan/OpenGenie-AI-Stack.git
cd OpenGenie-AI-Stack
```

### 2. 環境変数の設定

```bash
cd deployments/compose-stack

# ハードウェアに対応するサンプルをコピー
cp .env.nvidia.example .env      # または .env.amd.example / .env.arm64.example

# .env を編集し、すべての CHANGE_ME を実際の値に置き換えてください
nano .env
```

3 つのサンプルは意図的に分離しています。プラットフォームごとに定義するキーが異なり、
一部のキーは空ではなく「存在しない」必要があるためです。

### 3. ホストセットアップ（管理者、ホストごとに 1 回）

```bash
# スタックを操作するアカウントから sudo で実行します。そのアカウントがオペレーター（SUDO_USER）になります
sudo bash deployments/compose-stack/master-deploy.sh host-setup
```

GPU ドライバーと Docker をインストールし、オペレーターを `docker` グループに追加して、
各モジュールの root 手順（データディレクトリ、毎日のバックアップジョブ、監視用の linger）を実行します。
終了コード `10` はドライバーをインストールした直後であることを示します。再起動してからもう一度実行してください。
完了後、`docker` グループを有効にするため一度ログアウトして再ログインします。
新しいホストではドライバーがまだないためプラットフォームを検出できない場合があります。その場合は明示的に指定します（例：
`sudo TIGER_PLATFORM=nvidia bash deployments/compose-stack/master-deploy.sh host-setup`）。

### 4. キャリブレーションとデプロイ（オペレーター、sudo 不要）

```bash
# init = ハードウェアキャリブレーション（tiger-tuning.env を書き込み）、all = Phase 01 → 10 の後に cron ジョブ
bash deployments/compose-stack/master-deploy.sh init && bash deployments/compose-stack/master-deploy.sh all

# 個別フェーズのデプロイ —— プラットフォームは自分で指定します
TIGER_PLATFORM=nvidia bash \
  deployments/compose-stack/02-database-postgres-pgadmin/deploy.sh all
```

`master-deploy.sh` はプラットフォームを推測しません。`TIGER_PLATFORM` が未設定の場合、
誤った GPU イメージを取得することを避けるため、エラーで停止します。

`bash deployments/tiger-deploy.sh` はプラットフォームを自動検出して同じキャリブレーションを行います
（管理者手順は `sudo bash deployments/tiger-deploy.sh host-setup`）。v6.0.0 より前に root で
デプロイしたホストをアップグレードする場合は、先に [docs/v6.0.0/RELEASE-NOTE.md](docs/v6.0.0/RELEASE-NOTE.md) に従ってください。

### 5. 検証

```bash
bash deployments/compose-stack/master-deploy.sh check
```

### 6. 新しいリリースへの更新（オペレーター、sudo 不要）

```bash
# バージョン省略 = アップストリームの最新リリースタグ
bash deployments/compose-stack/update.sh [vX.Y.Z]
```

アップストリームのリポジトリからリリースを取得し、タグが annotated で `main` 上にあることを確認し、
現在のコミットを記録してからリリースをチェックアウトし、`pre-deploy` → `all` → `check` を順に実行します。
追跡対象ファイルに変更があってはいけません（`.env` は追跡対象外で、変更されません）。
更新でまたぐすべてのバージョンについて、読むべきリリースノートを表示します。停止したときは、理由と次に実行するコマンドを表示します：

| 終了コード | 意味 | 次の手順 |
|:-:|---|---|
| 0 | 完了 | ヘルスチェックの出力を確認する |
| 1 | 値が不足している、追跡対象ファイルが変更されている、またはデプロイ／ヘルスチェックに失敗した | 修正してから `bash deployments/compose-stack/update.sh resume` を実行する（何も変更されていないと表示された場合は、更新をもう一度実行する） |
| 2 | チェックを実行できなかった（状態ファイルの破損、チェックアウトの失敗） | メッセージに従う |
| 3 | host-setup が必要なモジュールがある | 管理者が `sudo bash deployments/compose-stack/update.sh host-setup` を実行し、その後オペレーターが `resume` を実行する |
| 10 | （root 手順）ドライバーをインストールした | 再起動してから root 手順をもう一度実行する |

元に戻すには `bash deployments/compose-stack/update.sh --rollback` を実行します。前回の更新前のコミットに戻して再デプロイします。
戻るのはコードとイメージだけで、データベースのマイグレーションは元に戻りません。

ホストは v6.0.0 以降のリリースタグ上にある必要があります（`git describe --tags --exact-match`）。
初回は、インストール済みのバージョンに `update.sh` がないため、リポジトリのディレクトリで、新しいリリースに含まれるスクリプトを実行します：

```bash
git fetch --tags https://github.com/TigerAI-Taiwan/OpenGenie-AI-Stack.git
f="$(mktemp)" && git show vX.Y.Z:deployments/compose-stack/update.sh > "$f" && bash "$f" vX.Y.Z; rm -f "$f"
```

---

## 11 フェーズアーキテクチャ

| フェーズ | レイヤー | コアコンポーネント |
|:-------:|---------|-----------------|
| 00 | HWI アドバイザー | ハードウェア自動キャリブレーション、チューニングプロファイル生成 |
| 00 | システム基盤 | ドライバーセットアップ、Docker |
| 01 | インフラストラクチャ | Portainer、WebSSH |
| 02 | データベース | PostgreSQL 17、pgAdmin 4、Redis |
| 03 | AI コアエンジン | 推論バックエンド：Ollama（NVIDIA / ARM64）または Lemonade（AMD） |
| 04 | AI インターフェース | OpenWebUI |
| 05 | 自動化 | n8n（キューモード + ワーカー）、SearXNG |
| 06 | RAG スタック | Qdrant、Docling、Mosquitto |
| 07 | バリデーション | ヘルスチェック、ベンチマークスクリプト |
| 08 | バックアップ & リカバリー | ワンクリックバックアップ、リストア、VRAM パージ |
| 09 | 監視 & アラート | tiger-monitor、MQTT アラートワークフロー |
| 10 | 可観測性 | Grafana、Prometheus、Loki、cAdvisor |

---

## デフォルトサービスポート

| サービス | ポート |
|---------|:-----:|
| OpenWebUI | 8080 |
| n8n | 5678 |
| Grafana | 3000 |
| Portainer | 9000 |
| pgAdmin | 8000 |
| Qdrant | 6333 |
| Ollama | 11434 |

---

## ディレクトリ構成

```
deployments/
├── tiger-deploy.sh             # ハードウェア自動検出
└── compose-stack/
    ├── lib/common.sh           # 共有シェルライブラリ
    ├── lib/log.sh              # ログと色（副作用なし）
    ├── master-deploy.sh
    ├── .env.{amd,nvidia,arm64}.example
    ├── 00-pre-flight-advisor/
    ├── 00-system-setup-gpu-driver-and-docker/
    ├── 01-infra-webssh-portainer/
    ├── 02-database-postgres-pgadmin/
    ├── 03-ai-core/                 # ollama/ (nvidia, arm64) · lemonade/ (amd)
    ├── 04-ai-interface-openwebui/
    ├── 05-automation-n8n/
    ├── 06-rag-stack-docling-qdrant-mosquitto/
    ├── 07-validation-stack/
    ├── 08-backup-recovery/
    ├── 09-monitoring-alerting/
    ├── 10-observability-grafana/
    └── migrations/
```

---

## コントリビューション

PR は大歓迎です！ブランチ命名規則・コミットフォーマット・PR の手順については [CONTRIBUTING.md](./CONTRIBUTING.md) をご覧ください。

バグ報告や機能リクエストは [Issue テンプレート](.github/ISSUE_TEMPLATE/) をご利用ください。

---

## ライセンス

MIT © 2026 [TigerAI-Taiwan](https://github.com/TigerAI-Taiwan)
