"""
Compare v1repeat model predictions to observed f_cdr per county-year.

Output: results_v1repeat/v1repeat_vs_fcdr.csv with columns:
  state, county, cofips, year, f_cdr, undercount, overcount,
  pred_q05, pred_q50, pred_q95, abs_diff_median, in_ci, ratio_median_to_fcdr

Rows where f_cdr is missing are excluded.
"""

import csv
import os

BASE = os.path.dirname(os.path.abspath(__file__))
PRED_CSV  = os.path.join(BASE, "results_v1repeat", "evict_pred.csv")
INPUT_CSV = os.path.join(BASE, "eviction_filings_input_extended.csv")
OUT_CSV   = os.path.join(BASE, "results_v1repeat", "v1repeat_vs_fcdr.csv")


def safe_float(v):
    if v in (None, "", "NA"):
        return None
    try:
        return float(v)
    except (TypeError, ValueError):
        return None


def main():
    # 1. Build (cofips, year) -> input row  (for state, county, f_cdr, flags)
    print(f"Loading {os.path.basename(INPUT_CSV)}...", end=" ", flush=True)
    input_lookup = {}
    with open(INPUT_CSV, encoding="utf-8") as f:
        for r in csv.DictReader(f):
            cofips = str(r["cofips"]).zfill(5)
            year = r["year"]
            input_lookup[(cofips, year)] = {
                "state": r.get("state", ""),
                "county": r.get("county", ""),
                "f_cdr": safe_float(r.get("f_cdr", "")),
                "undercount": 1 if r.get("undercount", "").strip() == "1" else 0,
                "overcount":  1 if r.get("overcount",  "").strip() == "1" else 0,
            }
    print(f"{len(input_lookup):,} rows")

    # 2. Stream evict_pred.csv, pull q05/q50/q95, join, write output.
    print(f"Streaming {os.path.basename(PRED_CSV)} ...")
    n_in = 0
    n_out = 0
    n_missing_fcdr = 0
    with open(PRED_CSV, encoding="utf-8") as fp, open(OUT_CSV, "w", newline="", encoding="utf-8") as fo:
        reader = csv.DictReader(fp)
        writer = csv.writer(fo)
        writer.writerow([
            "state", "county", "cofips", "year",
            "f_cdr", "undercount", "overcount",
            "pred_q05", "pred_q50", "pred_q95",
            "abs_diff_median", "in_ci", "ratio_median_to_fcdr",
        ])
        for r in reader:
            n_in += 1
            cofips = str(r["cofips"]).zfill(5)
            year = r["year"]
            inp = input_lookup.get((cofips, year))
            if inp is None:
                continue
            f_cdr = inp["f_cdr"]
            if f_cdr is None:
                n_missing_fcdr += 1
                continue

            q05 = safe_float(r.get("5%"))
            q50 = safe_float(r.get("50%"))
            q95 = safe_float(r.get("95%"))
            if q50 is None:
                continue

            abs_diff = abs(q50 - f_cdr)
            in_ci = 1 if (q05 is not None and q95 is not None and q05 <= f_cdr <= q95) else 0
            ratio = (q50 / f_cdr) if f_cdr > 0 else ""

            writer.writerow([
                inp["state"], inp["county"], cofips, year,
                f"{f_cdr:.0f}" if f_cdr == int(f_cdr) else f"{f_cdr:.2f}",
                inp["undercount"], inp["overcount"],
                f"{q05:.2f}" if q05 is not None else "",
                f"{q50:.2f}",
                f"{q95:.2f}" if q95 is not None else "",
                f"{abs_diff:.2f}",
                in_ci,
                f"{ratio:.4f}" if ratio != "" else "",
            ])
            n_out += 1

    print(f"  Pred rows scanned:        {n_in:,}")
    print(f"  Skipped (f_cdr missing):  {n_missing_fcdr:,}")
    print(f"  Wrote to {OUT_CSV}: {n_out:,} rows")

    # 3. Quick coverage diagnostic
    print(f"\nCoverage check (recompute from output):")
    with open(OUT_CSV, encoding="utf-8") as f:
        rows = list(csv.DictReader(f))
    n = len(rows)
    n_in_ci = sum(1 for r in rows if r["in_ci"] == "1")
    n_clean = sum(1 for r in rows if r["undercount"] == "0" and r["overcount"] == "0")
    n_in_ci_clean = sum(1 for r in rows
                        if r["in_ci"] == "1" and r["undercount"] == "0" and r["overcount"] == "0")
    print(f"  All rows:           {n:>7,}   in 90% CI: {n_in_ci:>7,}  ({100*n_in_ci/n:.1f}%)")
    if n_clean:
        print(f"  Clean f_cdr rows:   {n_clean:>7,}   in 90% CI: {n_in_ci_clean:>7,}  ({100*n_in_ci_clean/n_clean:.1f}%)")
    print(f"  Expected coverage if predictions are calibrated: 90%")


if __name__ == "__main__":
    main()
