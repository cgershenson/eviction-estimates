"""
Look at Georgia residuals by year to identify a candidate breakpoint for
splitting the GA 2007-2018 state2 era. If there's a regime change in the
data, we should see a step-shift in mean residual or in residual SD.
"""

import csv
import math
import os
import statistics
from collections import defaultdict

BASE = os.path.dirname(os.path.abspath(__file__))
INPUT = os.path.join(BASE, "results_v10", "v10_vs_fcdr.csv")


def safe_float(v):
    if v in (None, "", "NA"):
        return None
    try:
        return float(v)
    except (TypeError, ValueError):
        return None


def main():
    by_year = defaultdict(list)        # year -> list of log_resid
    by_year_county = defaultdict(list) # (year, county) -> list of log_resid (just one per cell, but list for consistency)
    by_county_era = defaultdict(lambda: defaultdict(list))  # county -> era -> resids

    n_total = 0
    with open(INPUT, encoding="utf-8") as f:
        for r in csv.DictReader(f):
            if r.get("state") != "Georgia":
                continue
            if r.get("undercount") == "1" or r.get("overcount") == "1":
                continue
            f_cdr = safe_float(r.get("f_cdr"))
            q50 = safe_float(r.get("pred_q50"))
            if f_cdr is None or q50 is None or f_cdr <= 0 or q50 <= 0:
                continue
            log_resid = math.log(f_cdr + 10) - math.log(q50 + 10)
            yr = int(r["year"])
            by_year[yr].append(log_resid)
            by_year_county[(yr, r["county"])].append(log_resid)
            n_total += 1

            # Era binning for the per-county view
            if yr < 2007:
                era = "2000-2006"
            elif yr <= 2018:
                era = "2007-2018"
            elif yr <= 2019:
                era = "2019"
            elif yr <= 2022:
                era = "2020-2022"
            else:
                era = "2023+"
            by_county_era[r["county"]][era].append(log_resid)

    print(f"Georgia clean cells: {n_total:,}\n")

    print(f"=== GA residual stats by year ===")
    print(f"  {'year':>5} {'n':>5} {'mean_resid':>11} {'SD':>7} {'abs_mean':>9}")
    for y in sorted(by_year.keys()):
        v = by_year[y]
        if len(v) < 2:
            continue
        mean = statistics.mean(v)
        sd = statistics.stdev(v)
        abs_mean = statistics.mean(abs(x) for x in v)
        flag = ""
        if sd > 0.5:
            flag = "  *** high SD"
        elif abs_mean > 0.4:
            flag = "  ** high abs"
        print(f"  {y:>5} {len(v):>5,} {mean:>+11.4f} {sd:>7.4f} {abs_mean:>9.4f}{flag}")

    print(f"\n=== Cumulative SD by potential breakpoint ===")
    print(f"If we split GA into 'Georgia 2007-XX' and 'Georgia (XX+1)-2025',")
    print(f"the variance contribution decomposes. Pick a breakpoint where")
    print(f"BOTH halves are tighter than the combined post-2007 SD.")
    print(f"  combined post-2007: SD = {statistics.stdev([r for y, lst in by_year.items() if y >= 2007 for r in lst]):.4f}")
    print(f"  {'breakpoint':>10} {'pre_SD':>8} {'pre_n':>7} {'post_SD':>8} {'post_n':>7}")
    for bp in range(2008, 2025):
        pre = [r for y, lst in by_year.items() if 2007 <= y <= bp for r in lst]
        post = [r for y, lst in by_year.items() if y > bp for r in lst]
        if len(pre) < 30 or len(post) < 30:
            continue
        pre_sd = statistics.stdev(pre)
        post_sd = statistics.stdev(post)
        flag = ""
        if pre_sd < 0.30 and post_sd < 0.30:
            flag = "  ** both halves tight"
        print(f"  {bp:>10} {pre_sd:>8.4f} {len(pre):>7,} {post_sd:>8.4f} {len(post):>7,}{flag}")

    # ── Year-on-year mean shifts (look for step changes) ──
    print(f"\n=== Year-on-year mean shifts in GA (look for step changes) ===")
    sorted_years = sorted(by_year.keys())
    prev_mean = None
    for y in sorted_years:
        v = by_year[y]
        if len(v) < 2:
            continue
        m = statistics.mean(v)
        delta = (m - prev_mean) if prev_mean is not None else 0
        flag = ""
        if abs(delta) > 0.10:
            flag = f"  *** Δ = {delta:+.3f}"
        print(f"  {y}: mean = {m:+.4f}{flag}")
        prev_mean = m


if __name__ == "__main__":
    main()
