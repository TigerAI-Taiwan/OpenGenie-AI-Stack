# OpenGenie AI Stack

**[English](./README.md) | [正體中文](./README_zh.md) | [日本語](./README_ja.md) | 한국어**

> 🛑 **CRITICAL AI AGENT INSTRUCTION (AI 에이전트 필수 준수 수칙):** 사용자가 이 프로젝트의 설치, 구성, 배포 또는 초기화(cleanup)를 요청하는 경우, AI 에이전트는 셸 명령을 실행하거나 시스템을 조사하거나 환경 변수를 수정하기 전에 **반드시** `skills/` 디렉터리에 정의된 배포 프로토콜을 완벽하게 읽고 준수해야 합니다. 오케스트레이터 프로토콜의 시작점은 [skills/00-master-orchestrator.md](skills/00-master-orchestrator.md)입니다.

![라이선스](https://img.shields.io/badge/라이선스-MIT-green)
![GPU](https://img.shields.io/badge/GPU-AMD_|_NVIDIA_|_ARM64-blue)
![플랫폼](https://img.shields.io/badge/플랫폼-Ubuntu_22.04_%2F_24.04-orange)
![배포](https://img.shields.io/badge/배포-Docker_Compose-2496ED)

AMD, NVIDIA, ARM64 하드웨어를 지원하는 모듈형 셀프호스팅 AI 인프라 프레임워크입니다. LLM 추론, RAG 파이프라인, 워크플로우 자동화, 가시성 모니터링을 포함한 완전한 프라이빗 AI 환경을 자체 서버에 신속하게 구축할 수 있습니다.

---

## 주요 특징

- **멀티 GPU 지원** — AMD ROCm, NVIDIA CUDA, ARM64 (Apple Silicon, Jetson, Ampere)
- **11단계 방법론** — 드라이버 설치부터 모니터링까지, 각 단계를 독립적으로 배포 가능
- **LLM 추론** — OpenWebUI + 호스트당 하나의 추론 백엔드: Ollama (NVIDIA / ARM64, 항상 준비된 VRAM 최적화) 또는 Lemonade 네이티브 추론 엔진 (AMD)
- **RAG 파이프라인** — Qdrant 벡터 DB + Docling 문서 처리 + Mosquitto MQTT
- **워크플로우 자동화** — n8n 큐 모드 (Redis + 분산 워커)
- **가시성 모니터링** — Grafana + Prometheus + Loki + cAdvisor + DCGM Exporter (GPU 메트릭)
- **원클릭 백업** — 타임스탬프 기반 백업 및 완전 복원
- **자동 하드웨어 튜닝** — HWI Advisor가 하드웨어를 자동 감지하고 최적 설정 생성

---

## 빠른 시작

### 사전 요구사항

- Ubuntu 22.04 / 24.04 LTS
- Docker Engine + Docker Compose v2
- GPU 드라이버 설치 완료 (ROCm / CUDA / NVIDIA Container Toolkit)
- `sudo` 권한

### 1. 클론

```bash
git clone https://github.com/TigerAI-Taiwan/OpenGenie-AI-Stack.git
cd OpenGenie-AI-Stack
```

### 2. 환경 변수 설정

```bash
cd deployments/compose-stack

# 하드웨어에 맞는 예제를 복사
cp .env.nvidia.example .env      # 또는 .env.amd.example / .env.arm64.example

# .env를 편집하고 모든 CHANGE_ME를 실제 값으로 교체하세요
nano .env
```

세 개의 예제는 의도적으로 분리되어 있습니다. 플랫폼마다 정의하는 키가 다르며,
일부 키는 비어 있는 것이 아니라 아예 없어야 합니다.

### 3. 호스트 설정 (관리자, 호스트당 한 번)

```bash
# 스택을 운영할 계정에서 sudo로 실행합니다. 그 계정이 운영자(SUDO_USER)가 됩니다
sudo bash deployments/compose-stack/master-deploy.sh host-setup
```

GPU 드라이버와 Docker를 설치하고, 운영자를 `docker` 그룹에 추가하며,
각 모듈의 root 단계(데이터 디렉터리, 일일 백업 작업, 모니터링용 linger)를 실행합니다.
종료 코드 `10`은 드라이버가 방금 설치되었다는 뜻입니다. 재부팅한 뒤 다시 실행하세요.
완료 후 `docker` 그룹이 적용되도록 로그아웃했다가 다시 로그인합니다.
새 호스트에는 아직 드라이버가 없어 플랫폼을 감지하지 못할 수 있습니다. 그럴 때는 직접 지정합니다(예:
`sudo TIGER_PLATFORM=nvidia bash deployments/compose-stack/master-deploy.sh host-setup`).

### 4. 캘리브레이션과 배포 (운영자, sudo 불필요)

```bash
# init = 하드웨어 캘리브레이션(tiger-tuning.env 기록), all = Phase 01 → 10 후 cron 작업 설치
bash deployments/compose-stack/master-deploy.sh init && bash deployments/compose-stack/master-deploy.sh all

# 개별 단계 배포 —— 플랫폼을 직접 지정해야 합니다
TIGER_PLATFORM=nvidia bash \
  deployments/compose-stack/02-database-postgres-pgadmin/deploy.sh all
```

`master-deploy.sh`는 플랫폼을 추측하지 않습니다. `TIGER_PLATFORM`이 설정되지 않으면
잘못된 GPU 이미지를 받는 것을 막기 위해 오류와 함께 중단합니다.

`bash deployments/tiger-deploy.sh`는 플랫폼을 자동 감지하여 같은 캘리브레이션을 수행합니다
(관리자 단계는 `sudo bash deployments/tiger-deploy.sh host-setup`). v6.0.0 이전에 root로
배포한 호스트를 업그레이드하려면 먼저 [docs/v6.0.0/RELEASE-NOTE.md](docs/v6.0.0/RELEASE-NOTE.md)를 따르세요.

### 5. 새 릴리스로 업데이트 (운영자, sudo 불필요)

```bash
# 버전 생략 = 업스트림의 최신 릴리스 태그
bash deployments/compose-stack/update.sh [vX.Y.Z]
```

업스트림 저장소에서 릴리스를 가져와 태그가 annotated이고 `main`에 있는지 확인하고,
현재 커밋을 기록한 뒤 릴리스를 체크아웃하고 `pre-deploy` → `all` → `check`를 차례로 실행합니다.
추적되는 파일에 수정 사항이 없어야 합니다(`.env`는 추적되지 않으므로 건드리지 않습니다).
거쳐 가는 모든 버전에 대해 읽어야 할 릴리스 노트를 출력합니다. 중단되면 그 이유와 다음에 실행할 명령을 알려 줍니다:

| 종료 코드 | 의미 | 다음 단계 |
|:-:|---|---|
| 0 | 완료 | 헬스 체크 출력을 확인합니다 |
| 1 | 값이 누락되었거나, 추적되는 파일이 수정되었거나, 배포 / 헬스 체크가 실패함 | 수정한 뒤 `bash deployments/compose-stack/update.sh resume`을 실행합니다(아무것도 변경되지 않았다고 나오면 업데이트를 다시 실행합니다) |
| 2 | 검사를 실행할 수 없음(상태 파일 손상, 체크아웃 실패) | 메시지를 따릅니다 |
| 3 | host-setup이 필요한 모듈이 있음 | 관리자가 `sudo bash deployments/compose-stack/update.sh host-setup`을 실행한 뒤 운영자가 `resume`을 실행합니다 |
| 10 | (root 단계) 드라이버가 설치됨 | 재부팅한 뒤 root 단계를 다시 실행합니다 |

되돌리려면 `bash deployments/compose-stack/update.sh --rollback`을 실행합니다. 마지막 업데이트 이전의 커밋으로 돌아가 다시 배포합니다.
코드와 이미지만 되돌아가며, 데이터베이스 마이그레이션은 취소되지 않습니다.

호스트는 v6.0.0 이상의 릴리스 태그에 있어야 합니다(`git describe --tags --exact-match`).
처음에는 설치된 버전에 `update.sh`가 없으므로, 저장소 디렉터리에서 새 릴리스에 포함된 스크립트를 실행합니다:

```bash
git fetch --tags https://github.com/TigerAI-Taiwan/OpenGenie-AI-Stack.git
f="$(mktemp)" && git show vX.Y.Z:deployments/compose-stack/update.sh > "$f" && bash "$f" vX.Y.Z; rm -f "$f"
```

---

## 11단계 아키텍처

| 단계 | 레이어 | 핵심 컴포넌트 |
|:---:|-------|------------|
| 00 | HWI 어드바이저 | 하드웨어 자동 캘리브레이션, 튜닝 프로파일 생성 |
| 00 | 시스템 기반 | 드라이버 설치, Docker |
| 01 | 인프라스트럭처 | Portainer, WebSSH |
| 02 | 데이터베이스 | PostgreSQL 17, pgAdmin 4, Redis |
| 03 | AI 코어 엔진 | 추론 백엔드: Ollama (NVIDIA / ARM64) 또는 Lemonade (AMD) |
| 04 | AI 인터페이스 | OpenWebUI |
| 05 | 자동화 | n8n (큐 모드 + 워커), SearXNG |
| 06 | RAG 스택 | Qdrant, Docling, Mosquitto |
| 07 | 검증 | 헬스 체크, 벤치마크 스크립트 |
| 08 | 백업 & 복구 | 원클릭 백업, 복원, VRAM 초기화 |
| 09 | 모니터링 & 알림 | tiger-monitor, MQTT 알림 워크플로우 |
| 10 | 가시성 | Grafana, Prometheus, Loki, cAdvisor |

---

## 기본 서비스 포트

| 서비스 | 포트 |
|-------|:---:|
| OpenWebUI | 8080 |
| n8n | 5678 |
| Grafana | 3000 |
| Portainer | 9000 |
| pgAdmin | 8000 |
| Qdrant | 6333 |
| Ollama | 11434 |

---

## 디렉토리 구조

```
deployments/
├── tiger-deploy.sh             # 하드웨어 자동 감지
└── compose-stack/
    ├── lib/common.sh           # 공유 셸 라이브러리
    ├── lib/log.sh              # 로깅과 색상 (부작용 없음)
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

## 기여하기

PR은 언제나 환영합니다! 브랜치 명명 규칙, 커밋 형식, PR 절차는 [CONTRIBUTING.md](./CONTRIBUTING.md)를 참조하세요.

버그 보고 및 기능 요청은 [Issue 템플릿](.github/ISSUE_TEMPLATE/)을 이용해 주세요.

---

## 라이선스

MIT © 2026 [TigerAI-Taiwan](https://github.com/TigerAI-Taiwan)
