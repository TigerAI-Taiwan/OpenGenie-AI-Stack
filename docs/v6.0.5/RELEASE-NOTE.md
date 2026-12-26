# OpenGenie AI Stack v6.0.5

本版有兩項改動：完整的 host-setup 結尾會提醒主機缺少可遠端登入的 sshd；AMD 的 docling 不再強制覆寫 GPU 版本。

## What's Changed

- `sudo bash master-deploy.sh host-setup`（不帶模組）跑完後檢查 sshd。沒裝 `openssh-server`、沒有 sshd 在聽，或只聽 loopback 時，印出 WARN 與對應的修法。
- `06-rag-stack-docling-qdrant-mosquitto/docker-compose.amd.yaml`：docling 拿掉 `HSA_OVERRIDE_GFX_VERSION=12.0.0`。nvidia／arm64 沒有變更。

## 升級注意

從 v6.0.4 升級，AMD 主機要以操作者身分重新部署 06，docling 容器會重建：

```bash
cd deployments/compose-stack
TIGER_PLATFORM=amd bash 06-rag-stack-docling-qdrant-mosquitto/deploy.sh all
```

其他平台不需要任何動作。

**Rollback**：退回 v6.0.4 後，AMD 主機重新部署 06。

## Release Details

### sshd 提醒

沒有 sshd 的機器出問題時無法遠端維護，WebSSH 也連不上。這個檢查只提醒：不安裝套件、不改設定，也不影響 exit code。
帶模組名稱的 `host-setup <模組>` 不做這個檢查；主機沒有 `dpkg-query` 或 `ss` 時跳過對應的部分。

### `HSA_OVERRIDE_GFX_VERSION`

這個值是針對單一卡型（gfx1200 系列）的調校，卻套用到所有 AMD 主機。上游在 RX 7900 XT（gfx1100）實測，帶著它 docling 會卡在載入、不監聽 5001；拿掉後約 20 秒就 healthy。
上游檢查過的本機建置 ROCm image 已支援 gfx1100／1200／1201，不需要覆寫。較舊的 image 支援的卡型可能不同；重新部署後請確認 docling 是 healthy。
