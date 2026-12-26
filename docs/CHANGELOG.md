# Changelog

## [v7.2.1] - 2026-12-26

- `update.sh`：修正網路較慢的主機被誤判為連不到 PyPI 而無法更新；檢查網址改用小頁面 `https://pypi.org/simple/pip/`。
- [Full Release Note](v7.2.1/RELEASE-NOTE.md)

## [v7.2.0] - 2026-12-26

- 沒有 compose 變更（no compose change; aligns with Open-AI-Stack v7.2.0）：上游只更新入口頁。從 v6.0.2 直接升級的步驟見 Release Note。
- [Full Release Note](v7.2.0/RELEASE-NOTE.md)

## [v7.1.2] - 2026-12-26

- 沒有 compose 變更（no compose change; aligns with Open-AI-Stack v7.1.2）：上游只更換雲端服務的網域，OpenGenie 沒有使用。
- [Full Release Note](v7.1.2/RELEASE-NOTE.md)

## [v7.1.1] - 2026-12-26

- 沒有 compose 變更（no compose change; aligns with Open-AI-Stack v7.1.1）：上游主要修正 K3s 的更新流程。
- [Full Release Note](v7.1.1/RELEASE-NOTE.md)

## [v7.1.0] - 2026-12-26

- `05-automation-n8n`：已棄用的 `WEBHOOK_URL` 改為 `N8N_WEBHOOK_URL`，值仍取自 `N8N_URL`。**需要 n8n 2.30.0 以上**，更舊的版本會不報錯地退回 n8n 自組的 webhook 網址；部署前先確認版本。
- [Full Release Note](v7.1.0/RELEASE-NOTE.md)

## [v7.0.0] - 2026-12-26

- 新增 `update.sh`：一個指令抓取並核對上游 release、檢出，再跑 `pre-deploy` → `all` → `check`；可用 `resume` 接續、`--rollback` 退回（資料庫 migration 不會復原）。
- 四份 README 新增更新說明；第一次使用要從 repo 目錄執行新版的那一份。
- 已知問題：06 的 `device_monitor.log` 沒有被 git 忽略，會讓 `update.sh` 的 root 步驟停下，處理方式見 Release Note。
- 上游的模型管理 API（model-manager）沒有移植。
- [Full Release Note](v7.0.0/RELEASE-NOTE.md)

## [v6.0.5] - 2026-12-26

- 完整的 `host-setup` 結尾檢查 sshd，沒裝、沒在聽或只聽 loopback 時提醒；不安裝、不影響 exit code。
- `06`（amd）：docling 拿掉 `HSA_OVERRIDE_GFX_VERSION`，AMD 主機要重新部署 06。
- [Full Release Note](v6.0.5/RELEASE-NOTE.md)

## [v6.0.4] - 2026-12-26

- 沒有 compose 變更（no compose change; aligns with Open-AI-Stack v6.0.4）：上游只更新入口頁。
- [Full Release Note](v6.0.4/RELEASE-NOTE.md)

## [v6.0.3] - 2026-12-26

- host-setup 路徑守衛補強：`MODELS_DIR`／`N8N_DIR`／`FILES_DIR`／`MQTT_HOST_DIR` 是操作者家目錄本身、`BASE_DIR` 本身或上層時會被拒絕，**這類機器要先搬資料、改 `.env`**。
- symlink 指向不安全的目標時，提示不再附 `chown`／`chmod` 指令；`DOCLING_BUILD_DIR` 是 symlink 時改以字面父目錄為準。
- `MQTT_HOST_DIR` 是 symlink 時，不再建立或檢查底下的 `data`／`log`。
- [Full Release Note](v6.0.3/RELEASE-NOTE.md)

## [v6.0.2] - 2026-12-03

- Lemonade（amd）：新增 `LEMONADE_ALLOWED_ORIGINS`，用主機 IP 開 Lemonade 網頁時寫入不再 403；預設空，與舊版相同。不要設 `*`。
- Lemonade（amd）：catalog 下載的 Hugging Face cache 改放進 cache volume（`HF_HOME`），重建容器不再消失。
- [Full Release Note](v6.0.2/RELEASE-NOTE.md)

## [v6.0.1] - 2026-12-03

- 沒有 compose 變更（no compose change; aligns with Open-AI-Stack v6.0.1）：上游把 OpenWebUI 升到 0.13.4，OpenGenie 用浮動 tag `:main`，沒有可移植的 digest。
- [Full Release Note](v6.0.1/RELEASE-NOTE.md)

## [v6.0.0] - 2026-12-03

- rootless 部署：root 動作收進 `sudo bash master-deploy.sh host-setup [<模組>]`（寫戳記 `/etc/tigerai/host-setup/<模組>`），`init`／`all`／各模組 `deploy.sh` 改由 docker 群組的操作者執行，不再呼叫 sudo。
- `DEPLOY_STEPS` 不含 Phase 00：`all`＝Phase 01 → 10 再裝排程；`init` 拒絕以 root 執行，驅動未就緒前不跑 advisor。
- 新增 `03`／`05`／`06`／`08`／`09` 的 `host-setup.sh`，`03-ai-core/lemonade`／`08`／`09` 的 `pre-deploy.sh`；`05`、`06` 的 pre-deploy 加上資料目錄與 host 層檢查。
- 08：新增每日 02:00 的 root 備份排程 `/etc/cron.d/tigerai-backup`，備份交給操作者；VRAM purge 改裝在操作者的 crontab。
- 09：tiger-monitor 改成操作者的 `systemd --user` unit；06：`@reboot` 監控改裝在操作者的 crontab。
- 00：`usermod` 改加 `SUDO_USER`（原本加到 root），Docker 已裝的機器重跑也補得到群組。
- 新增 `migrations/rootless-migrate.sh`：一次性、可重跑，`--apply` 把舊版 root 擁有的檔案交還操作者。
- `tiger-deploy.sh` 新增 `host-setup` 入口；無參數時以操作者身分跑 advisor。
- **破壞性變更**：既有機器要先跑 `rootless-migrate.sh --apply` 與完整的 `host-setup`。升級步驟見 Release Note 的「升級注意」。
- [Full Release Note](v6.0.0/RELEASE-NOTE.md)

## [v5.0.1] - 2026-11-16

- 沒有 compose 變更（no compose change; aligns with Open-AI-Stack v5.0.1）：部署內容與 v5.0.0 相同，版號對齊上游。
- [Full Release Note](v5.0.1/RELEASE-NOTE.md)

## [v5.0.0] - 2026-11-16

- 模組重新編號：推論後端成為 Phase 03（`03-ai-core/ollama`、`03-ai-core/lemonade`），OpenWebUI 改為 `04-ai-interface-openwebui`，n8n 改為 `05-automation-n8n`，RAG 改為 `06-rag-stack-docling-qdrant-mosquitto`。
- 新增必填的 `INFERENCE_BACKEND`：nvidia／arm64 只接受 `ollama`，amd 只接受 `lemonade`，空值或其他值一律擋下；新增 `03-ai-core/pre-deploy.sh`。
- 部署 03 時先拉 image、再卸載本 stack 留下的另一個後端容器（模型與 volume 不刪）；非本 stack 建立的同名容器整批不動。
- 新增 `migrations/renumber-migrate.sh`：一次性、可重跑，預設只列出，`--apply` 停舊 project、複製 named volume、搬模組層 `.env` 與 RAG cron；有 CONFLICT 就一項都不做。
- Redis 搬到 `02-database-postgres-pgadmin`；`04` 部署前等 redis healthy。
- OpenWebUI 的模型連線依後端疊 `docker-compose.backend-<後端>.yaml`；**AMD 不再部署 Ollama**，改連 Lemonade EDU。
- n8n：SearXNG 一律部署並新增 `searxng` 動作；`N8N_AI_ASSISTANT_ENABLED` 預設改為 `true`；`SEARXNG_SECRET` 每台必填。
- `07` 健康檢查／benchmark、`08` VRAM purge cron、`09` tiger-monitor 都改為跟著 `INFERENCE_BACKEND`；08 的 cron 與 09 的 unit 要重新安裝。
- **破壞性變更**：既有機器要先在 `.env` 加 `INFERENCE_BACKEND`、跑 `renumber-migrate.sh`，AMD 要手動把 OpenWebUI 連線改到 Lemonade。升級步驟見 Release Note 的「升級注意」。
- [Full Release Note](v5.0.0/RELEASE-NOTE.md)

## [v4.0.0] - 2026-10-23

- 新增部署前秘密檢查：`02`／`03`／`04`／`05`／`10` 各一支唯讀 `pre-deploy.sh`，空值、全空白與 `CHANGE_ME` 一律視為未設定。
- `master-deploy.sh all`／`app`／`restart` 先檢查全部模組，有缺項就一個都不部署並一次列出；新增 `master-deploy.sh pre-deploy`。`down` 不受影響。
- `05-rag-stack`：Qdrant 開啟 API key（`QDRANT_API_KEY`／`QDRANT_READ_ONLY_API_KEY`），`03` 的 OpenWebUI 改帶管理金鑰。須先部署 `03` 再部署 `05`。
- `08-backup-recovery`：還原的每個 `psql` 加上 `ON_ERROR_STOP`，損壞的 dump 不再回報成功；globals 的重複 `CREATE ROLE` 改為冪等。
- `04-automation-n8n`：新增 n8n AI Assistant（sandbox 加 SearXNG），主開關 `N8N_AI_ASSISTANT_ENABLED` 預設關閉。
- `04-automation-n8n`：移除 n8n 不讀的 `N8N_BLOCK_FS_WRITE_ACCESS`、`N8N_CORS_ALLOW_ORIGIN`；worker 加上預設註解的 Code node 自裝套件設定（`NODE_PATH`／`NODE_FUNCTION_ALLOW_EXTERNAL`）。
- `04-automation-n8n`：預設 image 改用 `stable` tag；`DB_POSTGRESDB_PASSWORD` 在 example 中改為註解，預設沿用 `PG_PASS`。
- Lemonade（amd）：釘 `v11.9.0` 並以 root 執行，修正全新部署 CrashLoop；`GGML_VULKAN_DEVICE_*` 更名為 `GGML_VK_VISIBLE_DEVICES_*`（無相容 fallback）。
- 健康檢查加逾時、埠改讀 `.env`；TPS benchmark 正確讀取改過的 Ollama 埠；`10` 的 Prometheus／Alloy 設定變更後會重啟容器。
- **破壞性變更**：仍有 `CHANGE_ME` 或缺 Qdrant 金鑰的機器會被擋下部署；`PG_PASS` 與 n8n 金鑰不可只改 `.env`。升級步驟見 Release Note 的「升級注意」。
- [Full Release Note](v4.0.0/RELEASE-NOTE.md)

## [v3.2.0] - 2026-08-24

- 平台驗證由子字串比對改為等值比對，`TIGER_PLATFORM="amd nvidia"` 不再被放行。
- `00-pre-flight-advisor`：非互動環境下不再中止，改採預設 profile 並正常輸出調校檔。
- `00-pre-flight-advisor`：輸出的 key 更名為 `TIGER_OWUI_UVICORN_WORKERS`，OpenWebUI worker 建議值**首次生效**。
- `09-monitoring-alerting`：新增動作分派與 `uninstall`，`master-deploy.sh clean` 不再反而安裝並啟動監控。
- `05-rag-stack`：不再產生 host 端 `allow_anonymous true` 的 broker 設定檔（既有檔案不會被刪除）。
- `benchmark-tps.sh` 改用模組內 venv，不再對系統 Python 執行 `pip3 install`。
- 新增 `OLLAMA_CONTEXT_LENGTH=32768`；Redis 改用 `redis:8-alpine`；nvidia 的 docling 統一為 `cu130:v1.30.0`。
- Lemonade：`lemonade-edu` 與 `lemonade-rag` 的 context 設定對齊，`lemonade-embed` 的執行緒數改為推導。
- `05-rag-stack`：`pull_docling_image()` 不再自帶 image 預設值，未設 `DOCLING_IMAGE` 時跳過預拉——修正 arm64 在無 `.env` 時預拉一顆用不到的 CUDA image。
- `master-deploy.sh`：`DEPLOY_STEPS` 改為依編號順序執行，`08-backup-recovery` 移到 `09-monitoring-alerting` 之前（#21）。
- 非破壞性變更，`.env` 無需更名；Redis 與 docling 換 image 的注意事項見 Release Note。
- [Full Release Note](v3.2.0/RELEASE-NOTE.md)

## [v3.1.0] - 2026-08-18

- n8n：`N8N_SECRET` 更名為 `N8N_ENCRYPTION_KEY`，compose 端保留舊名 fallback 以免無聲換掉金鑰。
- n8n：以佔位值 `CHANGE_ME` 或未設定金鑰時，`deploy.sh` 拒絕啟動容器（`down` 不受影響）。
- 備份還原：解壓前先清空目標目錄，附五層防呆與 `--no-clean` 逃生口。
- 備份：`tar --sparse`，Qdrant 稀疏檔不再於還原時膨脹（實測 3.9 MB → 1.2 GB）。
- 健康檢查：`curl -sL` 跟隨轉址，Portainer 埠改讀 `PORTAINER_PORT`。
- 備份／還原／排程三支腳本補上執行權限。
- **破壞性變更**：`.env` 必須更名 n8n 金鑰，升級請見[遷移指南](MIGRATION.md)第 9、10 節。
- [Full Release Note](v3.1.0/RELEASE-NOTE.md)

## [v3.0.0] - 2026-08-13

- 三份平台 compose stack 合併為單一 `deployments/compose-stack/`，以 `TIGER_PLATFORM` 選擇平台。
- OpenWebUI 改為單一容器多 uvicorn worker，新增一次性 migration 服務。
- Lemonade 收斂為 AMD 專屬模組。
- MQTT broker 啟用認證。
- 修正多項因三份副本漂移而長期存在的監控與健康檢查缺陷。
- 新增 `lib/log.sh`：日誌與顏色收斂成單一來源，各腳本不再各自複製一份。
- **破壞性變更**，升級請見 [遷移指南](MIGRATION.md)。
- [Full Release Note](v3.0.0/RELEASE-NOTE.md)

## [v2.0.0] - 2026-08-05

- 移除 Node-RED 及相關的部署、監控與備份流程。
- 將 n8n、OpenWebUI 與 Grafana 移至各自獨立的 PostgreSQL database。
- 新增資料庫 migration 與多資料庫備份／還原功能。
- 修正 NVIDIA／ARM64 DCGM Exporter 權限問題。
- [Full Release Note](v2.0.0/RELEASE-NOTE.md)

## [v1.3.0] - 2026-07-26

- 新增 n8n Prometheus metrics 與 Grafana dashboard。
- 新增 Grafana Alloy，將容器 stdout／stderr 傳送至 Loki。
- 強化 PostgreSQL schema 初始化與 n8n 安全設定。
- [Full Release Note](v1.3.0/RELEASE-NOTE.md)

## [v1.2.1] - 2026-06-28

- 修正 NVIDIA 與 ARM64 Lemonade deployer 的 AMD GPU guard。
- [Full Release Note](v1.2.1/RELEASE-NOTE.md)

## [v1.2.0] - 2026-06-28

- 導入 self-guarding init 與一致的安裝／重開機流程。
- 將三種平台的 pre-flight advisor 統一更名為 `deploy.sh`。
- 更新部署文件、tuning file 路徑與環境設定範例。
- [Full Release Note](v1.2.0/RELEASE-NOTE.md)

## [v1.1.0] - 2026-06-28

- 為 AMD、NVIDIA 與 ARM64 compose stacks 的核心服務加入健康檢查。
- 同步 n8n、Qdrant、Lemonade 與環境設定行為。
- [Full Release Note](v1.1.0/RELEASE-NOTE.md)

## [v1.0.0] - 2026-06-12

- 支援 NVIDIA 多 GPU VRAM 加總。
- NVIDIA 與 ARM64 部署會自動略過 AMD 專用的 Lemonade module。
- 更新部署、錯誤復原與完整清除指引。
- [Full Release Note](v1.0.0/RELEASE-NOTE.md)

[v4.0.0]: https://github.com/TigerAI-Taiwan/OpenGenie-AI-Stack/compare/v3.2.0...v4.0.0
[v3.2.0]: https://github.com/TigerAI-Taiwan/OpenGenie-AI-Stack/compare/v3.1.0...v3.2.0
[v3.1.0]: https://github.com/TigerAI-Taiwan/OpenGenie-AI-Stack/compare/v3.0.0...v3.1.0
[v3.0.0]: https://github.com/TigerAI-Taiwan/OpenGenie-AI-Stack/compare/v2.0.0...v3.0.0
[v2.0.0]: https://github.com/TigerAI-Taiwan/OpenGenie-AI-Stack/compare/v1.3.0...v2.0.0
[v1.3.0]: https://github.com/TigerAI-Taiwan/OpenGenie-AI-Stack/compare/v1.2.1...v1.3.0
[v1.2.1]: https://github.com/TigerAI-Taiwan/OpenGenie-AI-Stack/compare/v1.2.0...v1.2.1
[v1.2.0]: https://github.com/TigerAI-Taiwan/OpenGenie-AI-Stack/compare/v1.1.0...v1.2.0
[v1.1.0]: https://github.com/TigerAI-Taiwan/OpenGenie-AI-Stack/compare/v1.0.0...v1.1.0
[v1.0.0]: https://github.com/TigerAI-Taiwan/OpenGenie-AI-Stack/releases/tag/v1.0.0
