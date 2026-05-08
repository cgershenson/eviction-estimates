"""
LexisNexis coverage validation for tract-level analysis.

Goal: identify (state, county, year, collid) cells where LexisNexis (f_ln)
filing counts are close enough to a trusted aggregate source that LN's
individual case records can be used reliably for tract-level analysis in
that cell.

Tier 1 — primary validators (use directly when available):
  - f_cdr    — county court records (unless flagged undercount/overcount)

Tier 2 — secondary validators (any of these is acceptable):
  - f_scd    — original Gromis state court data (priority-merged in input CSV)
  - f_lsc    — Legal Services Corp monthly county data
  - f_ets    — Eviction Tracking System
  Note: if you have ETS, you usually have ETS individual records and don't
  need LN for tract analysis there. f_lsc and f_scd-original are the most
  valuable Tier 2 validators for LN-only tract studies.

Tier 3 — model posterior (when v6+ fit available; not yet implemented):
  - Composite score: agreement-with-median × CI-tightness, to penalize
    wide-CI cells where LN itself was the dominant input. See pending memory
    note re: switching to leave-one-out (LOO) for a more rigorous fix.

For each LN cell, compute a continuous "coverage score" against each
available reference:
    score = min(f_ln, f_ref) / max(f_ln, f_ref)
        = 1.0 when LN matches the reference exactly
        = 0.0 when one is zero
        = symmetric for LN-too-high and LN-too-low

A separate `score_quality` flag captures whether f_cdr was flagged as
undercount or overcount (in which case f_cdr-based scores are unreliable).

Output: ln_coverage.csv (one row per LN cell) with columns:
  state, county, fips, year, collid,
  f_ln, f_cdr, f_scd, f_lsc, f_ets,
  cov_vs_cdr, cov_vs_scd, cov_vs_lsc, cov_vs_ets,
  cdr_undercount, cdr_overcount,
  cdr_score_reliable, n_tier2_refs_available

Future extension: once a v6+ Stan fit exists, add a `cov_vs_model_post`
column scoring whether f_ln falls within the model's posterior CI.
"""

import csv
import os
from collections import defaultdict

BASE = os.path.dirname(os.path.abspath(__file__))
INPUT_CSV = os.path.join(BASE, "estimating_eviction_model(1)", "eviction_filings_input_extended.csv")
LSC_CSV   = os.path.join(BASE, "f_scd_lsc_county_year.csv")
ETS_CSV   = os.path.join(BASE, "f_scd_ets_county_year.csv")
OUT_CSV   = os.path.join(BASE, "ln_coverage.csv")


def safe_int(v):
    if v in (None, "", "NA"):
        return None
    try:
        return int(float(v))
    except (TypeError, ValueError):
        return None


def safe_float(v):
    if v in (None, "", "NA"):
        return None
    try:
        return float(v)
    except (TypeError, ValueError):
        return None


def coverage_score(a, b):
    """Symmetric overlap: min/max. 1.0 when equal, 0 when one is zero."""
    if a is None or b is None or a <= 0 or b <= 0:
        return None
    return min(a, b) / max(a, b)


def load_lsc():
    """Return {(cofips5, year): f_lsc}."""
    if not os.path.exists(LSC_CSV):
        return {}
    out = {}
    with open(LSC_CSV, encoding="utf-8") as f:
        for r in csv.DictReader(f):
            fips = str(r.get("cofips", "")).zfill(5)
            yr = safe_int(r.get("year"))
            v = safe_float(r.get("f_scd_lsc"))
            if fips and yr is not None and v is not None:
                out[(fips, yr)] = v
    return out


def load_ets():
    """Return {(cofips5, year): f_ets}."""
    if not os.path.exists(ETS_CSV):
        return {}
    out = {}
    with open(ETS_CSV, encoding="utf-8") as f:
        for r in csv.DictReader(f):
            fips = str(r.get("cofips", "")).zfill(5)
            yr = safe_int(r.get("year"))
            v = safe_float(r.get("f_scd_ets"))
            if fips and yr is not None and v is not None:
                out[(fips, yr)] = v
    return out


def main():
    print(f"Loading LSC f_scd...   ", end=""); lsc = load_lsc(); print(f"{len(lsc):,} cells")
    print(f"Loading ETS f_scd...   ", end=""); ets = load_ets(); print(f"{len(ets):,} cells")

    print(f"Streaming {os.path.basename(INPUT_CSV)} ...")
    rows_out = []
    n_input = 0
    n_with_ln = 0
    with open(INPUT_CSV, encoding="utf-8") as f:
        for r in csv.DictReader(f):
            n_input += 1
            f_ln = safe_float(r.get("f_ln"))
            # Treat 0 as missing (scraping artifact, per the R script's
            # is_ln_0 handling).
            if f_ln is None or f_ln <= 0:
                continue
            n_with_ln += 1

            cofips = str(r.get("cofips", "")).zfill(5)
            year = safe_int(r.get("year"))
            f_cdr = safe_float(r.get("f_cdr"))
            f_scd = safe_float(r.get("f_scd"))   # priority-merged in input CSV: orig Gromis SCD > LSC > ETS
            f_lsc = lsc.get((cofips, year))
            f_ets = ets.get((cofips, year))

            undercount = (r.get("undercount") or "0").strip() == "1"
            overcount  = (r.get("overcount")  or "0").strip() == "1"
            cdr_reliable = (f_cdr is not None) and (not undercount) and (not overcount)

            cov_cdr = coverage_score(f_ln, f_cdr) if cdr_reliable else None
            cov_scd = coverage_score(f_ln, f_scd)
            cov_lsc = coverage_score(f_ln, f_lsc)
            cov_ets = coverage_score(f_ln, f_ets)

            # n_tier2_refs counts how many Tier-2 sources are available (any of
            # SCD / LSC / ETS qualifies for Tier-2 validation per user spec).
            n_tier2 = sum(1 for x in (cov_scd, cov_lsc, cov_ets) if x is not None)

            rows_out.append({
                "state":            r.get("state", ""),
                "county":           r.get("county", ""),
                "cofips":           cofips,
                "year":             year,
                "collid":           r.get("collid", ""),
                "f_ln":             int(f_ln) if f_ln == int(f_ln) else f_ln,
                "f_cdr":            int(f_cdr) if f_cdr is not None and f_cdr == int(f_cdr) else (f_cdr if f_cdr is not None else ""),
                "f_scd":            int(f_scd) if f_scd is not None and f_scd == int(f_scd) else (f_scd if f_scd is not None else ""),
                "f_lsc":            int(f_lsc) if f_lsc is not None and f_lsc == int(f_lsc) else (f_lsc if f_lsc is not None else ""),
                "f_ets":            int(f_ets) if f_ets is not None and f_ets == int(f_ets) else (f_ets if f_ets is not None else ""),
                "cov_vs_cdr":       round(cov_cdr, 4) if cov_cdr is not None else "",
                "cov_vs_scd":       round(cov_scd, 4) if cov_scd is not None else "",
                "cov_vs_lsc":       round(cov_lsc, 4) if cov_lsc is not None else "",
                "cov_vs_ets":       round(cov_ets, 4) if cov_ets is not None else "",
                "cdr_undercount":   int(undercount),
                "cdr_overcount":    int(overcount),
                "cdr_score_reliable": int(cdr_reliable),
                "n_tier2_refs_available": n_tier2,
            })

    print(f"  Input rows scanned: {n_input:,}")
    print(f"  Rows with f_ln > 0: {n_with_ln:,}")

    # Summary statistics
    n_cdr_avail = sum(1 for r in rows_out if r["cov_vs_cdr"] != "")
    n_scd_avail = sum(1 for r in rows_out if r["cov_vs_scd"] != "")
    n_lsc_avail = sum(1 for r in rows_out if r["cov_vs_lsc"] != "")
    n_ets_avail = sum(1 for r in rows_out if r["cov_vs_ets"] != "")

    def coverage_band(rows, key, lo, hi):
        return sum(1 for r in rows if isinstance(r[key], (int, float)) and lo <= r[key] < hi)

    print(f"\n  Tier 1 — LN cells with f_cdr reference (and clean):  {n_cdr_avail:,}")
    print(f"  Tier 2 — LN cells with f_scd reference:               {n_scd_avail:,}")
    print(f"  Tier 2 — LN cells with f_lsc reference:               {n_lsc_avail:,}")
    print(f"  Tier 2 — LN cells with f_ets reference:               {n_ets_avail:,}")

    if n_cdr_avail:
        print(f"\n  Coverage vs f_cdr:")
        for lo, hi in [(0.95, 1.001), (0.9, 0.95), (0.8, 0.9), (0.5, 0.8), (0.0, 0.5)]:
            n = coverage_band(rows_out, "cov_vs_cdr", lo, hi)
            label = f"  [{lo:.2f}, {hi:.3f})" if hi < 1.0 else f"  [{lo:.2f}, 1.00]"
            pct = 100 * n / n_cdr_avail
            print(f"  {label:<18} {n:>5,} cells ({pct:>4.1f}%)")

    fieldnames = list(rows_out[0].keys()) if rows_out else []
    with open(OUT_CSV, "w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=fieldnames)
        w.writeheader()
        w.writerows(rows_out)
    print(f"\nWrote {len(rows_out):,} rows -> {OUT_CSV}")
    print(f"\nNext step (when v6 fit completes): add a `cov_vs_model_ci` column")
    print(f"that scores whether f_ln falls inside the posterior 90% CI for the")
    print(f"county-year. Cells with cov_vs_cdr ≈ 1 AND cov_vs_model_ci = 1 are")
    print(f"the strongest candidates for tract-level LN analysis.")


if __name__ == "__main__":
    main()
