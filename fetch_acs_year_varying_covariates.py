"""
Fetch year-varying ACS covariates for the eviction model:
  - med_inc:  Median household income (B19013_001E)
  - med_rent: Median gross rent (B25064_001E)
  - per_hsp:  % Hispanic or Latino (B03003_003E / B03003_001E * 100)

Coverage:
  Year 2000        -> Census 2000 SF3 (income P053001, rent H063001,
                       hispanic via P004003/P004001)
  Years 2001-2008  -> linearly interpolated per-county between Census 2000
                       and ACS 2009 5-year
  Years 2009-2023  -> ACS 5-year for that vintage
  Years 2024-2025  -> ACS 2023 5-year (most recent)

Output: acs_covariates_county_year.csv
  Columns: cofips, year, med_inc, med_rent, per_hsp

Note: re_co (renter HH), hh_co (total HH), per_blk, ihh_den, unemp_rate
remain in the existing acs_covariates_county.csv (handled separately —
unemployment goes through bls_unemployment_county_year.csv at build time
once we wire it up).
"""

import urllib.request
import json
import os
import time
import csv

API_KEY  = "1d7c111d5a598d4ff7e416fa1925496deec4aea5"
ACS_BASE = "https://api.census.gov/data/{year}/acs/acs5"
DEC_2000_URL = "https://api.census.gov/data/2000/dec/sf3"

# ACS 5-year variables
VARS_ACS = ["B19013_001E", "B25064_001E", "B03003_003E", "B03003_001E"]
# Census 2000 SF3 variables (1999 dollars for income)
DEC_2000_INCOME = "P053001"
DEC_2000_RENT   = "H063001"
DEC_2000_HSP    = "P007010"   # Hispanic or Latino (SF3 P007 table)
DEC_2000_TOTPOP = "P007001"   # Total population (P007 universe)

ACS_FIRST = 2009
ACS_LAST  = 2023
DB_YEARS  = list(range(2000, 2026))

BASE = os.path.dirname(os.path.abspath(__file__))
OUT  = os.path.join(BASE, "acs_covariates_county_year.csv")


def acs_vintage(db_year):
    return max(ACS_FIRST, min(ACS_LAST, db_year))


def fetch_acs_vintage(acs_year):
    """Fetch ACS 5-year for one vintage. Returns {fips5: (med_inc, med_rent, per_hsp)}."""
    url = (
        f"{ACS_BASE.format(year=acs_year)}"
        f"?get={','.join(VARS_ACS)},NAME&for=county:*&in=state:*&key={API_KEY}"
    )
    print(f"  Fetching ACS {acs_year}...")
    with urllib.request.urlopen(url, timeout=60) as r:
        data = json.loads(r.read())
    header = data[0]
    idx = {h: i for i, h in enumerate(header)}
    out = {}
    for row in data[1:]:
        try:
            inc = row[idx["B19013_001E"]]
            rnt = row[idx["B25064_001E"]]
            hsp = row[idx["B03003_003E"]]
            tot = row[idx["B03003_001E"]]
            inc_v = float(inc) if inc not in (None, "", "-666666666", "null") else None
            rnt_v = float(rnt) if rnt not in (None, "", "-666666666", "null") else None
            hsp_v = float(hsp) if hsp not in (None, "", "-666666666", "null") else None
            tot_v = float(tot) if tot not in (None, "", "-666666666", "null") else None
            per_hsp_v = (hsp_v / tot_v * 100) if (hsp_v is not None and tot_v and tot_v > 0) else None
            sf = row[idx["state"]]
            cf = row[idx["county"]]
            out[sf + cf] = (inc_v, rnt_v, per_hsp_v)
        except Exception as e:
            print(f"    SKIP row: {e}")
    return out


def fetch_census_2000():
    """Fetch Census 2000 SF3 income, rent, hispanic. Returns {fips5: (med_inc, med_rent, per_hsp)}."""
    print(f"  Fetching Census 2000 SF3...")
    url = (
        f"{DEC_2000_URL}?get={DEC_2000_INCOME},{DEC_2000_RENT},{DEC_2000_HSP},{DEC_2000_TOTPOP}"
        f",NAME&for=county:*&in=state:*&key={API_KEY}"
    )
    with urllib.request.urlopen(url, timeout=60) as r:
        data = json.loads(r.read())
    header = data[0]
    idx = {h: i for i, h in enumerate(header)}
    out = {}
    for row in data[1:]:
        try:
            inc = row[idx[DEC_2000_INCOME]]
            rnt = row[idx[DEC_2000_RENT]]
            hsp = row[idx[DEC_2000_HSP]]
            tot = row[idx[DEC_2000_TOTPOP]]
            inc_v = float(inc) if inc not in (None, "", "-666666666", "null") else None
            rnt_v = float(rnt) if rnt not in (None, "", "-666666666", "null") else None
            hsp_v = float(hsp) if hsp not in (None, "", "-666666666", "null") else None
            tot_v = float(tot) if tot not in (None, "", "-666666666", "null") else None
            per_hsp_v = (hsp_v / tot_v * 100) if (hsp_v is not None and tot_v and tot_v > 0) else None
            out[row[idx["state"]] + row[idx["county"]]] = (inc_v, rnt_v, per_hsp_v)
        except Exception as e:
            print(f"    SKIP row: {e}")
    return out


def main():
    # Fetch all needed vintages
    cache = {}
    for y in range(ACS_FIRST, ACS_LAST + 1):
        cache[y] = fetch_acs_vintage(y)
        time.sleep(0.4)
    cache["2000"] = fetch_census_2000()

    # Build year-by-county lookup
    rows = []
    all_fips = set()
    for d in cache.values():
        all_fips.update(d.keys())
    print(f"\nUnique counties seen: {len(all_fips)}")

    for cofips in sorted(all_fips):
        for db_year in DB_YEARS:
            if db_year == 2000:
                triple = cache["2000"].get(cofips, (None, None, None))
            elif 2001 <= db_year <= 2008:
                # Linear interpolation between 2000 and 2009
                a = cache["2000"].get(cofips, (None, None, None))
                b = cache[ACS_FIRST].get(cofips, (None, None, None))
                w = (db_year - 2000) / 9.0
                triple = tuple(
                    None if (a[i] is None or b[i] is None)
                    else a[i] * (1 - w) + b[i] * w
                    for i in range(3)
                )
            else:
                vintage = acs_vintage(db_year)
                triple = cache[vintage].get(cofips, (None, None, None))
            inc, rnt, hsp = triple
            rows.append({
                "cofips": cofips,
                "year": db_year,
                "med_inc": "" if inc is None else f"{inc:.0f}",
                "med_rent": "" if rnt is None else f"{rnt:.0f}",
                "per_hsp": "" if hsp is None else f"{hsp:.4f}",
            })

    with open(OUT, "w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=["cofips", "year", "med_inc", "med_rent", "per_hsp"])
        w.writeheader()
        w.writerows(rows)
    print(f"\nWrote {len(rows):,} rows -> {OUT}")
    n_inc = sum(1 for r in rows if r["med_inc"])
    n_rnt = sum(1 for r in rows if r["med_rent"])
    n_hsp = sum(1 for r in rows if r["per_hsp"])
    print(f"  med_inc populated:  {n_inc:,} ({100*n_inc/len(rows):.1f}%)")
    print(f"  med_rent populated: {n_rnt:,} ({100*n_rnt/len(rows):.1f}%)")
    print(f"  per_hsp populated:  {n_hsp:,} ({100*n_hsp/len(rows):.1f}%)")


if __name__ == "__main__":
    main()
