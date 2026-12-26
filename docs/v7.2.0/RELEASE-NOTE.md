# OpenGenie AI Stack v7.2.0

本版沒有任何 compose 變更（no compose change; aligns with Open-AI-Stack v7.2.0）。
從 v6.0.2 直接升級時，會一次帶入 v6.0.3 到 v7.1.0 的改動，重點列在下面。

## What's Changed

- 沒有 compose 變更：部署內容與 v7.1.2 相同。上游這一版只更新入口頁，OpenGenie 沒有這個模組。
- 從 v6.0.2 升級會一併取得：
  - [v7.1.0](https://github.com/TigerAI-Taiwan/OpenGenie-AI-Stack/blob/main/docs/v7.1.0/RELEASE-NOTE.md)：n8n 改用 `N8N_WEBHOOK_URL`，**需要 n8n 2.30.0 以上**。
  - [v7.0.0](https://github.com/TigerAI-Taiwan/OpenGenie-AI-Stack/blob/main/docs/v7.0.0/RELEASE-NOTE.md)：新增 `update.sh`，一個指令更新、接續與退回。
  - [v6.0.5](https://github.com/TigerAI-Taiwan/OpenGenie-AI-Stack/blob/main/docs/v6.0.5/RELEASE-NOTE.md)：host-setup 結尾提醒 sshd；AMD 的 docling 拿掉 `HSA_OVERRIDE_GFX_VERSION`。
  - [v6.0.3](https://github.com/TigerAI-Taiwan/OpenGenie-AI-Stack/blob/main/docs/v6.0.3/RELEASE-NOTE.md)：host-setup 拒絕把操作者家目錄或 `BASE_DIR` 當成資料目錄。

## 升級注意

從 v7.1.x 升級：不需要任何動作。

從 v6.0.2 升級：

> 已知問題：本版的 `update.sh` 在網路較慢的主機會停在 `Cannot reach https://pypi.org/simple/`。下面第 3 步的指令也一樣，請直接更新到 [v7.2.1](https://github.com/TigerAI-Taiwan/OpenGenie-AI-Stack/blob/main/docs/v7.2.1/RELEASE-NOTE.md)。

1. 確認 `.env` 的 `MODELS_DIR`、`N8N_DIR`、`FILES_DIR`、`MQTT_HOST_DIR` 不是操作者家目錄本身，也不是 `BASE_DIR` 本身或上層。是的話先搬資料、改 `.env`。
2. 執行 `docker exec n8n-main n8n --version`。低於 2.30.0 時先備份，再重拉 n8n image。
3. 以操作者身分在 repo 目錄執行（v6.0.2 還沒有 `update.sh`，所以第一次要這樣跑）：

   ```bash
   git fetch --tags https://github.com/TigerAI-Taiwan/OpenGenie-AI-Stack.git
   f="$(mktemp)" && git show v7.2.0:deployments/compose-stack/update.sh > "$f" && bash "$f" v7.2.0; rm -f "$f"
   ```

4. 更新要求管理員跑 root 步驟、而 root 步驟因 `device_monitor.log` 停下時，照 v7.0.0 的「升級注意」第 4 點處理。

從 v6.0.0 以前的版本升級：先照 [v6.0.0 Release Note](https://github.com/TigerAI-Taiwan/OpenGenie-AI-Stack/blob/main/docs/v6.0.0/RELEASE-NOTE.md) 的「升級注意」做。

**Rollback**：以 `update.sh` 更新的機器，執行 `bash deployments/compose-stack/update.sh --rollback`。只退回程式與 image，資料庫 migration 不會復原。
