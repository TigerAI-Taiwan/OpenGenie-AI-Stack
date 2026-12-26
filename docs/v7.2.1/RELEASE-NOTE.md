# OpenGenie AI Stack v7.2.1

本版修正 `update.sh` 的連外檢查：網路較慢的主機會被誤判為連不到 PyPI，因而無法更新。服務與 compose 檔沒有變更。

## What's Changed

- `deployments/compose-stack/update.sh`：PyPI 的檢查網址由 `https://pypi.org/simple/` 改為 `https://pypi.org/simple/pip/`。

## 升級注意

從 v7.2.0 升級：以操作者身分在 repo 目錄執行 `bash deployments/compose-stack/update.sh v7.2.1`。v7.2.0 的主機也可以這樣更新，因為連外檢查用的是目標版本的腳本。

從 v6.0.2 升級：先做 [v7.2.0 Release Note](https://github.com/TigerAI-Taiwan/OpenGenie-AI-Stack/blob/main/docs/v7.2.0/RELEASE-NOTE.md) 「升級注意」的第 1、2 步，第 3 步改用下面的指令：

```bash
git fetch --tags https://github.com/TigerAI-Taiwan/OpenGenie-AI-Stack.git
f="$(mktemp)" && git show v7.2.1:deployments/compose-stack/update.sh > "$f" && bash "$f" v7.2.1; rm -f "$f"
```

之後的第 4 步（root 步驟因 `device_monitor.log` 停下時的處理）照 v7.2.0 做。

**Rollback**：執行 `bash deployments/compose-stack/update.sh --rollback`，回到更新前的版本。只退回程式與 image，資料庫 migration 不會復原。從 v7.2.0 升上來的主機，兩版的部署內容相同。

## Release Details

### 為什麼會誤判

`https://pypi.org/simple/` 是全部套件的索引，約 50 MB。檢查要求在 15 秒內下載完，下載速度低於約 27 Mbps 就會逾時；即使 PyPI 已經回應 200，仍顯示 `Cannot reach https://pypi.org/simple/` 並停下，主機不會有任何改動。
新網址只有約 110 KB，仍然是 pip 實際使用的路徑。
