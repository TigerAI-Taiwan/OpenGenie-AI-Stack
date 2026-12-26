# OpenGenie AI Stack v7.1.1

本版沒有任何 compose 變更（no compose change; aligns with Open-AI-Stack v7.1.1）。

## What's Changed

- 沒有 compose 變更：部署內容與 v7.1.0 相同。
- 版號對齊上游 Open-AI-Stack v7.1.1；上游這一版主要修正 K3s 的更新流程，OpenGenie 只有 compose。

## 升級注意

從 v7.1.0 升級：不需要任何動作。
上游這一版也讓 git 忽略 06 的 log，OpenGenie 尚未套用；`update.sh` 的 root 步驟因此被擋下時，處理方式見 [v7.0.0 Release Note](../v7.0.0/RELEASE-NOTE.md) 的「升級注意」第 4 點。
