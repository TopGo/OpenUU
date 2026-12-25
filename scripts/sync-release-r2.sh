#!/usr/bin/env bash
set -euo pipefail

# Sync release artifacts to Cloudflare R2 bucket `openuu-releases`.
# Usage:
#   ./scripts/sync-release-r2.sh                  # sync latest GitHub release (or local build/release-v<VERSION> if present)
#   ./scripts/sync-release-r2.sh v0.9.0           # sync specific tag from GitHub Release (or local dir)
#   ./scripts/sync-release-r2.sh v0.9.0 /path/dir # sync files from local directory under key prefix v0.9.0/

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORKER_DIR="$ROOT_DIR/deploy/cloudflare-worker"
WRANGLER="$WORKER_DIR/node_modules/.bin/wrangler"
BUCKET="${OPENUU_R2_BUCKET:-openuu-releases}"
REPO="${OPENUU_GITHUB_REPO:-onekb/OpenUU}"

if [ ! -x "$WRANGLER" ]; then
  echo "ERROR: wrangler not found at $WRANGLER. Run 'cd deploy/cloudflare-worker && npm install' first." >&2
  exit 1
fi

TAG="${1:-}"
SRC_DIR="${2:-}"
TMP_DIR=""
trap 'if [ -n "$TMP_DIR" ] && [ -d "$TMP_DIR" ]; then rm -rf "$TMP_DIR"; fi' EXIT

if [ -z "$TAG" ]; then
  TAG="$(gh release view --repo "$REPO" --json tagName -q .tagName 2>/dev/null || true)"
  if [ -z "$TAG" ]; then
    VERSION="$(tr -d '[:space:]' < "$ROOT_DIR/VERSION")"
    TAG="v${VERSION}"
  fi
fi

if [ -z "$SRC_DIR" ]; then
  LOCAL_CANDIDATE="$ROOT_DIR/build/release-${TAG}"
  if [ -d "$LOCAL_CANDIDATE" ] && [ -n "$(ls -A "$LOCAL_CANDIDATE" 2>/dev/null)" ]; then
    SRC_DIR="$LOCAL_CANDIDATE"
    echo "==> Using local release directory: $SRC_DIR"
  else
    TMP_DIR="$(mktemp -d "/tmp/openuu-r2-sync.XXXXXX")"
    echo "==> Downloading GitHub Release $TAG assets from $REPO ..."
    gh release download "$TAG" --repo "$REPO" --dir "$TMP_DIR"
    SRC_DIR="$TMP_DIR"
  fi
fi

if [ ! -d "$SRC_DIR" ]; then
  echo "ERROR: Source directory does not exist: $SRC_DIR" >&2
  exit 1
fi

guess_content_type() {
  local lower
  lower="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')"
  case "$lower" in
    *.dmg) echo "application/x-apple-diskimage" ;;
    *.exe) echo "application/vnd.microsoft.portable-executable" ;;
    *.msi) echo "application/x-msi" ;;
    *.zip) echo "application/zip" ;;
    *.apk) echo "application/vnd.android.package-archive" ;;
    *.ipa) echo "application/octet-stream" ;;
    *.deb) echo "application/vnd.debian.binary-package" ;;
    *.tar.gz|*.tgz) echo "application/gzip" ;;
    *.appimage) echo "application/x-executable" ;;
    *.txt) echo "text/plain; charset=utf-8" ;;
    *) echo "application/octet-stream" ;;
  esac
}

echo "==> Uploading assets for $TAG to R2 bucket '$BUCKET'..."
COUNT=0
for file in "$SRC_DIR"/*; do
  [ -f "$file" ] || continue
  base="$(basename "$file")"
  key="${TAG}/${base}"
  ctype="$(guess_content_type "$base")"
  echo "  -> r2://${BUCKET}/${key} (${ctype})"
  attempt=1
  while true; do
    if (
      cd "$WORKER_DIR"
      "$WRANGLER" r2 object put "${BUCKET}/${key}" \
        --file "$file" \
        --content-type "$ctype" \
        --cache-control "public, max-age=31536000, immutable" \
        --remote
    ); then
      break
    fi
    if [ "$attempt" -ge 4 ]; then
      echo "ERROR: Failed to upload ${key} after ${attempt} attempts." >&2
      exit 1
    fi
    echo "WARN: Upload failed for ${key} (attempt ${attempt}/4); retrying in $((attempt * 3))s..." >&2
    sleep $((attempt * 3))
    attempt=$((attempt + 1))
  done
  COUNT=$((COUNT + 1))
done

echo "==> Done! Synced ${COUNT} asset(s) for ${TAG} to R2 bucket '${BUCKET}'."
