#!/bin/bash
#
# Slurm batch script for fitting model_comb_v6 on Della (Princeton HPC).
#
# Submit with: sbatch run_v6.sbatch
# Track with:  squeue -u $USER  (or sacct -j <jobid>)
#
# Tunables: edit DELLA_NETID below or override --mail-user on the sbatch line.
# Wall-time request is generous (24 hr); on Della's compute nodes this model
# typically finishes in ~6-10 hr (vs ~30 hr on a contended Mac).
#
#SBATCH --job-name=stan_v6
#SBATCH --output=logs/stan_v6_%j.out
#SBATCH --error=logs/stan_v6_%j.err
#SBATCH --nodes=1
#SBATCH --ntasks=1
#SBATCH --cpus-per-task=10
#SBATCH --mem=128G
#SBATCH --time=24:00:00
#SBATCH --mail-type=BEGIN,END,FAIL
#SBATCH --mail-user=CHANGE_ME@princeton.edu

set -euo pipefail

# Module setup — adjust to whatever's current on Della.
module purge
module load gcc/11
module load R/4.4

# Optional: pin Stan compilation cache so subsequent runs reuse it.
export STAN_BUILD_DIR="$HOME/.stan-cache"
mkdir -p "$STAN_BUILD_DIR"

# Larger R vector limit avoids the OOM at end-of-run when stanfit is assembled.
# Della nodes typically have 192+ GB RAM; 120 GB cap is safe.
cd "$HOME/eviction-model/estimating_eviction_model(1)"

echo "=== Starting v6 fit at $(date) ==="
echo "Hostname: $(hostname)"
echo "Cores allocated: $SLURM_CPUS_PER_TASK"
echo "Memory allocated: $SLURM_MEM_PER_NODE MB"

Rscript -e 'mem.maxVSize(120 * 1024); source("stan_prog_v6.R")'

echo "=== Finished v6 fit at $(date) ==="

# Summary of outputs
echo
echo "Chain CSVs:"
ls -lh model_comb_v6_*.csv 2>/dev/null || echo "(no chain CSVs found — fit may have failed early)"
echo
echo "RData (if assembly succeeded):"
ls -lh model_comb_v6.RData 2>/dev/null || echo "(no RData — likely OOMed at assembly; chain CSVs should still be intact)"
