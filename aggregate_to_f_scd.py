"""
Aggregate ETS (tract/ZIP) and LSC (county) monthly data to county-year f_scd.

Outputs:
  f_scd_ets_county_year.csv  -- from ETS Eviction Tracking System
  f_scd_lsc_county_year.csv  -- from LSC monthly county data
  f_scd_supplement.csv       -- combined: LSC preferred where available, ETS fills gaps

Usage: python3 aggregate_to_f_scd.py
"""

import csv
import os
from collections import defaultdict

CROSSWALK_FILE = "/tmp/zcta_county_2020.txt"
ETS_ALLSTATES  = "ets data/allstates_monthly_2020_2021.csv"
ETS_SITES      = "ets data/all_sites_monthly_2020_2021.csv"
LSC_FILE       = "lsc data/monthly_county_data_download.csv"
OUT_DIR        = "."


# ── 1. Load ZCTA-to-county crosswalk ─────────────────────────────────────────

def load_crosswalk(path):
    """Return dict: zip5 -> [(county_fips5, land_area_fraction)]."""
    raw = defaultdict(list)
    with open(path, encoding="utf-8-sig") as f:
        for row in csv.DictReader(f, delimiter="|"):
            zcta   = row["GEOID_ZCTA5_20"].strip()
            county = row["GEOID_COUNTY_20"].strip().zfill(5)
            land   = row["AREALAND_PART"].strip()
            if zcta and county and land:
                try:
                    raw[zcta].append((county, float(land)))
                except ValueError:
                    pass

    crosswalk = {}
    for zcta, entries in raw.items():
        total = sum(a for _, a in entries)
        if total > 0:
            crosswalk[zcta] = [(c, a / total) for c, a in entries]
        elif entries:
            crosswalk[zcta] = [(entries[0][0], 1.0)]
    return crosswalk


# ── 2. Parse ETS files → (county_fips, year) -> fractional filing sum ────────

def parse_month(month_str):
    """'MM/YYYY' -> int year."""
    parts = month_str.strip().split("/")
    return int(parts[1])


def add_ets_file(path, crosswalk, accumulator):
    """
    Read one ETS file, skip sealed rows, allocate tracts/ZIPs to counties,
    accumulate into {(cofips, year): total_filings}.
    Only adds a (GEOID, month) key that isn't already present (dedup).
    """
    seen = set()
    skipped_no_crosswalk = 0

    with open(path, encoding="utf-8") as f:
        for row in csv.DictReader(f):
            geoid   = row["GEOID"].strip()
            month   = row["month"].strip()
            filings = row["filings_2020"].strip()

            if geoid == "sealed" or not geoid or not filings:
                continue
            try:
                count = float(filings)
            except ValueError:
                continue

            key = (geoid, month)
            if key in seen:
                continue
            seen.add(key)

            year = parse_month(month)
            geo_type = row["type"].strip()

            if geo_type in ("Census Tract",) and len(geoid) == 11:
                # First 5 digits of tract FIPS = county FIPS
                cofips = geoid[:5].zfill(5)
                accumulator[(cofips, year)] += count

            elif geo_type in ("ZIP Code", "Zip Code") and len(geoid) == 5:
                if geoid in crosswalk:
                    for cofips, ratio in crosswalk[geoid]:
                        accumulator[(cofips, year)] += count * ratio
                else:
                    skipped_no_crosswalk += 1
            # 6-char or other anomalous GEOIDs are skipped

    if skipped_no_crosswalk:
        print(f"  [{os.path.basename(path)}] {skipped_no_crosswalk} ZIP rows skipped (no crosswalk match)")


def aggregate_ets(crosswalk):
    """Combine allstates + all_sites (dedup by GEOID+month), aggregate to county-year."""
    # Use a single seen-set across both files so all_sites doesn't re-add allstates rows.
    # We process allstates first (broader state coverage), then all_sites adds only new GEOIDs.
    accumulator = defaultdict(float)
    seen = set()

    for path in [ETS_ALLSTATES, ETS_SITES]:
        skipped_no_crosswalk = 0
        with open(path, encoding="utf-8") as f:
            for row in csv.DictReader(f):
                geoid   = row["GEOID"].strip()
                month   = row["month"].strip()
                filings = row["filings_2020"].strip()

                if geoid == "sealed" or not geoid or not filings:
                    continue
                try:
                    count = float(filings)
                except ValueError:
                    continue

                dedup_key = (geoid, month)
                if dedup_key in seen:
                    continue
                seen.add(dedup_key)

                year = parse_month(month)
                if year > 2025:
                    continue
                geo_type = row["type"].strip()

                if geo_type == "Census Tract" and len(geoid) == 11:
                    cofips = geoid[:5].zfill(5)
                    accumulator[(cofips, year)] += count

                elif geo_type in ("ZIP Code", "Zip Code") and len(geoid) == 5:
                    if geoid in crosswalk:
                        for cofips, ratio in crosswalk[geoid]:
                            accumulator[(cofips, year)] += count * ratio
                    else:
                        skipped_no_crosswalk += 1

        if skipped_no_crosswalk:
            print(f"  [{os.path.basename(path)}] {skipped_no_crosswalk} ZIP rows skipped (no crosswalk match)")

    # Round to integers (fractional allocation produces floats)
    return {k: round(v) for k, v in accumulator.items()}


# ── 3. Aggregate LSC monthly → county-year ───────────────────────────────────

def aggregate_lsc():
    """Sum LSC monthly filings_count by (fips, year)."""
    accumulator = defaultdict(int)
    with open(LSC_FILE, encoding="utf-8") as f:
        for row in csv.DictReader(f):
            fips    = str(row["fips"]).strip().zfill(5)
            date    = row["date"].strip()          # "YYYY-MM-DD HH:MM:SS"
            filings = row["filings_count"].strip()
            if not fips or not date or not filings:
                continue
            try:
                count = int(float(filings))
                year  = int(date[:4])
            except ValueError:
                continue
            accumulator[(fips, year)] += count
    return dict(accumulator)


# ── 4. Write outputs ──────────────────────────────────────────────────────────

def write_csv(path, data, source_col):
    rows = sorted(data.items())
    with open(path, "w", newline="", encoding="utf-8") as f:
        w = csv.writer(f)
        w.writerow(["cofips", "year", source_col])
        for (cofips, year), val in rows:
            w.writerow([cofips, year, val])
    print(f"  Wrote {len(rows):,} rows → {os.path.basename(path)}")


def write_combined(ets_data, lsc_data, path):
    """LSC preferred where available; ETS fills gaps. Both columns retained."""
    all_keys = set(ets_data) | set(lsc_data)
    rows = []
    for key in sorted(all_keys):
        cofips, year = key
        ets_val = ets_data.get(key, "")
        lsc_val = lsc_data.get(key, "")
        # Preferred value: LSC if present, else ETS
        combined = lsc_val if lsc_val != "" else ets_val
        rows.append((cofips, year, combined, ets_val, lsc_val))

    with open(path, "w", newline="", encoding="utf-8") as f:
        w = csv.writer(f)
        w.writerow(["cofips", "year", "f_scd_supplement", "f_scd_ets", "f_scd_lsc"])
        for row in rows:
            w.writerow(row)
    print(f"  Wrote {len(rows):,} rows → {os.path.basename(path)}")


# ── Main ──────────────────────────────────────────────────────────────────────

if __name__ == "__main__":
    script_dir = os.path.dirname(os.path.abspath(__file__))
    os.chdir(script_dir)

    print("Loading ZCTA crosswalk...")
    crosswalk = load_crosswalk(CROSSWALK_FILE)
    print(f"  {len(crosswalk):,} ZCTAs loaded")

    print("Aggregating ETS data (tract + ZIP → county-year)...")
    ets_data = aggregate_ets(crosswalk)
    print(f"  {len(ets_data):,} county-year cells")

    print("Aggregating LSC data (monthly → county-year)...")
    lsc_data = aggregate_lsc()
    print(f"  {len(lsc_data):,} county-year cells")

    print("Writing output files...")
    write_csv(os.path.join(OUT_DIR, "f_scd_ets_county_year.csv"),  ets_data, "f_scd_ets")
    write_csv(os.path.join(OUT_DIR, "f_scd_lsc_county_year.csv"),  lsc_data, "f_scd_lsc")
    write_combined(ets_data, lsc_data, os.path.join(OUT_DIR, "f_scd_supplement.csv"))
    print("Done.")
