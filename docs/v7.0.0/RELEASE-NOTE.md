# OpenGenie AI Stack v7.0.0

本版新增 `deployments/compose-stack/update.sh`：一個指令完成更新，停下時可以接續，也可以退回上一版。

## What's Changed

- 新增 `update.sh [vX.Y.Z]`：從上游抓取 release、核對 tag、記下目前的 commit、檢出，再執行 `pre-deploy` → `all` → `check`。不帶版本時更新到上游最新的 tag。
- `update.sh resume`：補完缺少的設定值，或管理員跑完 root 步驟之後，從停下的地方接續。
- `update.sh --rollback`：回到上次更新前的 commit 並重新部署。
- `sudo bash update.sh host-setup`：root 步驟，只跑上一步列出的模組。
- 四份 README 新增更新說明，`master-deploy.sh` 的用法說明也列出 `update.sh`。
- 上游這一版的模型管理 API（model-manager）沒有移植。

## 升級注意

1. **第一次使用**：已安裝的版本還沒有 `update.sh`，要從 repo 目錄執行新版的那一份，指令見 [README](../../README.md) 的「Update to a new release」。
2. **主機條件**：HEAD 要停在 v6.0.0 以上的 release tag（用 `git describe --tags --exact-match` 確認）；已追蹤的檔案不能有修改（`.env` 與 `tiger-tuning.env` 不受影響）；要能連到 GitHub、Docker Hub、PyPI 與 ghcr.io。
3. **root 步驟要從操作者的帳號執行 `sudo`**：腳本以 `SUDO_USER` 找更新的狀態檔，用其他帳號執行會停下。
4. **已知問題：root 步驟可能被 `device_monitor.log` 擋下。** 06 的 `@reboot` 監控會把 log 寫在模組目錄裡，git 沒有忽略它，root 步驟因此回 `2`，訊息是 `The work tree has changes or untracked files`。以操作者身分在 repo 目錄執行一次下面的指令，再重跑 root 步驟：

   ```bash
   echo '/deployments/compose-stack/06-rag-stack-docling-qdrant-mosquitto/device_monitor.log' >> .git/info/exclude
   ```

**Rollback**：`--rollback` 只退回程式與 image，資料庫 migration 不會復原。更新前請先備份（`sudo bash master-deploy.sh backup`）。

## Release Details

### 更新前的核對

- tag 的值以上游為準，只接受 annotated tag，而且 commit 必須在 `main` 的歷史上。本機同名 tag 與上游不同時會停下。
- git 設定把上游網址改寫到別處（`url.*.insteadOf`）時會停下。
- 執行的是目標版本自己的 `update.sh`。

### 結束碼

`0` 完成、`1` 需要人處理、`2` 有檢查無法執行、`3` 需要管理員跑 root 步驟、`10` 驅動剛裝好，要重新開機後再跑一次 root 步驟。

更新狀態與退回資訊放在操作者的 `~/.local/state/tigerai/update/`。
