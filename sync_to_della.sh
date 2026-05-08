#!/bin/bash
# Sync the Modeling Project to Della (Princeton HPC) before submitting a fit.
#
# Skips: chain CSVs, RData blobs, results_* dirs, raw ETS/LSC source files (~150 MB),
# and the .git directory. Sends Stan files, R scripts, helper Python, plus the
# small input/covariate CSVs.
#
# Usage: edit DELLA_NETID below, then `./sync_to_della.sh`.

set -euo pipefail

DELLA_NETID="${DELLA_NETID:-CHANGE_ME}"
DELLA_HOST="${DELLA_HOST:-della.princeton.edu}"
DELLA_DIR="${DELLA_DIR:-eviction-model}"
LOCAL_DIR="$(cd "$(dirname "$0")" && pwd)"

if [[ "$DELLA_NETID" == "CHANGE_ME" ]]; then
    echo "Set DELLA_NETID env var or edit this script first." >&2
    exit 1
fi

echo "Syncing $LOCAL_DIR/  →  $DELLA_NETID@$DELLA_HOST:$DELLA_DIR/"
rsync -av --delete \
    --exclude='*.csv' \
    --exclude='*.RData' \
    --exclude='ets data/' \
    --exclude='lsc data/' \
    --exclude='results_*/' \
    --exclude='.git/' \
    --exclude='__pycache__/' \
    --exclude='.DS_Store' \
    "$LOCAL_DIR/" \
    "$DELLA_NETID@$DELLA_HOST:$DELLA_DIR/"

# Send the small input CSVs separately (they were excluded by the *.csv rule above).
echo
echo "Syncing input CSVs (covariates, scrape sources, model input)..."
rsync -av \
    "$LOCAL_DIR/acs_covariates_county.csv" \
    "$LOCAL_DIR/bls_unemployment_county_year.csv" \
    "$LOCAL_DIR/f_scd_supplement.csv" \
    "$LOCAL_DIR/f_scd_lsc_county_year.csv" \
    "$LOCAL_DIR/f_scd_ets_county_year.csv" \
    "$LOCAL_DIR/lexis-court-counts-260424.csv" \
    "$LOCAL_DIR/state_totals.csv" \
    "$LOCAL_DIR/state_totals_validation.csv" \
    "$DELLA_NETID@$DELLA_HOST:$DELLA_DIR/"

echo
echo "Syncing the model input CSV (eviction_filings_input_extended)..."
rsync -av \
    "$LOCAL_DIR/estimating_eviction_model(1)/eviction_filings_input.csv" \
    "$LOCAL_DIR/estimating_eviction_model(1)/eviction_filings_input_extended.csv" \
    "$LOCAL_DIR/estimating_eviction_model(1)/state-regions.csv" \
    "$DELLA_NETID@$DELLA_HOST:$DELLA_DIR/estimating_eviction_model(1)/"

echo
echo "Done. To launch a fit on Della:"
echo "  ssh $DELLA_NETID@$DELLA_HOST"
echo "  cd $DELLA_DIR && sbatch run_v6.sbatch"
