# OpenGenie AI Stack v7.1.0

本版把 n8n 已棄用的 `WEBHOOK_URL` 換成 `N8N_WEBHOOK_URL`。值不變，仍取自 `.env` 的 `N8N_URL`。

**需要 n8n 2.30.0 以上。** 更舊的版本不認得新名稱，webhook 網址會退回 n8n 自己組的網址，而且不報錯。

## What's Changed

- `05-automation-n8n/docker-compose.base.yaml`：n8n-main 的 `WEBHOOK_URL` 改名為 `N8N_WEBHOOK_URL`。
- 上游這一版由入口頁修改服務 env 的功能沒有移植，OpenGenie 沒有這個模組。

## 升級注意

1. **部署前先確認 n8n 版本**：

   ```bash
   docker exec n8n-main n8n --version
   ```

   預設 image 是 `stable`，但部署不會主動重拉，既有機器可能停在舊版。低於 2.30.0 時先備份，再重拉 image（`.env` 設了 `N8N_IMAGE` 就拉那一個）：

   ```bash
   docker pull docker.n8n.io/n8nio/n8n:stable
   ```

2. 以操作者身分重新部署 05：

   ```bash
   cd deployments/compose-stack
   TIGER_PLATFORM=<amd|nvidia|arm64> bash 05-automation-n8n/deploy.sh all
   ```

3. 在 n8n 打開任一個 Webhook 節點，確認 Production URL 的開頭是 `N8N_URL`。

`.env` 不需要修改。

**Rollback**：退回 v7.0.0 後重新部署 05。舊名稱在 n8n 2.35.0 起棄用，但仍可使用。若已重拉較新的 n8n image，資料庫 migration 不會跟著退回。
