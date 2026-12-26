# OpenGenie AI Stack

**[English](./README.md) | 正體中文 | [日本語](./README_ja.md) | [한국어](./README_ko.md)**

> 🛑 **CRITICAL AI AGENT INSTRUCTION (AI 代理人必讀規範):** 若使用者要求安裝、配置、部署或清理本專案，AI 代理人 **必須** 在執行任何 Shell 指令、探測系統或修改環境變數之前，完整閱讀並遵循 `skills/` 目錄中定義的部署協定。協調器協定起點為 [skills/00-master-orchestrator.md](skills/00-master-orchestrator.md)。

![授權](https://img.shields.io/badge/授權-MIT-green)
![GPU](https://img.shields.io/badge/GPU-AMD_|_NVIDIA_|_ARM64-blue)
![平台](https://img.shields.io/badge/平台-Ubuntu_22.04_%2F_24.04-orange)
![部署方式](https://img.shields.io/badge/部署-Docker_Compose-2496ED)

一套模組化、自主託管的 AI 基礎設施框架，支援 AMD、NVIDIA 與 ARM64 硬體。在自有伺服器上快速部署完整的私有 AI 系統，涵蓋 LLM 推論、RAG 知識庫、工作流自動化與可觀測性監控。

---

## 核心特點

- **多 GPU 支援** — AMD ROCm、NVIDIA CUDA、ARM64（Apple Silicon、Jetson、Ampere）
- **11 層級方法論** — 從驅動安裝到監控的結構化模組，每個 Phase 可獨立部署
- **LLM 推論** — OpenWebUI，每台一個推論後端：Ollama（NVIDIA / ARM64，顯存常駐優化）或 Lemonade 原生推論引擎（AMD）
- **RAG 知識庫** — Qdrant 向量資料庫 + Docling 文件解析 + Mosquitto MQTT
- **工作流自動化** — n8n Queue Mode，含 Redis 與分散式 Worker
- **可觀測性監控** — Grafana + Prometheus + Loki + cAdvisor + DCGM Exporter（GPU 指標）
- **一鍵備份還原** — 所有持久化資料的時間戳備份與還原
- **硬體自動調優** — HWI Advisor 自動偵測硬體並產生最佳化設定檔

---

## 快速開始

### 前置條件

- Ubuntu 22.04 / 24.04 LTS
- Docker Engine + Docker Compose v2
- 已安裝 GPU 驅動（ROCm / CUDA / NVIDIA Container Toolkit）
- `sudo` 權限

### 1. Clone 專案

```bash
git clone https://github.com/TigerAI-Taiwan/OpenGenie-AI-Stack.git
cd OpenGenie-AI-Stack
```

### 2. 設定環境變數

```bash
cd deployments/compose-stack

# 複製對應硬體的範例檔
cp .env.nvidia.example .env      # 或 .env.amd.example / .env.arm64.example

# 編輯 .env，將所有 CHANGE_ME 替換為實際值
nano .env
```

三份範例刻意分開：各平台定義的 key 不同，而且某些 key 在特定平台必須「不存在」而非留空。

### 3. 主機設定（管理員，每台主機一次）

```bash
# 以之後要操作 stack 的帳號加 sudo 執行：該帳號就是操作者（SUDO_USER）
sudo bash deployments/compose-stack/master-deploy.sh host-setup
```

安裝 GPU 驅動與 Docker、把操作者加入 `docker` 群組，並執行各模組需要 root 的步驟（資料目錄、每日備份排程、監控用的 linger）。回傳 `10` 代表驅動剛裝好：reboot 後再跑一次。完成後登出再登入，`docker` 群組才會生效。全新主機還沒有驅動時可能偵測不到平台，請明確指定，例如 `sudo TIGER_PLATFORM=nvidia bash deployments/compose-stack/master-deploy.sh host-setup`。

### 4. 硬體校準與部署（操作者，不需 sudo）

```bash
# init＝硬體校準（寫入 tiger-tuning.env）；all＝Phase 01 → 10，然後安裝排程
bash deployments/compose-stack/master-deploy.sh init && bash deployments/compose-stack/master-deploy.sh all

# 或單獨部署特定 Phase —— 需自行指定平台
TIGER_PLATFORM=nvidia bash \
  deployments/compose-stack/02-database-postgres-pgadmin/deploy.sh all
```

`master-deploy.sh` 不會猜測平台。`TIGER_PLATFORM` 未設定時直接報錯停止，因為猜錯會拉到錯的 GPU image。

`bash deployments/tiger-deploy.sh` 會自動偵測平台並做同樣的校準（管理員步驟則是 `sudo bash deployments/tiger-deploy.sh host-setup`）。v6.0.0 之前以 root 部署過的主機要升級，請先照 [docs/v6.0.0/RELEASE-NOTE.md](docs/v6.0.0/RELEASE-NOTE.md) 操作。

### 5. 驗收測試

```bash
bash deployments/compose-stack/master-deploy.sh check
```

### 6. 更新到新版本（操作者，不需 sudo）

```bash
# 不帶版本＝上游最新的 release tag
bash deployments/compose-stack/update.sh [vX.Y.Z]
```

它會從上游 repo 抓取該版本、確認 tag 是 annotated 且位於 `main` 上、記錄目前的 commit、檢出該版本，然後依序執行 `pre-deploy` → `all` → `check`。已追蹤的檔案不能有修改（`.env` 沒有被追蹤，不會被動到）。它會列出跨過的每個版本要閱讀的 release note。停下時會說明原因與下一步要執行的指令：

| 回傳碼 | 意義 | 下一步 |
|:-:|---|---|
| 0 | 完成 | 閱讀健康檢查的輸出 |
| 1 | 缺少設定值、已追蹤的檔案有修改，或部署／健康檢查失敗 | 修正後執行 `bash deployments/compose-stack/update.sh resume`（若訊息說明沒有變更任何東西，則重新執行更新） |
| 2 | 有檢查無法執行（狀態檔損毀、檢出失敗） | 依訊息處理 |
| 3 | 有模組需要 host-setup | 管理員執行 `sudo bash deployments/compose-stack/update.sh host-setup`，然後操作者執行 `resume` |
| 10 | （root 步驟）驅動剛裝好 | 重新開機後再執行一次 root 步驟 |

要退回：`bash deployments/compose-stack/update.sh --rollback` 會回到上次更新前的 commit 並重新部署。只有程式與 image 會退回，資料庫 migration 不會復原。

主機必須停在 v6.0.0 以上的 release tag（`git describe --tags --exact-match`）。第一次更新時，已安裝的版本還沒有 `update.sh`，請在 repo 目錄執行新版本的那一份：

```bash
git fetch --tags https://github.com/TigerAI-Taiwan/OpenGenie-AI-Stack.git
f="$(mktemp)" && git show vX.Y.Z:deployments/compose-stack/update.sh > "$f" && bash "$f" vX.Y.Z; rm -f "$f"
```

---

## 11 層級架構

| Phase | 層級 | 核心元件 |
|:-----:|------|----------|
| 00 | HWI 評估 | 硬體自動校準，產生調優設定檔 |
| 00 | 系統底座 | 驅動安裝、Docker |
| 01 | 基礎建設 | Portainer、WebSSH |
| 02 | 資料庫 | PostgreSQL 17、pgAdmin 4、Redis |
| 03 | AI 核心引擎 | 推論後端：Ollama（NVIDIA / ARM64）或 Lemonade（AMD） |
| 04 | AI 介面 | OpenWebUI |
| 05 | 自動化 | n8n（Queue Mode + Workers）、SearXNG |
| 06 | RAG 知識庫 | Qdrant、Docling、Mosquitto |
| 07 | 驗收測試 | 健康檢查、效能基準腳本 |
| 08 | 備份與還原 | 一鍵備份、還原、VRAM 清除 |
| 09 | 監控告警 | tiger-monitor、MQTT 告警流程 |
| 10 | 可觀測性 | Grafana、Prometheus、Loki、cAdvisor |

---

## 預設服務埠

| 服務 | 埠號 |
|------|:----:|
| OpenWebUI | 8080 |
| n8n | 5678 |
| Grafana | 3000 |
| Portainer | 9000 |
| pgAdmin | 8000 |
| Qdrant | 6333 |
| Ollama | 11434 |

---

## 目錄結構

```
deployments/
├── tiger-deploy.sh             # 自動偵測硬體、匯出 TIGER_PLATFORM
└── compose-stack/
    ├── lib/common.sh           # 共用 shell 函式庫
    ├── lib/log.sh              # 日誌與顏色（零副作用）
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

## 貢獻指南

歡迎提交 PR！詳見 [CONTRIBUTING.md](./CONTRIBUTING.md)，包含分支命名規則、Commit 格式與 PR 流程。

Bug 回報與功能建議請使用 [Issue 範本](.github/ISSUE_TEMPLATE/)。

---

## 授權

MIT © 2026 [TigerAI-Taiwan](https://github.com/TigerAI-Taiwan)
