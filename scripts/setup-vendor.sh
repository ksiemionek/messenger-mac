#!/bin/bash
# Fetches mautrix-meta (and whatsmeow) next to this repo (../vendor-src/meta, as engine/go.mod expects) and applies our patches.
set -euo pipefail
cd "$(dirname "$0")/.."
DEST=../vendor-src/meta
COMMIT=582f537
if [ ! -d "$DEST/.git" ]; then
  git clone https://github.com/mautrix/meta.git "$DEST"
fi
git -C "$DEST" checkout -q "$COMMIT"
git -C "$DEST" apply --check "$PWD/vendor-patches/mautrix-meta.patch" 2>/dev/null \
  && git -C "$DEST" apply "$PWD/vendor-patches/mautrix-meta.patch" \
  || echo "patch already applied (or conflicts) – check $DEST"
echo "mautrix-meta ready in $DEST"

# whatsmeow, pinned to the version mautrix-meta uses, with our retry-receipt fix
WDEST=../vendor-src/whatsmeow
WCOMMIT=19d61352436f
if [ ! -d "$WDEST/.git" ]; then
  git clone https://github.com/tulir/whatsmeow.git "$WDEST"
fi
git -C "$WDEST" checkout -q "$WCOMMIT"
git -C "$WDEST" apply --check "$PWD/vendor-patches/whatsmeow.patch" 2>/dev/null \
  && git -C "$WDEST" apply "$PWD/vendor-patches/whatsmeow.patch" \
  || echo "whatsmeow patch already applied (or conflicts) – check $WDEST"
echo "whatsmeow ready in $WDEST"
