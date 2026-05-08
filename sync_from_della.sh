#!/bin/bash
# Pull v6 chain CSVs (and optionally the RData blob) back from Della.
#
# Usage: edit DELLA_NETID below, then `./sync_from_della.sh [VERSION]`
# where VERSION defaults to "v6" — pass v3, v5, etc. to fetch other versions.

set -euo pipefail

DELLA_NETID="${DELLA_NETID:-CHANGE_ME}"
DELLA_HOST="${DELLA_HOST:-della.princeton.edu}"
DELLA_DIR="${DELLA_DIR:-eviction-model}"
LOCAL_DIR="$(cd "$(dirname "$0")" && pwd)"
VERSION="${1:-v6}"

if [[ "$DELLA_NETID" == "CHANGE_ME" ]]; then
    echo "Set DELLA_NETID env var or edit this script first." >&2
    exit 1
fi

REMOTE_BASE="$DELLA_NETID@$DELLA_HOST:$DELLA_DIR/estimating_eviction_model(1)"

echo "Pulling chain CSVs for $VERSION ..."
rsync -av --progress \
    "$REMOTE_BASE/model_comb_${VERSION}_*.csv" \
    "$LOCAL_DIR/estimating_eviction_model(1)/"

# Try the RData blob too — may not exist if the run OOMed at assembly.
echo
echo "Trying RData blob (skip if assembly OOMed)..."
rsync -av --ignore-missing-args \
    "$REMOTE_BASE/model_comb_${VERSION}.RData" \
    "$LOCAL_DIR/estimating_eviction_model(1)/" || true

# Slurm logs can be useful for diagnostic
echo
echo "Pulling Slurm logs..."
rsync -av --ignore-missing-args \
    "$DELLA_NETID@$DELLA_HOST:$DELLA_DIR/logs/" \
    "$LOCAL_DIR/della_logs/" || true

echo
echo "Done. Run \`python3 estimating_eviction_model(1)/postprocess_${VERSION}.py\` to summarize."
