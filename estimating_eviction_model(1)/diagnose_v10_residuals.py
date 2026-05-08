"""
Diagnose where v10's predictive residuals come from. The empirical SD of
log(f_cdr+10) - log(q50+10) on clean cells should match sigma (≈ 0.272).
If residual variance is concentrated in particular states/years/county-sizes,
that tells us where the linear predictor is failing.

Output: prints a summary table + writes per-state and per-year residual SDs.
"""

import csv
import math
import os
import statistics
from collections import defaultdict

BASE = os.path.dirname(os.path.abspath(__file__))
INPUT = os.path.join(BASE, "results_v10", "v10_vs_fcdr.csv")
OUT_STATE = os.path.join(BASE, "results_v10", "v10_residuals_by_state.csv")
OUT_YEAR  = os.path.join(BASE, "results_v10", "v10_residuals_by_year.csv")


def safe_float(v):
    if v in (None, "", "NA"):
        return None
    try:
        return float(v)
    except (TypeError, ValueError):
        return None


def era_of(year):
    y = int(year)
    if y < 2020:
        return "pre2020"
    if y <= 2022:
        return "covid"
    return "post2023"


def main():
    rows = []
    with open(INPUT, encoding="utf-8") as f:
        for r in csv.DictReader(f):
            # Only clean cells
            if r.get("undercount") == "1" or r.get("overcount") == "1":
                continue
            f_cdr = safe_float(r.get("f_cdr"))
            q50 = safe_float(r.get("pred_q50"))
            if f_cdr is None or q50 is None or f_cdr <= 0 or q50 <= 0:
                continue
            log_resid = math.log(f_cdr + 10) - math.log(q50 + 10)
            rows.append({
                "state": r["state"],
                "year": r["year"],
                "f_cdr": f_cdr,
                "q50": q50,
                "log_resid": log_resid,
                "era": era_of(r["year"]),
            })

    print(f"Clean cells with predictions: {len(rows):,}")
    all_resids = [r["log_resid"] for r in rows]
    print(f"\nOverall residual stats:")
    print(f"  mean       = {statistics.mean(all_resids):+.4f}  (should be ≈ 0 if unbiased)")
    print(f"  SD         = {statistics.stdev(all_resids):.4f}  (should match sigma ≈ 0.272)")
    print(f"  median     = {statistics.median(all_resids):+.4f}")
    print(f"  IQR        = [{statistics.quantiles(all_resids, n=4)[0]:+.4f}, {statistics.quantiles(all_resids, n=4)[2]:+.4f}]")
    print(f"  abs_resid mean = {statistics.mean(abs(r) for r in all_resids):.4f}")

    # ── By era ──
    print(f"\n=== Residual SD by era ===")
    by_era = defaultdict(list)
    for r in rows:
        by_era[r["era"]].append(r["log_resid"])
    for e in ["pre2020", "covid", "post2023"]:
        if not by_era[e]:
            continue
        v = by_era[e]
        print(f"  {e:>10}: n={len(v):>6,}  SD={statistics.stdev(v):.4f}  mean={statistics.mean(v):+.4f}")

    # ── By state ──
    by_state = defaultdict(list)
    for r in rows:
        by_state[r["state"]].append(r["log_resid"])
    state_summary = []
    for st, v in by_state.items():
        if len(v) < 5:
            continue
        state_summary.append({
            "state": st,
            "n": len(v),
            "sd": statistics.stdev(v),
            "mean_resid": statistics.mean(v),
            "abs_mean_resid": statistics.mean(abs(x) for x in v),
        })
    state_summary.sort(key=lambda x: -x["sd"])
    print(f"\n=== Top 15 states by residual SD (predictor's worst fits) ===")
    print(f"  {'state':<25} {'n':>5} {'SD':>7} {'mean_resid':>11} {'abs_mean':>9}")
    for s in state_summary[:15]:
        print(f"  {s['state']:<25} {s['n']:>5,} {s['sd']:>7.4f} {s['mean_resid']:>+11.4f} {s['abs_mean_resid']:>9.4f}")
    print(f"\n=== Bottom 5 states by residual SD (predictor's best fits) ===")
    for s in state_summary[-5:]:
        print(f"  {s['state']:<25} {s['n']:>5,} {s['sd']:>7.4f} {s['mean_resid']:>+11.4f} {s['abs_mean_resid']:>9.4f}")

    # ── By year ──
    by_year = defaultdict(list)
    for r in rows:
        by_year[r["year"]].append(r["log_resid"])
    print(f"\n=== Residual SD by year ===")
    print(f"  {'year':>5} {'n':>5} {'SD':>7} {'mean':>9}")
    for y in sorted(by_year.keys(), key=int):
        v = by_year[y]
        print(f"  {y:>5} {len(v):>5,} {statistics.stdev(v):>7.4f} {statistics.mean(v):>+9.4f}")

    # ── By county size (using f_cdr magnitude) ──
    print(f"\n=== Residual SD by county-size bin (using f_cdr) ===")
    bins = [(0, 50), (50, 200), (200, 1000), (1000, 5000), (5000, 1e9)]
    for lo, hi in bins:
        v = [r["log_resid"] for r in rows if lo <= r["f_cdr"] < hi]
        if not v:
            continue
        label = f"f_cdr {lo}-{int(hi) if hi < 1e9 else '∞'}"
        print(f"  {label:<22}: n={len(v):>6,}  SD={statistics.stdev(v):.4f}  mean={statistics.mean(v):+.4f}")

    # ── State × era cross-tab (for top-residual states) ──
    print(f"\n=== State × era SD (top-10 worst states) ===")
    print(f"  {'state':<25} {'pre2020':>10} {'covid':>10} {'post2023':>10}")
    top10 = [s["state"] for s in state_summary[:10]]
    for st in top10:
        st_rows = [r for r in rows if r["state"] == st]
        out = [f"  {st:<25}"]
        for e in ["pre2020", "covid", "post2023"]:
            v = [r["log_resid"] for r in st_rows if r["era"] == e]
            if len(v) >= 3:
                out.append(f"{statistics.stdev(v):>10.4f}")
            else:
                out.append(f"{'(n<3)':>10}")
        print(" ".join(out))

    # ── Write per-state and per-year CSVs ──
    with open(OUT_STATE, "w", newline="", encoding="utf-8") as f:
        w = csv.writer(f)
        w.writerow(["state", "n", "sd", "mean_resid", "abs_mean_resid"])
        for s in state_summary:
            w.writerow([s["state"], s["n"], f"{s['sd']:.4f}", f"{s['mean_resid']:.4f}", f"{s['abs_mean_resid']:.4f}"])
    with open(OUT_YEAR, "w", newline="", encoding="utf-8") as f:
        w = csv.writer(f)
        w.writerow(["year", "n", "sd", "mean_resid"])
        for y in sorted(by_year.keys(), key=int):
            v = by_year[y]
            w.writerow([y, len(v), f"{statistics.stdev(v):.4f}", f"{statistics.mean(v):.4f}"])
    print(f"\nWrote {OUT_STATE}")
    print(f"Wrote {OUT_YEAR}")


if __name__ == "__main__":
    main()
