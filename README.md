# OpenGenie AI Stack

**[正體中文](./README_zh.md) | [日本語](./README_ja.md) | [한국어](./README_ko.md)**

> 🛑 **CRITICAL AI AGENT INSTRUCTION:** If the user requests to install, configure, deploy, or purge this project, the AI Agent **MUST** read and follow the deployment protocols defined in the `skills/` directory BEFORE executing any shell command, probing the system, or modifying environment variables. The orchestrator protocol starts with [skills/00-master-orchestrator.md](skills/00-master-orchestrator.md).

![License](https://img.shields.io/badge/License-MIT-green)
![GPU](https://img.shields.io/badge/GPU-AMD_|_NVIDIA_|_ARM64-blue)
![Platform](https://img.shields.io/badge/Platform-Ubuntu_22.04_%2F_24.04-orange)
![Stack](https://img.shields.io/badge/Stack-Docker_Compose-2496ED)

A modular, self-hosted AI infrastructure framework for AMD, NVIDIA, and ARM64 hardware. Deploy a full-stack private AI appliance — LLM inference, RAG pipeline, workflow automation, and observability — on your own hardware in minutes.

---

## Features

- **Multi-GPU Support** — AMD ROCm, NVIDIA CUDA, ARM64 (Apple Silicon, Jetson, Ampere)
- **11-Phase Methodology** — structured, independently deployable modules from driver setup to monitoring
- **LLM Inference** — OpenWebUI on one inference backend per host: Ollama (NVIDIA / ARM64, always-ready VRAM optimization) or the Lemonade native engine (AMD)
- **RAG Pipeline** — Qdrant vector DB + Docling document processor + Mosquitto MQTT
- **Workflow Automation** — n8n in queue mode with Redis and distributed workers
- **Observability** — Grafana + Prometheus + Loki + cAdvisor + DCGM Exporter (GPU metrics)
- **One-Click Backup** — timestamped backup and restore for all persistent data
- **Auto Hardware Tuning** — HWI Advisor auto-detects hardware and generates optimal config

---

## Quick Start

### Prerequisites

- Ubuntu 22.04 / 24.04 LTS
- Docker Engine + Docker Compose v2
- GPU drivers installed (ROCm / CUDA / NVIDIA Container Toolkit)
- `sudo` access

### 1. Clone

```bash
git clone https://github.com/TigerAI-Taiwan/OpenGenie-AI-Stack.git
cd OpenGenie-AI-Stack
```

### 2. Configure

```bash
cd deployments/compose-stack

# Copy the example matching your hardware
cp .env.nvidia.example .env      # or .env.amd.example / .env.arm64.example

# Edit .env — replace all CHANGE_ME values with your own credentials
nano .env
```

The three examples are kept separate on purpose: the platforms define
different keys, and some keys must be absent rather than empty.

### 3. Host setup (administrator, once per host)

```bash
# Run with sudo from the account that will operate the stack: it becomes the operator (SUDO_USER)
sudo bash deployments/compose-stack/master-deploy.sh host-setup
```

Installs the GPU driver and Docker, adds the operator to the `docker` group, and
runs every module's root steps (data directories, the daily backup job, linger for
the monitor). Exit code `10` means the driver was just installed: reboot and run it
again. Log out and back in afterwards so the `docker` group takes effect.
On a fresh host the platform may not be detectable yet (no driver): set it, e.g.
`sudo TIGER_PLATFORM=nvidia bash deployments/compose-stack/master-deploy.sh host-setup`.

### 4. Calibrate and deploy (operator, no sudo)

```bash
# init = hardware calibration (writes tiger-tuning.env); all = Phase 01 → 10, then the cron jobs
bash deployments/compose-stack/master-deploy.sh init && bash deployments/compose-stack/master-deploy.sh all

# Or deploy an individual phase — set the platform yourself
TIGER_PLATFORM=nvidia bash \
  deployments/compose-stack/02-database-postgres-pgadmin/deploy.sh all
```

`master-deploy.sh` refuses to guess the platform. If `TIGER_PLATFORM` is
unset it stops with an error rather than picking one, because guessing wrong
pulls the wrong GPU image.

`bash deployments/tiger-deploy.sh` does the same calibration with platform
detection (`sudo bash deployments/tiger-deploy.sh host-setup` for the
administrator step). Upgrading a host deployed as root before v6.0.0: follow
[docs/v6.0.0/RELEASE-NOTE.md](docs/v6.0.0/RELEASE-NOTE.md) first.

### 5. Verify

```bash
bash deployments/compose-stack/master-deploy.sh check
```

### 6. Update to a new release (operator, no sudo)

```bash
# No version = the latest release tag upstream
bash deployments/compose-stack/update.sh [vX.Y.Z]
```

It fetches the release from the upstream repo, checks that the tag is annotated
and on `main`, records the current commit, checks out the release, then runs
`pre-deploy` → `all` → `check`. Tracked files must be unmodified (`.env` is not
tracked and is left alone). It prints the release notes to read for every version
it crosses. When it stops it says why and what to run next:

| Exit | Meaning | Next |
|:-:|---|---|
| 0 | Done | Read the health check output |
| 1 | A value is missing, a tracked file is modified, or deploy / health check failed | Fix it, then `bash deployments/compose-stack/update.sh resume` (or run the update again if it says nothing changed) |
| 2 | A check could not run (corrupt state file, checkout failed) | Follow the message |
| 3 | A module needs host-setup | Administrator: `sudo bash deployments/compose-stack/update.sh host-setup`, then the operator runs `resume` |
| 10 | (root step) driver installed | Reboot and re-run the root step |

To go back: `bash deployments/compose-stack/update.sh --rollback` returns to the
commit before the last update and redeploys. Only code and images go back;
database migrations are not undone.

The host must be on a release tag (`git describe --tags --exact-match`) of
v6.0.0 or later. The first time, the installed version has no `update.sh`; run
the new release's copy from the repo directory:

```bash
git fetch --tags https://github.com/TigerAI-Taiwan/OpenGenie-AI-Stack.git
f="$(mktemp)" && git show vX.Y.Z:deployments/compose-stack/update.sh > "$f" && bash "$f" vX.Y.Z; rm -f "$f"
```

---

## 11-Phase Architecture

| Phase | Layer | Components |
|:-----:|-------|------------|
| 00 | HWI Advisor | Auto hardware calibration, tuning profile |
| 00 | Foundation | Driver setup, Docker |
| 01 | Infrastructure | Portainer, WebSSH |
| 02 | Database | PostgreSQL 17, pgAdmin 4, Redis |
| 03 | AI Core Engine | Inference backend: Ollama (NVIDIA / ARM64) or Lemonade (AMD) |
| 04 | AI Interface | OpenWebUI |
| 05 | Automation | n8n (queue mode + workers), SearXNG |
| 06 | RAG Stack | Qdrant, Docling, Mosquitto |
| 07 | Validation | Health checks, benchmark scripts |
| 08 | Backup & Recovery | 1-click backup, restore, VRAM purge |
| 09 | Monitoring & Alerts | tiger-monitor, MQTT alerting |
| 10 | Observability | Grafana, Prometheus, Loki, cAdvisor |

---

## Service Ports (Default)

| Service | Port |
|---------|:----:|
| OpenWebUI | 8080 |
| n8n | 5678 |
| Grafana | 3000 |
| Portainer | 9000 |
| pgAdmin | 8000 |
| Qdrant | 6333 |
| Ollama | 11434 |
| Lemonade | 8080 |

---

## Repository Structure

```
deployments/
├── tiger-deploy.sh             # detects hardware, exports TIGER_PLATFORM
└── compose-stack/
    ├── lib/common.sh           # shared shell library
    ├── lib/log.sh              # logging and colors (side-effect free)
    ├── master-deploy.sh
    ├── .env.{amd,nvidia,arm64}.example
    ├── 00-pre-flight-advisor/
    ├── 00-system-setup-gpu-driver-and-docker/
    ├── 01-infra-webssh-portainer/
    ├── 02-database-postgres-pgadmin/
    ├── 03-ai-core/                 # ollama/ (nvidia, arm64) · lemonade/ (amd)
    ├── 04-ai-interface-openwebui/
    ├── 05-automation-n8n/
    ├── 06-rag-stack-docling-qdrant-mosquitto/
    ├── 07-validation-stack/
    ├── 08-backup-recovery/
    ├── 09-monitoring-alerting/
    ├── 10-observability-grafana/
    └── migrations/
```

---

## Contributing

Contributions are welcome! See [CONTRIBUTING.md](./CONTRIBUTING.md) for branch naming, commit format, and PR guidelines.

Please use the [issue templates](.github/ISSUE_TEMPLATE/) to report bugs or request features.

---

## License

MIT © 2026 [TigerAI-Taiwan](https://github.com/TigerAI-Taiwan)
