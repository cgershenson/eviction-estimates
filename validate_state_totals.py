"""
Post-fit validation: compare the v5 model's posterior county-sum estimates
to externally-curated state-year totals.

Reads:
  - estimating_eviction_model(1)/eviction_filings_input_extended.csv
      (to recover state/year for each model row)
  - estimating_eviction_model(1)/model_comb_v5_*.csv
      (chain CSVs; we stream them and extract lambda_a_eff[i] for every i)
  - state_totals_validation.csv
      (curated ground-truth totals; cols: state, year, published_total,
       source, scope_note, independent_of_f_cdr)

Computes for each (state, year) in the validation CSV:
  - posterior median, p05, p95 of `sum_county[i in state-year] (exp(lambda_a_eff[i]) - 10)`
  - signed gap between posterior median and published_total
  - within-CI flag (yes if published_total falls in [p05, p95])

Writes:
  results_v5/state_totals_validation_results.csv

Reasonable runtime: ~5-10 min (streams ~20 GB of chain CSVs once each).

Usage: python3 validate_state_totals.py
"""

import csv
import math
import os
import sys
from collections import defaultdict

BASE = os.path.dirname(os.path.abspath(__file__))
MODEL_DIR = os.path.join(BASE, "estimating_eviction_model(1)")
INPUT_CSV = os.path.join(MODEL_DIR, "eviction_filings_input_extended.csv")
CHAIN_CSVS = [os.path.join(MODEL_DIR, f"model_comb_v5_{i}.csv") for i in range(1, 11)]
VALIDATION_CSV = os.path.join(BASE, "state_totals_validation.csv")
OUT_CSV = os.path.join(MODEL_DIR, "results_v5", "state_totals_validation_results.csv")

WARMUP_ROWS = 250  # save_warmup=1 + thin=2 + warmup=500 → 250 saved warmup rows


def load_input_state_year_per_row():
    """Return list[i] = (state, year) for row i in the input CSV (model row order)."""
    out = []
    with open(INPUT_CSV, encoding="utf-8") as f:
        for r in csv.DictReader(f):
            try:
                year = int(r["year"]) if r.get("year") else None
            except ValueError:
                year = None
            out.append((r.get("state", ""), year))
    return out


def load_validation_targets():
    """Return list of (state, year, published_total, source, scope, independent)."""
    if not os.path.exists(VALIDATION_CSV):
        print(f"  WARNING: {VALIDATION_CSV} not found; nothing to validate.")
        return []
    out = []
    with open(VALIDATION_CSV, encoding="utf-8") as f:
        for r in csv.DictReader(f):
            try:
                year = int(r["year"])
                total = float(r["published_total"])
            except (ValueError, KeyError):
                continue
            out.append((
                r.get("state", "").strip(),
                year,
                total,
                r.get("source", ""),
                r.get("scope_note", ""),
                r.get("independent_of_f_cdr", "").strip().lower(),
            ))
    return out


def index_state_year_rows(state_year_per_row, targets):
    """For each (state, year) target, build a list of model row indices in that state-year."""
    target_set = {(s, y) for s, y, _, _, _, _ in targets}
    sy_to_rows = defaultdict(list)
    for i, (state, year) in enumerate(state_year_per_row):
        if (state, year) in target_set:
            sy_to_rows[(state, year)].append(i)
    return sy_to_rows


def stream_chain_compute_state_sums(chain_path, sy_to_rows):
    """Stream a chain CSV; yield per-iter dict {(state,year): sum_of_filings}."""
    # First, find which lambda_a_eff column indices we need
    needed_indices = set()
    for rows in sy_to_rows.values():
        needed_indices.update(rows)

    with open(chain_path, encoding="utf-8") as f:
        # Skip Stan comment lines and read header
        line = f.readline()
        while line.startswith("#"):
            line = f.readline()
        header = line.rstrip("\n").split(",")
        header_idx = {h: i for i, h in enumerate(header)}

        # Map row_i (0-based) → CSV column position for lambda_a_eff[i+1]
        row_to_col = {}
        for i in needed_indices:
            stan_param = f"lambda_a_eff.{i + 1}"
            if stan_param in header_idx:
                row_to_col[i] = header_idx[stan_param]

        # Skip warmup rows
        for _ in range(WARMUP_ROWS):
            f.readline()

        # Stream sampling rows
        for line in f:
            if line.startswith("#") or not line.strip():
                continue
            fields = line.rstrip("\n").split(",")
            if len(fields) < 10:
                continue
            sums = {}
            for sy, rows in sy_to_rows.items():
                acc = 0.0
                for i in rows:
                    col = row_to_col.get(i)
                    if col is None:
                        continue
                    try:
                        v = float(fields[col])
                        acc += math.exp(v) - 10.0
                    except (ValueError, IndexError):
                        pass
                sums[sy] = acc
            yield sums


def percentile(sorted_vals, p):
    if not sorted_vals:
        return None
    k = max(0, min(len(sorted_vals) - 1, int(p * len(sorted_vals))))
    return sorted_vals[k]


def main():
    print("Loading input rows...")
    state_year_per_row = load_input_state_year_per_row()
    print(f"  {len(state_year_per_row):,} rows")

    targets = load_validation_targets()
    print(f"Loaded {len(targets)} validation targets from state_totals_validation.csv")
    if not targets:
        print("Add rows to state_totals_validation.csv and re-run.")
        return

    sy_to_rows = index_state_year_rows(state_year_per_row, targets)
    print(f"Mapped {len(sy_to_rows)} state-years to {sum(len(v) for v in sy_to_rows.values())} model rows.")

    # Accumulate per-iter state-year sums across all chains
    samples = defaultdict(list)
    for path in CHAIN_CSVS:
        if not os.path.exists(path):
            print(f"  MISSING: {os.path.basename(path)}")
            continue
        print(f"Streaming {os.path.basename(path)}...", end=" ", flush=True)
        n = 0
        for per_iter in stream_chain_compute_state_sums(path, sy_to_rows):
            for sy, total in per_iter.items():
                samples[sy].append(total)
            n += 1
        print(f"{n} sampling iters")

    # Build output table
    os.makedirs(os.path.dirname(OUT_CSV), exist_ok=True)
    out_rows = []
    print(f"\n{'-' * 100}")
    print(f"{'state':<20} {'year':>4} {'published':>12} {'post_p05':>12} {'post_p50':>12} {'post_p95':>12} {'signed_gap':>12} {'in_CI':>6}")
    print(f"{'-' * 100}")
    for state, year, published, src, scope, indep in targets:
        sy = (state, year)
        sample = sorted(samples.get(sy, []))
        if not sample:
            print(f"{state:<20} {year:>4} {published:>12.0f}  no model rows for this state-year")
            continue
        p05 = percentile(sample, 0.05)
        p50 = percentile(sample, 0.50)
        p95 = percentile(sample, 0.95)
        gap = p50 - published
        in_ci = "yes" if (p05 <= published <= p95) else "no"
        print(f"{state:<20} {year:>4} {published:>12.0f} {p05:>12.0f} {p50:>12.0f} {p95:>12.0f} {gap:>+12.0f} {in_ci:>6}")
        out_rows.append({
            "state": state, "year": year,
            "published_total": published,
            "post_p05": round(p05),
            "post_median": round(p50),
            "post_p95": round(p95),
            "signed_gap_median_minus_published": round(gap),
            "within_90pct_CI": in_ci,
            "source": src,
            "scope_note": scope,
            "independent_of_f_cdr": indep,
            "n_samples": len(sample),
            "n_model_rows": len(sy_to_rows.get(sy, [])),
        })

    # Write CSV
    if out_rows:
        with open(OUT_CSV, "w", newline="", encoding="utf-8") as f:
            w = csv.DictWriter(f, fieldnames=list(out_rows[0].keys()))
            w.writeheader()
            w.writerows(out_rows)
        print(f"\nSaved -> {OUT_CSV}")


if __name__ == "__main__":
    main()
