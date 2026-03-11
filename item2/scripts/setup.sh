#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"

cd "$PROJECT_DIR"

# ── Pre-flight checks ──
echo "=== Pre-flight checks ==="

if ! command -v docker &>/dev/null; then
    echo "ERROR: docker is not installed. Install Docker Desktop first."
    exit 1
fi

if ! docker info &>/dev/null; then
    echo "ERROR: Docker daemon is not running. Start Docker Desktop first."
    exit 1
fi

if [ ! -f .env ]; then
    echo "ERROR: .env file not found."
    echo "Copy .env.example to .env and configure:"
    echo "  cp .env.example .env"
    exit 1
fi

source .env
STORAGE_BACKEND="${STORAGE_BACKEND:-local}"

if [ "$STORAGE_BACKEND" = "s3" ]; then
    # Validate AWS credentials for S3 mode
    for var in AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY S3_BUCKET AWS_REGION; do
        if [ -z "${!var:-}" ] || [[ "${!var}" == your-* ]]; then
            echo "ERROR: $var is not set or still has a placeholder value in .env"
            echo "S3 mode requires valid AWS credentials."
            exit 1
        fi
    done
    echo "Storage backend: S3 (bucket: $S3_BUCKET, region: $AWS_REGION)"
else
    echo "Storage backend: local filesystem"
fi

echo "All checks passed."
echo ""

# ── Task 2a: Start the private registry ──
echo "=== Task 2a: Starting private Docker registry ($STORAGE_BACKEND storage) ==="
docker compose up -d registry
echo "Waiting for registry to be ready..."
for i in $(seq 1 15); do
    if curl -sf http://localhost:5050/v2/ &>/dev/null; then
        echo "Registry is up at http://localhost:5050"
        break
    fi
    if [ "$i" -eq 15 ]; then
        echo "ERROR: Registry did not start within 15 seconds."
        docker compose logs registry
        exit 1
    fi
    sleep 1
done
echo ""

# ── Task 2b: Push yeasy/simple-web to the private registry ──
echo "=== Task 2b: Pulling, tagging, and pushing yeasy/simple-web ==="
docker pull yeasy/simple-web
docker tag yeasy/simple-web localhost:5050/simple-web:latest
docker push localhost:5050/simple-web:latest
echo "Image pushed to private registry."
echo ""

# Verify the image is in the registry
echo "Verifying image in registry catalog:"
curl -s http://localhost:5050/v2/_catalog | python3 -m json.tool
echo ""

# ── Task 2c: Start reverse-proxy mode ──
echo "=== Task 2c: Starting Nginx reverse proxy + web container ==="
docker compose --profile reverse-proxy up -d
echo ""
echo "Reverse proxy is running at http://localhost:8080"
echo ""

echo "=== Setup complete ==="
echo ""
echo "To switch to load-balancer mode (Task 2d):"
echo "  docker compose --profile reverse-proxy down"
echo "  docker compose --profile load-balancer up -d"
echo ""
echo "Run ./scripts/test.sh to verify everything works."
