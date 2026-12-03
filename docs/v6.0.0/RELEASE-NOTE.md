# OpenGenie AI Stack v6.0.0

本版的主題是「rootless 部署」：需要 root 的動作全部收進一個入口 `sudo bash master-deploy.sh host-setup [<模組>]`，
由管理員跑一次；日常的 `init`／`all`／`app`／各模組 `deploy.sh` 改由 docker 群組裡的一般帳號（下稱「操作者」）執行，不再碰 sudo。
VRAM purge 排程、RAG 的 `@reboot` 監控與 tiger-monitor 都搬到操作者層（操作者的 crontab、`systemd --user`）。

**這是破壞性版本。** 舊版以 root 部署的機器，stack 目錄、`.venv`、備份、cron 與 systemd unit 都屬於 root；
不先交還給操作者、不跑 host-setup，新版的 `all` 會被 pre-deploy 擋下。請先讀完「升級注意」再動手。

## What's Changed

- 新增 `master-deploy.sh host-setup [<模組>]`（需 root）：先跑 Phase 00（驅動／Docker），再跑每個 `<模組>/host-setup.sh`，成功後寫戳記 `/etc/tigerai/host-setup/<模組>`。Phase 00 回 `10` 代表驅動剛裝好、要 reboot 後重跑。
- `master-deploy.sh` 權限分流：`host-setup`／`system`／`backup`／`restore` 需要 root；`init`／`pre-deploy`／`all`／`app`／`restart`／`status`／`check`／`clean` 需要能用 docker，且以 root（sudo）執行 `all`／`app`／`restart` 時會 WARN。`init` 拒絕以 root 執行，且 Phase 00 的 host-setup 沒完成（驅動未就緒）前不會跑 advisor。
- `DEPLOY_STEPS` 不再包含 Phase 00：`all`＝Phase 01 → 10，然後安裝排程；`app`＝Phase 01 → 10、不裝排程。
- 新增 `lib/host-setup.sh`：戳記版本（`HOST_SETUP_VERSION`）、操作者 crontab（每行帶 ` # tigerai:<標記>`，只換自己的標記）、linger 與 `systemd --user` unit 的共用函式。
- 新增各模組的 `host-setup.sh`：`03-ai-core`（Lemonade 的 `MODELS_DIR`）、`05-automation-n8n`（n8n 資料目錄）、`06-rag-stack-docling-qdrant-mosquitto`（docling／qdrant／mosquitto 資料目錄、python3-venv、移除舊的 root `@reboot` 行；AMD 另裝 git／make）、`08-backup-recovery`（`BACKUP_ROOT`、每日備份排程、移除舊的 root vram-purge 行）、`09-monitoring-alerting`（mosquitto-clients、移除舊的 root unit、開 linger）。
- 新增／擴充 pre-deploy：`03-ai-core/lemonade/pre-deploy.sh`、`08`、`09` 為新檔；`05`、`06` 加上資料目錄與 host 層檢查。缺項一律印 `[MISSING] <模組>/<項目>` 並附 `sudo bash …/master-deploy.sh host-setup <模組>`。
- 部署腳本不再呼叫 sudo：建目錄、apt、chown 都改由 host-setup 做；deploy 只檢查，缺東西就 ERROR 並指向 host-setup。
- `08-backup-recovery`：**新增每日 02:00 的 root 備份排程** `/etc/cron.d/tigerai-backup`（`TIGER_BACKUP_OWNER=<操作者>`），備份結果交給操作者；VRAM purge 改裝在操作者的 crontab（標記 `vram-purge`）。
- `09-monitoring-alerting`：tiger-monitor 改成操作者的 `systemd --user` unit（`~/.config/systemd/user/tiger-monitor.service`，`WantedBy=default.target`）；不再自己 apt 裝 mosquitto-clients，缺少時只降級為本機探測。
- `06-rag-stack-docling-qdrant-mosquitto`：`monitor_device.py` 的 `@reboot` 改裝在操作者的 crontab（標記 `rag-monitor`）；`.venv` 以操作者身分建立；AMD 的 Docling ROCm image 以操作者身分 `make`。
- `00-system-setup-gpu-driver-and-docker`：「驅動是否就緒」的判斷搬進 00 的 `deploy.sh`；三平台的 `usermod -aG docker,render,video` 改加 `SUDO_USER`（原本加到 root），並移到 Docker 安裝守衛之外，Docker 已裝的機器重跑也補得到群組。
- 新增 `migrations/rootless-migrate.sh`：一次性、可重跑，預設只列出，`--apply` 把舊版 root 擁有的檔案交還操作者；退出碼 0 無待辦／1 有待辦／2 無法執行或失敗。
- `deployments/tiger-deploy.sh`：新增 `sudo bash tiger-deploy.sh host-setup [<模組>]`（exit 10 原樣傳出；偵測不到平台時要求明確指定，不再預設 arm64）；無參數時以操作者身分經 `master-deploy.sh init` 跑 advisor，最後提示 `bash …/master-deploy.sh all`。
- 各模組 usage 與提示字串的 `sudo`／`sudo -E` 改為 `bash`。
- **破壞性變更**：既有機器要先跑 `rootless-migrate.sh --apply` 與完整的 `host-setup`，操作者重新登入後才能部署。

## 升級注意

請照順序做。以下指令都在 `deployments/compose-stack` 下執行，`sudo` 一律從**之後要操作 stack 的帳號**下（那個帳號就是操作者，腳本以 `SUDO_USER` 判斷；不要直接以 root 登入執行）。

0. **`git pull` 取得新版。** 舊版若是以 `sudo git pull` 更新，repo 屬於 root，操作者 `git pull` 會報 `detected dubious ownership`：這一次請用 `sudo git pull`，下一步會把 repo 一併交還。
1. **跑遷移腳本，先看再執行：**

   ```bash
   sudo bash migrations/rootless-migrate.sh            # 只列出，不動任何東西
   sudo bash migrations/rootless-migrate.sh --apply    # 把 root 擁有的檔案交還操作者
   ```

   - `[1/3]` 把 stack 目錄（`.env`、`tiger-tuning.env`、各模組 `.venv`）、repo 根（含 `.git`）、`DOCLING_BUILD_DIR` 與它的父目錄、`BACKUP_ROOT` 與既有備份裡屬於 root 的項目 `chown` 給操作者（不跟 symlink）。
   - 下列路徑一律標 `CONFLICT` 不動（規則都在 `lib/host-setup.sh`，host-setup 與遷移腳本共用）：
     - 所有路徑：`/`、頂層目錄（例如 `/opt`、`/srv`、`/home`）、系統目錄與其底下（`/etc`、`/usr`、`/bin`、`/sbin`、`/lib*`、`/boot`、`/dev`、`/proc`、`/sys`、`/run`、`/var/lib`、`/var/log`、`/var/run`、`/var/spool`、`/var/cache`、`/var/backups`、`/var/mail`、`/root`）。
     - repo 根：另外不可是 `BASE_DIR` 本身或上層，也不可在 `BASE_DIR` 底下（`BASE_DIR/build` 底下除外）——那些是容器 uid 擁有的資料。
     - `BACKUP_ROOT`：另外不可是 `BASE_DIR` 本身、上層或底下（含 `BASE_DIR/build`），也不可是任何帳號（uid ≥ 1000 與操作者）的家目錄或家目錄的上層；家目錄**底下**的專用子目錄可以。預設 `/opt/tigerai/backups` 通過。
     - `DOCLING_BUILD_DIR`：它本身與父目錄都要過第一條，且只能在 `BASE_DIR/build/` 底下或 `BASE_DIR` 之外（`BASE_DIR/docling-serve`、`BASE_DIR/build` 會被拒；`DOCLING_BUILD_DIR=/opt/docling-serve` 的父目錄 `/opt` 是頂層目錄，也被拒）。預設 `<BASE_DIR>/build/docling-serve` 通過。
     - 08 的 host-setup、pre-deploy 與每日備份對 `BACKUP_ROOT`，06 的 host-setup 對 `DOCLING_BUILD_DIR`，都用同一條規則；host-setup 遇到時直接 ERROR，pre-deploy 列 `[MISSING]`，每日備份在建立任何東西之前就停止。03 的 `MODELS_DIR`、05 的 `N8N_DIR`／`FILES_DIR`、06 的資料目錄（含 `MQTT_HOST_DIR`）會被遞迴 chown，也要過第一條。
   - 操作者穿不過 `BACKUP_ROOT` 上層的某個目錄時（見下面的「先處理上層目錄」），也會列成 `CONFLICT` 並附 `sudo chmod` 提示，不會自動放寬。
   - `[2/3]` 舊的 root 排程（`monitor_device.py`、`vram-purge.sh`）與 `/etc/systemd/system/tiger-monitor.service` 只列為 `HOST`，由下一步的 host-setup 移除。
   - `[3/3]` 列出戳記缺少或過舊的模組。
   - 這一步之後 `--apply` 回 `1` 是**預期的**（`HOST` 與戳記還待 host-setup 處理）。
   - 主機上沒有 `crontab` 指令（沒裝 cron）時，`[2/3]` 印 `SKIP no crontab command` 後繼續，不算錯誤。

   **先處理上層目錄。** 跑過備份的舊主機，`/opt/tigerai` 通常是 `root:root 700`（舊版備份以 `umask 077` 建立），操作者穿不過就看不到自己的備份；
   這時遷移腳本會列出 `CONFLICT … cannot traverse /opt/tigerai`，下一步的 host-setup 也會在 08 停下（08 之後的模組不會執行）。那個目錄不一定是 TigerAI 的，所以不自動放寬；
   確認可以放寬後照提示執行（例如 `sudo chmod o+x /opt/tigerai`，或提示的 `u+x`／`g+x`），再進行下一步。

2. **跑完整的 host-setup：**

   ```bash
   sudo bash master-deploy.sh host-setup
   ```

   驅動早已就緒的機器，Phase 00 會直接回 0、接著跑完各模組。回 `10` 代表驅動剛裝好：`sudo reboot` 後重跑同一行。
   偵測不到平台時帶上 `TIGER_PLATFORM`（例如 `sudo TIGER_PLATFORM=nvidia bash master-deploy.sh host-setup`）。
3. **操作者登出再登入**，讓 `docker` 群組生效（`id -nG` 應包含 `docker`）。
4. **以操作者身分部署（不加 sudo）：**

   ```bash
   bash master-deploy.sh init && bash master-deploy.sh all
   ```

   `all` 會重新安裝操作者層的排程與 tiger-monitor。可先單跑 `bash master-deploy.sh pre-deploy`，應為 0 項待補。
5. **確認：** `sudo bash migrations/rootless-migrate.sh` 應回 0（Done: nothing pending）；`crontab -l` 有帶 `# tigerai:` 標記的行；
   `systemctl --user status tiger-monitor` 在跑；`ls /etc/tigerai/host-setup/` 每個模組都有戳記；`cat /etc/cron.d/tigerai-backup` 指向這份 checkout。

常見狀況：

- **host-setup 在 08 停下（穿不過上層目錄）**：見步驟 1 的「先處理上層目錄」。chmod 之後重跑**完整的** `sudo bash master-deploy.sh host-setup`，不要只跑 `host-setup 08-backup-recovery`——08 停下時，它後面的 09 也還沒執行。
- **`BACKUP_ROOT`／`MODELS_DIR`／`N8N_DIR`／`FILES_DIR`／`DOCLING_BUILD_DIR`／`MQTT_HOST_DIR` 被拒**：規則見步驟 1 的 `CONFLICT` 清單。把 `.env` 的路徑改成專用目錄（`N8N_DIR` 的父目錄也要通過，所以至少在非系統目錄底下兩層），再重跑該模組的 host-setup。
- **既有配置會讓完整 host-setup 停下**（新規則刻意收緊，停下時後面的模組都不會執行）：
  - `BASE_DIR` 在系統目錄底下（例如 `BASE_DIR=/var/lib/tigerai`）：05、06 的資料目錄會被拒。只能把資料搬到非系統目錄（例如 `/srv/tigerai`、`/data/tigerai`），改 `.env` 的 `BASE_DIR` 後重跑完整 host-setup。
  - `BASE_DIR=/opt/tigerai`：**預設的** `BACKUP_ROOT=/opt/tigerai/backups` 落在 `BASE_DIR` 裡，08 會拒絕。在 `08-backup-recovery/.env`（或 stack `.env`）把 `BACKUP_ROOT` 改到 `BASE_DIR` 之外（例如 `/opt/tigerai-backups`）再重跑。
  - 舊版把 `BACKUP_ROOT` 設在 `BASE_DIR` 底下：同樣停在 08。改路徑後，舊備份留在原處，`restore` 看不到（它只列新的 `BACKUP_ROOT`）。要保留就先重跑 `sudo bash master-deploy.sh host-setup 08-backup-recovery` 建好新目錄，再搬過去：`sudo sh -c 'mv "<舊 BACKUP_ROOT>"/2* "<新 BACKUP_ROOT>"/'`（舊目錄是 root 0700，`2*` 要在 root 的 shell 裡展開），最後 `sudo chown -R <操作者>: <新 BACKUP_ROOT>`。
  - 路徑**中間**有一層是指到頂層掛載點的 symlink（例如 `<BASE_DIR>/node -> /nodedisk`，而 `N8N_DIR=<BASE_DIR>/node/n8n`）：05 要交給操作者的父目錄 `<BASE_DIR>/node` 解析後是頂層目錄 `/nodedisk`，會被拒。解法是讓 `.env` 的路徑**最後一段**才是 symlink（例如 `<BASE_DIR>/node` 用實體目錄、`<BASE_DIR>/node/n8n -> /nodedisk/n8n`），或把掛載點改到至少兩層的位置（例如 `/mnt/nodedisk`）。
- **資料目錄是 symlink**（例如 `<BASE_DIR>/models -> /models`、`<BASE_DIR>/node/n8n -> /mnt/n8ndata`、`<BASE_DIR>/qdrant -> /qdrant`）：host-setup 不跟 symlink，連結本身與目標都不動（只就擁有者而言和舊版的 `chown -R` 一樣；舊版的 `chmod -R 775 <連結>` 會跟著改目標的模式，新版不會改模式），也不會因為目標在頂層掛載點而拒絕（只適用於最後一段是 symlink，中間層的情況見上一條）；05 交給操作者的是連結所在的父目錄（`.env` 寫的路徑），不是目標的父目錄。目標擁有者不對時，host-setup 會 WARN、pre-deploy 列 `[MISSING]`，兩者都提示自己執行 `sudo chown -R <uid:gid> <目標>`（05 為 `1000:1000`、03 為操作者、06 的 docling 為 `1001:1001`、mosquitto 為 `1883:1883`）。操作者穿不過目標或它的上層時（例如目標是 `1000:1000 750`、操作者 uid 不是 1000），pre-deploy 會列 `[MISSING]` 並提示 `sudo chmod o+x <目錄>`（確認可以放寬後執行），重跑 host-setup 不會改善。路徑裡的 `..`、`//` 仍會先正規化，所以 `/srv/aa/..` 這類寫法照樣被拒。
  - **symlink 的目標不會被備份**：tar 只把連結本身打包進去。每日備份遇到資料目錄底下指向外部目錄的 symlink 會 WARN「`<連結> -> <目標> is not backed up; add <目標> to DATA_DIRS`」，但結果判定不變。要備份就把目標加進 `DATA_DIRS`，例如 `DATA_DIRS='/home/wrt/TigerAI /qdrant /mnt/n8ndata'`；各項的 basename 不可重複（封存檔名以 basename 命名，重複的那一項會被跳過並標 INCOMPLETE）。
- **換了 repo 位置**：每日備份排程寫的是 `backup-tigerai.sh` 的絕對路徑；搬動 checkout 後 pre-deploy 會報 `08-backup-recovery/backup-cron`，重跑 `host-setup 08-backup-recovery` 即可。
- **改了 `.env` 的 `MODELS_DIR`、`DOCLING_BUILD_DIR` 或 `BACKUP_ROOT`**：重跑對應模組的 host-setup。
- 手動備份／還原仍需 root：`sudo bash master-deploy.sh backup`、`sudo bash master-deploy.sh restore …`。

**Rollback**：`rootless-migrate.sh` 只改擁有者，不刪任何東西；host-setup 移除的只有舊的 root 排程與 root unit，舊版部署時會重新安裝。要退回 v5.0.1：

1. 以操作者身分移除操作者層的項目，避免與舊版重複執行：`TIGER_PLATFORM=<amd|nvidia|arm64> bash 09-monitoring-alerting/deploy.sh down` 停掉並移除 tiger-monitor 的 user unit（只動 09，不停其他容器）；再用 `crontab -e` 刪掉帶 `# tigerai:vram-purge`、`# tigerai:rag-monitor` 的兩行。
2. 不要每日備份排程的話：`sudo rm -f /etc/cron.d/tigerai-backup`（舊版沒有這個排程）。
3. 切回舊版程式，照舊版流程 `sudo -E bash master-deploy.sh all`。檔案屬於操作者不影響 root 執行；`/etc/tigerai/host-setup/` 的戳記舊版不會讀，可留可刪。

行為變更（不需要動作，但要知道）：

- **每日 02:00 自動備份**是新功能：備份寫到 `BACKUP_ROOT`（預設 `/opt/tigerai/backups`），log 在 `/var/log/tigerai-backup.log`；超過 `RETENTION_DAYS` 天的備份會在每次備份時清掉（只清 `BACKUP_ROOT` 第一層、名稱為 `YYYYMMDD_HHMMSS` 的日期目錄）。
  - **保留舊備份**：這次有 tar 硬失敗（exit ≥ 2）、資料庫 dump 失敗或 postgres 容器沒在跑時，會 WARN「skipped retention because …」並**不清**舊備份，避免持續失敗把最後的好備份清光；`DATA_DIRS` 裡有目錄不存在（打錯字、資料碟沒掛上）時也一樣不清。只有 tar exit 1（檔案在打包時變動）仍照常清。
  - **長時間停機**：postgres 停著（或 DB dump 持續失敗）的期間，每晚仍會多一份備份而且不清舊的；預設 `DATA_DIRS` 是整個 `BASE_DIR`（含模型），磁碟可能被填滿。`master-deploy.sh clean` 不會移除這個排程：長時間停機前請 `sudo rm -f /etc/cron.d/tigerai-backup`（恢復時重跑 `sudo bash master-deploy.sh host-setup 08-backup-recovery` 就會裝回），或留意磁碟與 `/var/log/tigerai-backup.log`。
  - **容量**：`DATA_DIRS` 預設是整個 `BASE_DIR`，包含模型（`models`）與 Docling build 目錄（`build`）；每天一份、保留 `RETENTION_DAYS` 天。請先用 `du -sh <BASE_DIR>` 估算，必要時在 `08-backup-recovery/.env`（或 stack `.env`）設定 `DATA_DIRS` 只列要備份的目錄（以空白分隔，整個值加引號，例如 `DATA_DIRS='/home/wrt/TigerAI/qdrant /home/wrt/TigerAI/node'`）。資料目錄若是 symlink，目標不會被備份，要另外把目標加進 `DATA_DIRS`（見常見狀況的「資料目錄是 symlink」）。
  - **活資料**：服務執行中打包時，GNU tar 可能回報「file changed as we read it」（exit 1）。這時那個目錄的備份仍會保留，但結果標為 INCOMPLETE（cron 回非 0）；其他目錄照常備份。tar 的其他錯誤會刪掉該目錄的不完整封存，同樣標 INCOMPLETE、繼續處理其他目錄。
  - **權限邊界**：這個 root 排程會執行這份 checkout 裡的 `backup-tigerai.sh`，並讀取 stack 與 `08-backup-recovery` 的 `.env`。能寫入 checkout 的帳號，就能讓 root 在下一次 02:00 執行任意指令；checkout 不可讓操作者以外的帳號寫入（不要設成群組或其他人可寫）。
- tiger-monitor 的 log 改用 `journalctl --user -u tiger-monitor`（以操作者身分）。
- `09` 的 user unit 不能排在系統的 `mosquitto.service` 之後；broker 還沒起來時靠 `Restart=always` 重試。

## Release Details

### 三層分工

| 層 | 誰跑 | 做什麼 |
|---|---|---|
| `host-setup` | 管理員 `sudo bash master-deploy.sh host-setup [<模組>]` | 00（驅動／Docker）＋各 `<模組>/host-setup.sh`：建資料目錄並設擁有者、apt 裝套件、移除舊版 root 的排程與 unit、開 linger；成功後由 master 寫戳記 |
| `pre-deploy` | 操作者；`all`／`app` 前自動跑，也可單跑 | 唯讀檢查；缺項印 `[MISSING] <模組>/<項目>` 並附 host-setup 指令 |
| `deploy` | 操作者（docker 群組） | 起容器、裝操作者層的排程與 `systemd --user` unit；不呼叫 sudo |

### 戳記與版本

- 每支 `host-setup.sh` 有一行 `HOST_SETUP_VERSION=<n>`（以 `sed` 讀取，不 source）。root 步驟改變、既有機器必須重跑時才調高；戳記版本較舊的模組會被 pre-deploy 報出。
- 本版的版本：Phase 00 為 `2`、`08-backup-recovery` 為 `2`，其餘為 `1`。
- 指定模組時（`host-setup <模組>`）只跑該模組；Phase 00 的戳記只在驅動就緒、00 回 0 時寫入。

### 操作者層

- 操作者在 sudo 下是 `SUDO_USER`，以一般帳號執行時是自己；以 root 直接登入時判斷不出操作者，相關動作會停下。
- crontab 的每一行帶 ` # tigerai:<標記>`，安裝時只替換同標記的行；沒有標記的舊行不會被動到，08 會對殘留的 vram-purge 行提出 WARN。
- `systemd --user` 需要 linger（09 的 host-setup 開啟）與執行中的 user manager；沒有時部署會停下並指向 host-setup。

### `rootless-migrate.sh`

上游同名腳本的 OpenGenie 版：放在平的 `migrations/` 下，拿掉上游專屬模組的秘密檔清理與目錄檢查，只做三步（交還擁有者、檢查舊的 root 排程與 unit、列出戳記）。預設 dry-run、`--apply` 才改；可重跑，完成的項目顯示 `OK`。
