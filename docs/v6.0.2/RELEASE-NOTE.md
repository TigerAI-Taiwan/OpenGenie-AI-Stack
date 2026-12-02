# OpenGenie AI Stack v6.0.2

本版只動 AMD 的 Lemonade（`03-ai-core/lemonade`）：新增 `LEMONADE_ALLOWED_ORIGINS`，讓瀏覽器用主機 IP 開 Lemonade 網頁時可以下載模型；
catalog 下載的 Hugging Face cache 改放進 cache volume，重建容器不再消失。nvidia／arm64 沒有變更。

## What's Changed

- `03-ai-core/lemonade/docker-compose.base.yaml`（edu 8800、rag 8801、embed 8802 三個服務）：
  - 新增 `TIGER_LEMONADE_ALLOWED_ORIGINS: ${LEMONADE_ALLOWED_ORIGINS:-}`，啟動時寫進 lemond 的 `config.json`（`"allowed_origins"`）。
  - 值含雙引號、反斜線或控制字元時，容器直接啟動失敗。
  - 新增 `HF_HOME: /var/cache/lemonade/huggingface`。
- `.env.amd.example`：在 `LEMONADE_API_KEY=` 之後新增 `LEMONADE_ALLOWED_ORIGINS=`（預設空）與說明註解。

## 升級注意

從 v6.0.x 升級：

1. 只在需要用主機 IP 開 Lemonade 網頁（例如下載模型）時，才在 stack `.env` 加一行：

   ```bash
   LEMONADE_ALLOWED_ORIGINS=http://<主機IP>:8800,http://<主機IP>:8801
   ```

   - 逗號分隔的完整 origin，每個 port 各列一筆。
   - **不要設 `"*"`**：`LEMONADE_API_KEY` 預設是空的，代表沒有驗證，設成 `*` 等於讓任何網站都能透過訪客的瀏覽器操作 Lemonade。
   - 不加這一行的行為與舊版相同（只有 `localhost` 能寫入）。
2. 以操作者身分重新部署 Lemonade，讓新的環境變數與啟動指令生效：

   ```bash
   cd deployments/compose-stack
   TIGER_PLATFORM=amd bash 03-ai-core/lemonade/deploy.sh all
   ```

從 v6.0.0 以前的版本升級：先照 [v6.0.0 Release Note](../v6.0.0/RELEASE-NOTE.md) 的「升級注意」做，再做上面兩步。

**Rollback**：退回 v6.0.1 後重新部署 Lemonade 即可；`.env` 多出來的 `LEMONADE_ALLOWED_ORIGINS` 舊版不會讀。
已經下載到 `/var/cache/lemonade/huggingface` 的 cache 留在 volume 裡，不會被刪。

## Release Details

### `allowed_origins`

lemond 只把 loopback 與容器自己的 IP 當成同源。瀏覽器用主機 IP 開 Lemonade 網頁時帶的 `Origin` 不算同源，
下載模型等寫入請求一律回 403。lemond 同名的環境變數已經 deprecated，所以改由啟動指令把值寫進 `config.json`。
`config.json` 寫壞時 lemond 會把它改名、靜默退回預設值，因此啟動指令先驗證，寧可讓容器起不來。

### Hugging Face cache

catalog 下載預設落在 `$HOME/.cache/huggingface`，那是容器的寫入層，重建容器就消失。
`HF_HOME` 指進原本的 cache volume（`CACHE_DIR=/var/cache/lemonade`）後，下載的檔案在重建後仍然保留。
