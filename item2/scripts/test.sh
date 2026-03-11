#!/usr/bin/env bash
set -euo pipefail

PASS=0
FAIL=0

check() {
    local description="$1"
    shift
    if "$@" &>/dev/null; then
        echo "  PASS: $description"
        PASS=$((PASS + 1))
    else
        echo "  FAIL: $description"
        FAIL=$((FAIL + 1))
    fi
}

echo "=== Docker/Nginx Exercise - Verification ==="
echo ""

# ── Task 2a: Registry ──
echo "-- Task 2a: Private Registry --"
check "Registry responds on /v2/" curl -sf http://localhost:5050/v2/

# Check the catalog contains simple-web
check "Registry catalog contains simple-web" \
    bash -c 'curl -sf http://localhost:5050/v2/_catalog | grep -q simple-web'

echo ""

# ── Task 2b: Image in registry ──
echo "-- Task 2b: Image in Private Registry --"
check "simple-web tags endpoint returns data" \
    curl -sf http://localhost:5050/v2/simple-web/tags/list

check "simple-web has 'latest' tag" \
    bash -c 'curl -sf http://localhost:5050/v2/simple-web/tags/list | grep -q latest'

echo ""

# ── Detect which profile is running ──
PROXY_RUNNING=false
LB_RUNNING=false

if docker compose --profile reverse-proxy ps --format '{{.Name}}' 2>/dev/null | grep -q nginx-proxy; then
    PROXY_RUNNING=true
fi
if docker compose --profile load-balancer ps --format '{{.Name}}' 2>/dev/null | grep -q nginx-lb; then
    LB_RUNNING=true
fi

# ── Task 2c: Reverse Proxy ──
if $PROXY_RUNNING; then
    echo "-- Task 2c: Nginx Reverse Proxy --"
    check "Nginx proxy responds on port 8080" curl -sf http://localhost:8080
    check "Response contains expected web content" \
        bash -c 'curl -sf http://localhost:8080 | grep -qi "real"'
    echo ""
fi

# ── Task 2d: Load Balancer ──
if $LB_RUNNING; then
    echo "-- Task 2d: Nginx Load Balancer --"
    check "Nginx LB responds on port 8080" curl -sf http://localhost:8080

    # Send multiple requests and check we get responses (load balancing)
    echo "  Sending 6 requests to check load balancing..."
    for i in $(seq 1 6); do
        RESP=$(curl -sf http://localhost:8080 2>/dev/null || true)
        if [ -n "$RESP" ]; then
            echo "    Request $i: OK"
        else
            echo "    Request $i: FAILED"
        fi
    done
    echo ""
fi

if ! $PROXY_RUNNING && ! $LB_RUNNING; then
    echo "-- Task 2c/2d: No Nginx profile running --"
    echo "  SKIP: Start a profile first:"
    echo "    Reverse proxy:  docker compose --profile reverse-proxy up -d"
    echo "    Load balancer:  docker compose --profile load-balancer up -d"
    echo ""
fi

# ── Summary ──
echo "=== Results: $PASS passed, $FAIL failed ==="
if [ "$FAIL" -gt 0 ]; then
    exit 1
fi
