# OpenGenie AI Stack v6.0.1

本版沒有任何 compose 變更（no compose change; aligns with Open-AI-Stack v6.0.1）。
版號與上游 Open-AI-Stack v6.0.1 對齊；上游這一版把 OpenWebUI 從 0.11.4 升到 0.13.4，OpenGenie 不需要跟著改。

## What's Changed

- 沒有 compose 變更：部署腳本、compose 檔、`.env.<platform>.example` 都與 v6.0.0 相同。
- 版號對齊上游 Open-AI-Stack v6.0.1。

## 升級注意

從 v6.0.0 升級：不需要任何動作。
從 v6.0.0 以前的版本升級：照 [v6.0.0 Release Note](../v6.0.0/RELEASE-NOTE.md) 的「升級注意」做即可，本版沒有額外步驟。

## Release Details

### 為什麼 OpenGenie 不需要移植 OpenWebUI 0.13.4

上游的改動只有兩處：把 OpenWebUI image 釘住的 digest 換成 0.13.4 的版本（tag 仍是 `latest`），以及更新 compose 裡「Last verified against」的版本註解。

OpenGenie 的 OpenWebUI 用的是浮動 tag `ghcr.io/open-webui/open-webui:main`（`04-ai-interface-openwebui/docker-compose.base.yaml` 的預設值，以及三份 `.env.<platform>.example` 的 `OWUI_IMAGE`），本來就不釘版本，每次重新拉 image 都會拿到當時的最新版，所以沒有可移植的 digest。

⚠️ 這也代表 OpenGenie 重新拉 image 時，可能一次跨過好幾個 OpenWebUI 版本。0.11.4 → 0.13.4 之間約有 19 支資料庫 schema migration，而且不可逆。這是浮動 tag 原本就有的狀態，不是本版造成的；重新拉 image 前請先備份（`sudo bash master-deploy.sh backup`）。

上游同檔另外加了一個給上游專屬換版功能用的容器 label，OpenGenie 沒有那個功能，不移植。
