"""
Fetch ACS 5-year 2023 covariates and BLS LAUS annual unemployment for 2019-2025,
at the county level.

Outputs (written to the same directory as this script):
  acs_covariates_county.csv        -- time-invariant ACS covariates (one row per county)
  bls_unemployment_county_year.csv -- annual unemployment rate (county × year)

Usage: python3 fetch_acs_bls.py
"""

import csv
import io
import json
import os
import time
import urllib.request
import zipfile
from collections import defaultdict

OUT_DIR = os.path.dirname(os.path.abspath(__file__))

# ── 1. Census county land area from 2023 Gazetteer ───────────────────────────

def fetch_land_area():
    """Return dict: cofips5 -> land area in sq meters (ALAND_SQMI * 2589988)."""
    print("Fetching Census county gazetteer (land area)...")
    url = "https://www2.census.gov/geo/docs/maps-data/data/gazetteer/2023_Gazetteer/2023_Gaz_counties_national.zip"
    with urllib.request.urlopen(url) as r:
        raw = r.read()
    zf = zipfile.ZipFile(io.BytesIO(raw))
    txt_name = [n for n in zf.namelist() if n.endswith(".txt")][0]
    land = {}
    with zf.open(txt_name) as f:
        reader = csv.DictReader(io.TextIOWrapper(f, encoding="utf-8"), delimiter="\t")
        for row in reader:
            fips = row["GEOID"].strip().zfill(5)
            try:
                # ALAND in sq meters
                land[fips] = float(row["ALAND"])
            except (ValueError, KeyError):
                pass
    print(f"  {len(land):,} counties with land area")
    return land


# ── 2. ACS 5-year 2023 covariates ────────────────────────────────────────────
# Variables:
#   B25003_003E  renter-occupied HH      → re_co
#   B11001_001E  total HH                → hh_co
#   B19013_001E  median HH income        → med_inc
#   B25064_001E  median gross rent       → med_rent
#   B02001_003E  Black or AA alone pop   → numerator for per_blk
#   B01001_001E  total population        → denominator for per_blk

ACS_VARS = "B25003_003E,B11001_001E,B19013_001E,B25064_001E,B02001_003E,B01001_001E,B23025_003E,B23025_005E"
ACS_YEAR = "2023"

# All 51 state FIPS codes (including DC)
STATE_FIPS = [
    "01","02","04","05","06","08","09","10","11","12","13","15","16","17","18",
    "19","20","21","22","23","24","25","26","27","28","29","30","31","32","33",
    "34","35","36","37","38","39","40","41","42","44","45","46","47","48","49",
    "50","51","53","54","55","56",
]


def fetch_acs(land_area):
    """Fetch ACS county data and return list of dicts with derived fields."""
    print(f"Fetching ACS {ACS_YEAR} 5-year county covariates...")
    all_rows = []
    for state in STATE_FIPS:
        url = (
            f"https://api.census.gov/data/{ACS_YEAR}/acs/acs5"
            f"?get={ACS_VARS}&for=county:*&in=state:{state}"
        )
        with urllib.request.urlopen(url) as r:
            data = json.load(r)
        header = data[0]
        for row in data[1:]:
            rec = dict(zip(header, row))
            cofips = (rec["state"] + rec["county"]).zfill(5)

            def safe_float(v, default=None):
                try:
                    f = float(v)
                    return f if f >= 0 else default
                except (TypeError, ValueError):
                    return default

            re_co   = safe_float(rec["B25003_003E"])
            hh_co   = safe_float(rec["B11001_001E"])
            med_inc = safe_float(rec["B19013_001E"])
            med_rent = safe_float(rec["B25064_001E"])
            blk_pop  = safe_float(rec["B02001_003E"])
            tot_pop  = safe_float(rec["B01001_001E"])

            per_blk = (blk_pop / tot_pop * 100) if (blk_pop is not None and tot_pop and tot_pop > 0) else None

            aland = land_area.get(cofips)
            ihh_den = (hh_co / aland) if (hh_co is not None and aland and aland > 0) else None

            # ACS-derived unemployment rate (B23025: in labor force / unemployed)
            lf  = safe_float(rec["B23025_003E"])
            unemp_n = safe_float(rec["B23025_005E"])
            unemp_rate = (unemp_n / lf * 100) if (unemp_n is not None and lf and lf > 0) else None

            all_rows.append({
                "cofips":     cofips,
                "re_co":      re_co,
                "hh_co":      hh_co,
                "med_inc":    med_inc,
                "med_rent":   med_rent,
                "per_blk":    per_blk,
                "ihh_den":    ihh_den,
                "unemp_rate": unemp_rate,
            })
        time.sleep(0.05)  # be polite to the API

    print(f"  {len(all_rows):,} counties fetched from ACS")
    return all_rows


# ── 3. BLS LAUS annual unemployment via API ───────────────────────────────────
# Series ID: LAUCN{FIPS5}0000000003 (unemployment rate)
# API v1 (no key): max 25 series per request, 500 requests/day
# Annual average = mean of available monthly values for that year

BLS_URL  = "https://api.bls.gov/publicAPI/v1/timeseries/data/"
BLS_START = "2019"
BLS_END   = "2025"
BATCH     = 25


def bls_series_id(cofips):
    return f"LAUCN{cofips.zfill(5)}0000000003"


def fetch_bls(all_cofips):
    """Fetch BLS LAUS monthly data → compute annual averages."""
    print(f"Fetching BLS LAUS 2019–2025 for {len(all_cofips):,} counties "
          f"({-(-len(all_cofips)//BATCH)} API calls)...")
    county_year_rates = {}   # (cofips, year) -> rate

    fips_list = sorted(all_cofips)
    for batch_start in range(0, len(fips_list), BATCH):
        batch = fips_list[batch_start:batch_start + BATCH]
        series_ids = [bls_series_id(f) for f in batch]

        payload = json.dumps({
            "seriesid":  series_ids,
            "startyear": BLS_START,
            "endyear":   BLS_END,
        }).encode()
        req = urllib.request.Request(
            BLS_URL, data=payload,
            headers={"Content-Type": "application/json"}
        )
        try:
            with urllib.request.urlopen(req, timeout=30) as r:
                data = json.load(r)
        except Exception as e:
            print(f"  Warning: batch {batch_start//BATCH + 1} failed ({e}), skipping")
            time.sleep(2)
            continue

        if data.get("status") != "REQUEST_SUCCEEDED":
            print(f"  Warning: batch {batch_start//BATCH + 1} returned status {data.get('status')}")

        for series in data.get("Results", {}).get("series", []):
            sid = series["seriesID"]
            cofips = sid[5:10]  # LAUCN{FIPS5}...
            # Group monthly values by year and average
            by_year = defaultdict(list)
            for obs in series["data"]:
                try:
                    by_year[obs["year"]].append(float(obs["value"]))
                except (ValueError, KeyError):
                    pass
            for year, vals in by_year.items():
                if vals:
                    county_year_rates[(cofips, year)] = round(sum(vals) / len(vals), 2)

        # Polite rate limiting
        time.sleep(0.6)
        if (batch_start // BATCH + 1) % 20 == 0:
            print(f"  ... {batch_start + BATCH} counties done")

    print(f"  {len(county_year_rates):,} county-year unemployment rates fetched")
    return county_year_rates


# ── 4. Write outputs ──────────────────────────────────────────────────────────

def write_acs(rows, path):
    fieldnames = ["cofips", "re_co", "hh_co", "med_inc", "med_rent", "per_blk", "ihh_den", "unemp_rate"]
    with open(path, "w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=fieldnames)
        w.writeheader()
        for row in sorted(rows, key=lambda r: r["cofips"]):
            w.writerow(row)
    print(f"  Wrote {len(rows):,} rows → {os.path.basename(path)}")


def write_bls(rates, path):
    rows = sorted(rates.items())
    with open(path, "w", newline="", encoding="utf-8") as f:
        w = csv.writer(f)
        w.writerow(["cofips", "year", "unemp_rate"])
        for (cofips, year), rate in rows:
            w.writerow([cofips, year, rate])
    print(f"  Wrote {len(rows):,} rows → {os.path.basename(path)}")


# ── Main ──────────────────────────────────────────────────────────────────────

if __name__ == "__main__":
    land_area = fetch_land_area()

    acs_rows = fetch_acs(land_area)
    write_acs(acs_rows, os.path.join(OUT_DIR, "acs_covariates_county.csv"))

    all_cofips = {r["cofips"] for r in acs_rows}
    bls_rates  = fetch_bls(all_cofips)
    write_bls(bls_rates, os.path.join(OUT_DIR, "bls_unemployment_county_year.csv"))

    print("Done.")
