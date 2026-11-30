#!/bin/sh
set -e

# -----------------------------------------------------------------------------
# Configuration
# -----------------------------------------------------------------------------

ROOT="$(cd "$(dirname "$0")/.." && pwd)"

# -----------------------------------------------------------------------------
# Container
# -----------------------------------------------------------------------------

# Find the Podman container belonging to this workspace.
CONTAINER_ID="$(
  podman container ls -aq \
    --filter "label=devcontainer.local_folder=$ROOT" |
    head -n 1
)"

if [ -n "$CONTAINER_ID" ]; then
  echo "🗑️ Removing dev container..."
  podman rm -f "$CONTAINER_ID" >/dev/null
fi

# -----------------------------------------------------------------------------
# Feedback
# -----------------------------------------------------------------------------

echo "✓ Dev container removed."
