# OpenGenie AI Stack v6.0.3

本版補強 host-setup 的路徑守衛：`.env` 的資料目錄指到操作者家目錄或 `BASE_DIR` 時，不再把整棵目錄 `chown -R` 給服務帳號。沒有新的 env，也不必重跑 host-setup。

**有些以前能通過的路徑現在會被拒絕**，請先看「升級注意」。

## What's Changed

- `MODELS_DIR`（AMD）、`N8N_DIR`、`FILES_DIR`、`MQTT_HOST_DIR` 指到操作者家目錄本身，或 `BASE_DIR` 本身與上層時，host-setup 直接停下。放在 `BASE_DIR` 底下不受影響。
- 資料目錄是 symlink、目標又不安全（系統目錄、頂層目錄、家目錄、資料根）時，提示不再附上可以直接貼上執行的 `chown`／`chmod` 指令。
- `DOCLING_BUILD_DIR`（AMD）是 symlink 時，檢查並交給操作者的是設定值字面上的父目錄，與 `pre-deploy.sh`／`deploy.sh` 檢查的是同一個；目標的父目錄也要通過檢查。`migrations/rootless-migrate.sh` 用同一條規則。
- `MQTT_HOST_DIR` 是 symlink 時，不再建立、`chown` 或檢查目標底下的 `data`／`log`。
- `BACKUP_ROOT` 被拒時，若預設值 `/opt/tigerai/backups` 在這台主機也會被拒，就不再建議它。
- `tests/rootless-test.sh` 補上以上各項的斷言。

## 升級注意

1. 檢查 `.env`：`MODELS_DIR`、`N8N_DIR`、`FILES_DIR`、`MQTT_HOST_DIR` 若是操作者家目錄本身、`BASE_DIR` 本身或上層，下次跑 host-setup 會停下。要先把資料搬到專用目錄，再改 `.env`。
2. `MQTT_HOST_DIR` 是 symlink 的機器：自行確認目標底下的 `data`、`log` 存在，且擁有者是 `1883:1883`。`pre-deploy` 不會再提醒。

從 v6.0.0 以前的版本升級：先照 [v6.0.0 Release Note](../v6.0.0/RELEASE-NOTE.md) 的「升級注意」做。

**Rollback**：退回 v6.0.2 即可，本版不改任何資料格式。
