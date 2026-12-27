#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

# Pinned Node (current LTS inside engines ">=18"), fetched into the job's temp
# directory and checked against nodejs.org's SHASUMS256 when the runner lacks it.
NODE_VERSION=22.24.0
TOOLS="${RUNNER_TEMP:-${TMPDIR:-/tmp}}/ci-tools"
if [ "$(node --version 2>/dev/null || true)" != "v$NODE_VERSION" ]; then
  NODE_DIR="$TOOLS/node-v$NODE_VERSION"
  if [ ! -x "$NODE_DIR/bin/node" ]; then
    tarball="node-v$NODE_VERSION-linux-x64.tar.xz"
    mkdir -p "$NODE_DIR"
    curl -fsSLo "$TOOLS/$tarball" "https://nodejs.org/dist/v$NODE_VERSION/$tarball"
    curl -fsSL "https://nodejs.org/dist/v$NODE_VERSION/SHASUMS256.txt" |
      grep " $tarball\$" | (cd "$TOOLS" && sha256sum -c --quiet -)
    tar -xJf "$TOOLS/$tarball" --strip-components=1 -C "$NODE_DIR"
  fi
  export PATH="$NODE_DIR/bin:$PATH"
fi

# No dependencies, so nothing to install. Syntax check and package contents.
node --check cli.js
npm pack --dry-run --ignore-scripts >/dev/null

# Smoke test: run the proxy against a local file server.
WORK=$(mktemp -d)
pids=()
trap 'kill "${pids[@]}" 2>/dev/null || true; rm -rf "$WORK"' EXIT
printf 'hello from target\n' > "$WORK/target.txt"
python3 -m http.server 18731 --bind 127.0.0.1 --directory "$WORK" >/dev/null 2>&1 &
pids+=($!)
node cli.js 18732 >/dev/null &
pids+=($!)
for _ in $(seq 50); do
  curl --noproxy "*" -fs -o /dev/null http://127.0.0.1:18731/target.txt &&
    curl --noproxy "*" -s -o /dev/null http://127.0.0.1:18732/ && break
  sleep 0.2
done

code=$(curl --noproxy "*" -s -o /dev/null -w '%{http_code}' -X OPTIONS http://127.0.0.1:18732/proxy)
[ "$code" = 200 ] || { echo "OPTIONS returned $code" >&2; exit 1; }
code=$(curl --noproxy "*" -s -o /dev/null -w '%{http_code}' http://127.0.0.1:18732/proxy)
[ "$code" = 400 ] || { echo "missing url returned $code" >&2; exit 1; }
body=$(curl --noproxy "*" -fsS -D "$WORK/headers" "http://127.0.0.1:18732/proxy?url=http://127.0.0.1:18731/target.txt")
[ "$body" = "hello from target" ] || { echo "unexpected proxied body: $body" >&2; exit 1; }
grep -qi '^access-control-allow-origin: \*' "$WORK/headers" || { echo "missing CORS header" >&2; exit 1; }
echo "smoke test passed"

# The hub packs dist. A verify-only build records that the checks passed.
mkdir -p dist
printf 'CI passed\n' > dist/ci-result.txt
