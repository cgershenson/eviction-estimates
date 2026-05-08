"""
Stream-process the v3 Stan-output CSVs to produce posterior summaries without
loading the full stanfit (which OOMs at ~48 GB on this run).

Validates the v3 design changes:
  1. lambda_a_eff is pinned (sd ≈ 0) for clean rows.
  2. y_pred_sim for clean rows ≈ observed value with negligible spread.
  3. Posterior medians for spot-check counties are sensible.

For each chain CSV: skip comment lines, read header to map parameter →
column index, skip the first 250 saved rows (warmup), then stream the
remaining 375 sampling rows, accumulating values for the columns of interest.

Output: posterior_summary_v3.csv (parameter, mean, sd, p05, p50, p95, n_samples).
"""

import csv
import os
import re
import sys
import math
from collections import defaultdict

BASE = os.path.dirname(os.path.abspath(__file__))
INPUT_CSV = os.path.join(BASE, "eviction_filings_input_extended.csv")
OUT_CSV = os.path.join(BASE, "posterior_summary_v3.csv")

CHAIN_CSVS = [os.path.join(BASE, f"model_comb_v3_{i}.csv") for i in range(1, 11)]

WARMUP_ROWS = 250  # save_warmup=1 + thin=2 + warmup=500 → 250 saved warmup rows


def read_input_rows():
    """Load the input CSV; return list of (row_idx_0based, state, county, year, f_cdr, undercount, overcount)."""
    rows = []
    with open(INPUT_CSV, encoding="utf-8") as f:
        for i, r in enumerate(csv.DictReader(f)):
            rows.append((
                i,
                r.get("state", ""),
                r.get("county", ""),
                int(r["year"]) if r.get("year") else None,
                r.get("f_cdr", ""),
                r.get("undercount", "0"),
                r.get("overcount", "0"),
            ))
    return rows


def find_target_indices(input_rows):
    """Pick rows for the validation spot-checks."""
    targets = {}
    # 5 clean rows: first 5 with f_cdr observed and no flags
    clean = [r for r in input_rows
             if r[4] not in ("", "NA") and r[5] != "1" and r[6] != "1"][:5]
    for r in clean:
        targets[f"clean[{r[1]} {r[2]} {r[3]}]"] = r[0]
    # Adams CO 2024 (post-fix should land here)
    for r in input_rows:
        if r[1] == "Colorado" and r[2] == "Adams County" and r[3] == 2024:
            targets[f"Adams_CO_2024 (f_cdr={r[4]})"] = r[0]
            break
    # An undercount row
    for r in input_rows:
        if r[5] == "1":
            targets[f"under[{r[1]} {r[2]} {r[3]}] (f_cdr={r[4]})"] = r[0]
            break
    # An overcount row
    for r in input_rows:
        if r[6] == "1":
            targets[f"over[{r[1]} {r[2]} {r[3]}] (f_cdr={r[4]})"] = r[0]
            break
    # A missing-f_cdr row with f_scd or f_ln data
    for r in input_rows:
        if r[4] in ("", "NA"):
            targets[f"missing[{r[1]} {r[2]} {r[3]}]"] = r[0]
            break
    return targets


def parse_chain_csv(path, col_indices_to_read, warmup_rows=WARMUP_ROWS):
    """Stream the CSV; yield rows of {param: value} for sampling iterations only."""
    with open(path, encoding="utf-8") as f:
        # Skip comments + read header
        line = f.readline()
        while line.startswith("#"):
            line = f.readline()
        header_fields = line.rstrip("\n").split(",")
        header_index = {h: i for i, h in enumerate(header_fields)}

        # Build list of (param_name, col_index) for parameters that exist
        col_map = []
        for name, col_idx in col_indices_to_read.items():
            stan_param = f"lambda_a_eff.{col_idx + 1}"  # Stan is 1-based
            if stan_param in header_index:
                col_map.append((f"lambda_a_eff[{name}]", header_index[stan_param]))
            stan_param2 = f"y_pred_sim.{col_idx + 1}"
            if stan_param2 in header_index:
                col_map.append((f"y_pred_sim[{name}]", header_index[stan_param2]))

        # Also pull global scalars
        for sc in ("sigma", "sigma_state"):
            if sc in header_index:
                col_map.append((sc, header_index[sc]))

        # Skip warmup rows
        for _ in range(warmup_rows):
            f.readline()

        # Stream sampling rows
        for line in f:
            if line.startswith("#") or not line.strip():
                continue
            fields = line.rstrip("\n").split(",")
            if len(fields) < 10:
                continue
            row = {}
            for name, col_idx in col_map:
                try:
                    row[name] = float(fields[col_idx])
                except (ValueError, IndexError):
                    row[name] = None
            yield row


def summarize(values):
    """Return (mean, sd, p05, p50, p95, n)."""
    vals = sorted(v for v in values if v is not None)
    n = len(vals)
    if n == 0:
        return (None, None, None, None, None, 0)
    mean = sum(vals) / n
    var = sum((v - mean) ** 2 for v in vals) / max(n - 1, 1)
    sd = math.sqrt(var)
    p05 = vals[int(0.05 * n)] if n > 0 else None
    p50 = vals[n // 2] if n > 0 else None
    p95 = vals[min(int(0.95 * n), n - 1)] if n > 0 else None
    return (mean, sd, p05, p50, p95, n)


def main():
    print("Loading input CSV...")
    input_rows = read_input_rows()
    print(f"  {len(input_rows):,} rows")

    targets = find_target_indices(input_rows)
    print(f"\nValidation targets ({len(targets)}):")
    for name, idx in targets.items():
        r = input_rows[idx]
        print(f"  row {idx} = {r[1]} {r[2]} {r[3]} (f_cdr={r[4]}, under={r[5]}, over={r[6]})")

    # Accumulate samples per param across all chains
    accum = defaultdict(list)

    for chain_path in CHAIN_CSVS:
        if not os.path.exists(chain_path):
            print(f"\nMISSING: {chain_path}")
            continue
        print(f"\nReading {os.path.basename(chain_path)} ...", end=" ", flush=True)
        n_rows = 0
        for row in parse_chain_csv(chain_path, targets):
            for k, v in row.items():
                accum[k].append(v)
            n_rows += 1
        print(f"{n_rows} sampling rows")

    print(f"\n{'─' * 100}")
    print(f"POSTERIOR SUMMARY")
    print(f"{'─' * 100}")
    print(f"{'param':<60} {'mean':>10} {'sd':>10} {'p05':>10} {'p50':>10} {'p95':>10} {'n':>7}")

    rows_out = []
    for param in sorted(accum):
        mean, sd, p05, p50, p95, n = summarize(accum[param])
        m = f"{mean:>10.4f}" if mean is not None else f"{'-':>10}"
        s = f"{sd:>10.4f}" if sd is not None else f"{'-':>10}"
        a = f"{p05:>10.4f}" if p05 is not None else f"{'-':>10}"
        med = f"{p50:>10.4f}" if p50 is not None else f"{'-':>10}"
        b = f"{p95:>10.4f}" if p95 is not None else f"{'-':>10}"
        print(f"{param:<60} {m} {s} {a} {med} {b} {n:>7}")
        rows_out.append({
            "param": param, "mean": mean, "sd": sd,
            "p05": p05, "p50": p50, "p95": p95, "n_samples": n,
        })

    with open(OUT_CSV, "w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=["param", "mean", "sd", "p05", "p50", "p95", "n_samples"])
        w.writeheader()
        w.writerows(rows_out)
    print(f"\nWrote -> {OUT_CSV}")


if __name__ == "__main__":
    main()
