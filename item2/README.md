# Item 2: Docker Registry, Nginx Reverse Proxy & Load Balancer

## Prerequisites

- Docker Desktop installed and running
- (Optional) AWS account with S3 access -- only needed for S3 storage mode

## Project Structure

```
item2/
├── README.md                  # This file
├── docker-compose.yml         # All services (registry, web, nginx)
├── .env.example               # Template for configuration
├── registry/
│   ├── config-local.yml       # Registry config: local filesystem storage
│   ├── config-s3.yml          # Registry config: S3 storage backend
│   └── entrypoint.sh          # Selects config based on STORAGE_BACKEND
├── nginx/
│   ├── reverse-proxy.conf     # Task 2c: single-backend proxy
│   └── load-balancer.conf     # Task 2d: multi-backend load balancer
└── scripts/
    ├── setup.sh               # Automated setup (tasks 2a-2c)
    └── test.sh                # Verification tests
```

## Quick Start (Automated)

```bash
# 1. Configure environment
cp .env.example .env
# For local storage (default): no changes needed
# For S3 storage: edit .env, set STORAGE_BACKEND=s3 and fill in AWS credentials

# 2. Run the setup script (handles tasks 2a, 2b, 2c)
./scripts/setup.sh

# 3. Verify everything works
./scripts/test.sh
```

## Storage Backends

The registry supports two storage modes, controlled by the `STORAGE_BACKEND` env var in `.env`:

| Mode | `STORAGE_BACKEND` | Requires AWS? | Use case |
|------|-------------------|---------------|----------|
| Local filesystem | `local` (default) | No | Local testing, demos |
| AWS S3 | `s3` | Yes | Production-like setup |

**Local mode** stores image layers in a Docker volume (`registry-data`). No AWS credentials needed.

**S3 mode** stores image layers in an S3 bucket. Requires `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `S3_BUCKET`, and `AWS_REGION` in `.env`.

## Step-by-Step Walkthrough

### Task 2a: Private Docker Registry

The registry uses the official `registry:2` image. A custom entrypoint (`registry/entrypoint.sh`) selects the storage config based on `STORAGE_BACKEND`.

**Start the registry:**

```bash
docker compose up -d registry
```

**Verify it's running:**

```bash
curl http://localhost:5050/v2/
# Expected: {}
```

**How it works:**
- `config-local.yml` -- filesystem driver, stores data in `/var/lib/registry` (backed by a Docker volume)
- `config-s3.yml` -- S3 driver, stores data in the configured S3 bucket under `/docker-registry/`
- `entrypoint.sh` -- reads `STORAGE_BACKEND` env var and copies the matching config before starting the registry

### Task 2b: Push yeasy/simple-web to the Private Registry

```bash
# Pull from Docker Hub
docker pull yeasy/simple-web

# Tag for our private registry
docker tag yeasy/simple-web localhost:5050/simple-web:latest

# Push to our registry
docker push localhost:5050/simple-web:latest

# Verify it's stored
curl http://localhost:5050/v2/_catalog
# Expected: {"repositories":["simple-web"]}

curl http://localhost:5050/v2/simple-web/tags/list
# Expected: {"name":"simple-web","tags":["latest"]}
```

### Task 2c: Nginx Reverse Proxy

A single Nginx instance proxies traffic to one `simple-web` container.

**Start the reverse-proxy profile:**

```bash
docker compose --profile reverse-proxy up -d
```

**Test it:**

```bash
curl http://localhost:8080
```

**Key configuration (`nginx/reverse-proxy.conf`):**
- `proxy_pass http://web:80` -- forwards to the web container by Docker DNS name
- `X-Real-IP` and `X-Forwarded-For` headers preserve the client's original IP
- `X-Forwarded-Proto` preserves the original protocol (useful if TLS terminates at Nginx)

**Stop reverse-proxy mode before switching:**

```bash
docker compose --profile reverse-proxy down
```

### Task 2d (Bonus): Nginx Load Balancer

Three `simple-web` containers behind a single Nginx load balancer.

**Start the load-balancer profile:**

```bash
docker compose --profile load-balancer up -d
```

**Test it:**

```bash
# Send multiple requests -- Nginx round-robins across web1, web2, web3
for i in $(seq 1 6); do curl -s http://localhost:8080 | head -1; done
```

**Key configuration (`nginx/load-balancer.conf`):**
- `upstream web_backends` block lists all three backend containers
- Nginx uses round-robin by default (each request goes to the next server)
- Other strategies available: `least_conn`, `ip_hash`, `random`

**Stop:**

```bash
docker compose --profile load-balancer down
```

## Architecture

```
  Local mode:                     S3 mode:
  ┌────────────────┐              ┌──────────────┐
  │ Docker Volume  │              │   S3 Bucket  │
  │ registry-data  │              └──────┬───────┘
  └───────┬────────┘                     │
          │                              │
  :5050   │  ┌──────────────┐    :5050   │  ┌──────────────┐
  ────────┴──│   Registry   │    ────────┴──│   Registry   │
             └──────────────┘               └──────────────┘

  Task 2c (reverse-proxy):

  :8080          ┌──────────┐         ┌─────┐
  ───────────────│  Nginx   │────────>│ web │
                 └──────────┘         └─────┘

  Task 2d (load-balancer):

                                      ┌──────┐
                 ┌──────────┐    ┌───>│ web1 │
  :8080          │  Nginx   │────┤    ├──────┤
  ───────────────│   (LB)   │    ├───>│ web2 │
                 └──────────┘    │    ├──────┤
                                 └───>│ web3 │
                                      └──────┘
```

## Cleanup

```bash
# Stop all services
docker compose --profile reverse-proxy --profile load-balancer down

# Also remove the registry
docker compose down

# Remove the registry data volume (local storage)
docker volume rm item2_registry-data

# Remove pulled/tagged images (optional)
docker rmi yeasy/simple-web localhost:5050/simple-web:latest
```
