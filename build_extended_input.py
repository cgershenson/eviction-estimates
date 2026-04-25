"""
Build eviction_filings_input_extended.csv (2000–2025) by joining:
  1. Original eviction_filings_input.csv (2000–2018 baseline)
  2. County Database output (f_cdr for all years)
  3. LexisNexis counts (f_ln, 2000–2023)
  4. Supplementary f_scd (ETS + LSC, 2016–2025)
  5. ACS 2023 5-year covariates (for 2019–2025 rows)
  6. BLS-derived unemployment rate (already in ACS output as unemp_rate)

Output: eviction_filings_input_extended.csv (same schema as original + cdr_suspect)

Usage: python3 build_extended_input.py
"""

import csv
import os
from collections import defaultdict

BASE_DIR = os.path.dirname(os.path.abspath(__file__))
MODEL_DIR = os.path.join(BASE_DIR, "estimating_eviction_model(1)")

ORIGINAL_INPUT  = os.path.join(MODEL_DIR, "eviction_filings_input.csv")
COUNTY_DB_CSV   = "/tmp/eviction_v3.csv"   # full CSV with best_guess_filings
LN_FILE         = os.path.join(BASE_DIR, "lexis-court-counts-260424.csv")
FSCD_SUPP       = os.path.join(BASE_DIR, "f_scd_supplement.csv")
ACS_FILE        = os.path.join(BASE_DIR, "acs_covariates_county.csv")
STATE_REGIONS   = os.path.join(MODEL_DIR, "state-regions.csv")
OUTPUT_FILE     = os.path.join(MODEL_DIR, "eviction_filings_input_extended.csv")

YEARS = list(range(2000, 2026))

STATE_ABBR = {
    'Alabama':'AL','Alaska':'AK','Arizona':'AZ','Arkansas':'AR','California':'CA',
    'Colorado':'CO','Connecticut':'CT','Delaware':'DE','District of Columbia':'DC',
    'Florida':'FL','Georgia':'GA','Hawaii':'HI','Idaho':'ID','Illinois':'IL',
    'Indiana':'IN','Iowa':'IA','Kansas':'KS','Kentucky':'KY','Louisiana':'LA',
    'Maine':'ME','Maryland':'MD','Massachusetts':'MA','Michigan':'MI','Minnesota':'MN',
    'Mississippi':'MS','Missouri':'MO','Montana':'MT','Nebraska':'NE','Nevada':'NV',
    'New Hampshire':'NH','New Jersey':'NJ','New Mexico':'NM','New York':'NY',
    'North Carolina':'NC','North Dakota':'ND','Ohio':'OH','Oklahoma':'OK',
    'Oregon':'OR','Pennsylvania':'PA','Rhode Island':'RI','South Carolina':'SC',
    'South Dakota':'SD','Tennessee':'TN','Texas':'TX','Utah':'UT','Vermont':'VT',
    'Virginia':'VA','Washington':'WA','West Virginia':'WV','Wisconsin':'WI','Wyoming':'WY',
}

# Manual FIPS overrides for LN county names that don't match after suffix stripping
LN_NAME_OVERRIDES = {
    # (state_abbr, LN_county_upper): cofips5
    ('DC', 'DISTRICT OF COLUMBIA'): '11001',
    ('GA', 'DE KALB'):              '13089',
    ('VA', 'RICHMOND CITY'):        '51760',
    ('MS', 'DE SOTO'):              '28033',
    ('MD', 'BALTIMORE CITY'):       '24510',
    ('IN', 'LA PORTE'):             '18091',
    ('MD', "ST MARY'S"):            '24037',
    ('NV', 'CARSON CITY'):          '32510',
    ('IN', 'DE KALB'):              '18033',
    ('IL', 'DE KALB'):              '17037',
    ('LA', 'ST TAMMANY'):           '22103',
    ('WI', 'SAINT CROIX'):          '55109',
    ('LA', 'ST LANDRY'):            '22097',
    ('AL', 'ST CLAIR'):             '01115',
    ('MT', 'BUTTE-SILVER BOW'):     '30093',
    ('AL', 'DE KALB'):              '01049',
    ('LA', 'ST MARTIN'):            '22099',
    ('FL', 'DE SOTO'):              '12027',
    ('CO', 'LAPLATA'):              '08067',
    ('LA', 'ST MARY'):              '22101',
    ('TN', 'DE KALB'):              '47041',
    ('MO', 'DE KALB'):              '29063',
    ('AK', 'MATANUSKA SUSITNA'):    '02170',
    ('AK', 'JUNEAU'):               '02110',
    ('MT', 'ANACONDA-DEER LODGE'):  '30001',
    ('TX', 'DE WITT'):              '48123',
    ('NY', 'ST LAWRENCE'):          '36089',
    ('LA', 'ST BERNARD'):           '22087',
    ('LA', 'ST CHARLES'):           '22089',
    ('LA', 'ST JAMES'):             '22093',
    ('LA', 'ST JOHN THE BAPTIST'):  '22095',
    ('AK', 'VALDEZ CORDOVA'):       '02261',
}


# ── Helpers ───────────────────────────────────────────────────────────────────

def safe_float(v):
    if v in (None, '', 'NA', 'nan'): return None
    try:
        f = float(v)
        return None if f < 0 else f
    except (TypeError, ValueError):
        return None


def load_original_input():
    """Return dict (cofips5, year) -> row dict (all original columns)."""
    data = {}
    with open(ORIGINAL_INPUT, encoding='utf-8') as f:
        for row in csv.DictReader(f):
            cofips = str(row['cofips']).zfill(5)
            year   = int(row['year'])
            if 2000 <= year <= 2025:
                row['cofips'] = cofips
                data[(cofips, year)] = row
    print(f"  Original input: {len(data):,} rows")
    return data


def load_ln_data():
    """Return (cofips5, year) -> ln_count."""
    # Build county name → cofips from original input
    name_to_fips = {}
    seen = set()
    with open(ORIGINAL_INPUT, encoding='utf-8') as f:
        for row in csv.DictReader(f):
            full_state = row['state']
            abbr = STATE_ABBR.get(full_state)
            if not abbr: continue
            county = row['county']
            for suffix in [' County', ' Parish', ' Borough', ' Census Area',
                           ' Municipality', ' City and Borough', ' City', ' District']:
                if county.endswith(suffix):
                    county = county[:-len(suffix)]
                    break
            key = (abbr, county.upper())
            if key not in seen:
                name_to_fips[key] = str(row['cofips']).zfill(5)
                seen.add(key)
    name_to_fips.update(LN_NAME_OVERRIDES)

    ln = {}
    skipped = 0
    with open(LN_FILE, encoding='utf-8') as f:
        for row in csv.DictReader(f):
            year = int(row['year'])
            if not (2000 <= year <= 2023): continue
            key = (row['state'], row['county'].upper())
            cofips = name_to_fips.get(key)
            if cofips is None:
                if row['county'] != 'N/A':
                    skipped += 1
                continue
            prev = ln.get((cofips, year), 0)
            ln[(cofips, year)] = prev + int(row['n'])
    print(f"  LN data: {len(ln):,} county-year cells ({skipped} rows skipped – no FIPS match)")
    return ln


def load_fscd_supplement():
    """Return (cofips5, year) -> f_scd_supplement value."""
    data = {}
    with open(FSCD_SUPP, encoding='utf-8') as f:
        for row in csv.DictReader(f):
            v = safe_float(row['f_scd_supplement'])
            if v is not None:
                data[(row['cofips'].zfill(5), int(row['year']))] = v
    print(f"  f_scd supplement: {len(data):,} county-year cells")
    return data


def load_acs():
    """Return cofips5 -> dict of ACS covariates."""
    data = {}
    with open(ACS_FILE, encoding='utf-8') as f:
        for row in csv.DictReader(f):
            data[row['cofips'].zfill(5)] = row
    print(f"  ACS covariates: {len(data):,} counties")
    return data


def load_county_db():
    """
    Load f_cdr and cdr_suspect from the County Database CSV.
    f_cdr = filings_observed if not null, else best_guess_filings.
    cdr_suspect = 1 if undercount=1 OR overcount=1.
    Returns (cofips5, year) -> dict.
    """
    if not os.path.exists(COUNTY_DB_CSV):
        print(f"  WARNING: County Database CSV not found at {COUNTY_DB_CSV}")
        return {}

    print(f"  Loading County Database CSV: {os.path.basename(COUNTY_DB_CSV)}")
    data = {}
    with open(COUNTY_DB_CSV, encoding='utf-8') as f:
        for row in csv.DictReader(f):
            try:
                raw_fips = row.get('fips_county', '')
                fips = str(int(float(raw_fips))).zfill(5) if raw_fips else None
                year = int(float(row['year'])) if row.get('year') else None
                if not fips or not year: continue
                obs  = safe_float(row.get('filings_observed'))
                best = safe_float(row.get('best_guess_filings'))
                f_cdr   = obs if obs is not None else best
                under   = safe_float(row.get('undercount'))
                over    = safe_float(row.get('overcount'))
                suspect = int(bool(under == 1 or over == 1))
                data[(fips, year)] = {'f_cdr': f_cdr, 'cdr_suspect': suspect}
            except (TypeError, ValueError):
                continue
    print(f"  County Database: {len(data):,} county-year cells")
    return data


# ── Main assembly ─────────────────────────────────────────────────────────────

def build_extended():
    print("Loading inputs...")
    original = load_original_input()
    ln_data  = load_ln_data()
    fscd     = load_fscd_supplement()
    acs      = load_acs()
    cdb      = load_county_db()

    # All county-year keys: union of original + county DB
    all_keys = set(original.keys()) | set(cdb.keys())
    # Ensure all years 2000-2025 for counties that appear in any source
    all_cofips = set(k[0] for k in all_keys)
    all_keys = {(c, y) for c in all_cofips for y in YEARS}

    # Build cofips → (state, county) lookup from any available source
    fips_to_name = {}
    for (cofips, year), row in original.items():
        if cofips not in fips_to_name and row.get('state'):
            fips_to_name[cofips] = (row['state'], row['county'])
    # Fill gaps from County Database CSV directly
    if len(fips_to_name) < len(all_cofips):
        with open(COUNTY_DB_CSV, encoding='utf-8') as f:
            for row in csv.DictReader(f):
                try:
                    fips = str(int(float(row['fips_county']))).zfill(5)
                except (ValueError, TypeError):
                    continue
                if fips not in fips_to_name and row.get('state'):
                    fips_to_name[fips] = (row['state'], row['county'])

    print(f"\nAssembling {len(all_keys):,} county-year rows...")

    # Output columns (same as original + cdr_suspect)
    fieldnames = [
        'state', 'county', 'year', 'cofips',
        'hh_co', 'ow_co', 're_co',
        'f_cdr', 'cdr_suspect', 'cdr_lt',
        'f_scd', 'scd_suspect', 'scd_lt',
        'f_ln',
        'pauto', 'pcds', 'pbns', 'nups', 'collid',
        'med_inc', 'med_rent', 'per_wht', 'per_blk',
        'ihh_den', 'unemp_rate', 'njurevict',
    ]

    out_rows = []
    for cofips, year in sorted(all_keys):
        orig = original.get((cofips, year), {})
        db   = cdb.get((cofips, year), {})
        acs_row = acs.get(cofips, {})

        # Skip rows where we have no data at all
        if not orig and not db and cofips not in acs:
            continue

        def get(field, *sources):
            for src in sources:
                v = src.get(field)
                if v not in (None, '', 'NA'):
                    return v
            return ''

        # f_cdr: from county DB (new) if available, else original
        f_cdr_new     = db.get('f_cdr')
        f_cdr_orig    = safe_float(orig.get('f_cdr', ''))
        f_cdr         = f_cdr_new if f_cdr_new is not None else f_cdr_orig
        cdr_suspect   = db.get('cdr_suspect', orig.get('cdr_suspect', ''))

        # f_scd: original if available (2000-2018), then supplementary
        f_scd_orig    = safe_float(orig.get('f_scd', ''))
        f_scd_supp    = fscd.get((cofips, year))
        f_scd         = f_scd_orig if f_scd_orig is not None else f_scd_supp

        # f_ln: from LN file (2000-2023)
        f_ln = ln_data.get((cofips, year))

        # Covariates: original for 2000-2018, ACS 2023 for 2019+
        use_acs = (year >= 2019) or not orig
        hh_co    = acs_row.get('hh_co')    if use_acs else get('hh_co',    orig)
        re_co    = acs_row.get('re_co')    if use_acs else get('re_co',    orig)
        med_inc  = acs_row.get('med_inc')  if use_acs else get('med_inc',  orig)
        med_rent = acs_row.get('med_rent') if use_acs else get('med_rent', orig)
        per_blk  = acs_row.get('per_blk')  if use_acs else get('per_blk',  orig)
        ihh_den  = acs_row.get('ihh_den')  if use_acs else get('ihh_den',  orig)
        unemp    = acs_row.get('unemp_rate') if use_acs else get('unemp_rate', orig)

        # For 2019+: collid = 'court_only' (no LN collector)
        collid   = orig.get('collid', 'court_only') if orig else 'court_only'
        if year >= 2024:
            collid = 'court_only'

        state_name, county_name = fips_to_name.get(cofips, ('', ''))
        row = {
            'state':      state_name or get('state', orig),
            'county':     county_name or get('county', orig),
            'year':       year,
            'cofips':     cofips,
            'hh_co':      hh_co,
            'ow_co':      get('ow_co', orig),
            're_co':      re_co,
            'f_cdr':      '' if f_cdr is None else f_cdr,
            'cdr_suspect': cdr_suspect,
            'cdr_lt':     get('cdr_lt', orig),
            'f_scd':      '' if f_scd is None else f_scd,
            'scd_suspect': get('scd_suspect', orig),
            'scd_lt':     get('scd_lt', orig),
            'f_ln':       '' if f_ln is None else f_ln,
            'pauto':      get('pauto', orig),
            'pcds':       get('pcds', orig),
            'pbns':       get('pbns', orig),
            'nups':       get('nups', orig),
            'collid':     collid,
            'med_inc':    med_inc,
            'med_rent':   med_rent,
            'per_wht':    get('per_wht', orig),
            'per_blk':    per_blk,
            'ihh_den':    ihh_den,
            'unemp_rate': unemp,
            'njurevict':  get('njurevict', orig),
        }
        out_rows.append(row)

    print(f"Writing {len(out_rows):,} rows to {os.path.basename(OUTPUT_FILE)}...")
    with open(OUTPUT_FILE, 'w', newline='', encoding='utf-8') as f:
        w = csv.DictWriter(f, fieldnames=fieldnames)
        w.writeheader()
        w.writerows(out_rows)
    print("Done.")

    # Summary
    n_f_cdr = sum(1 for r in out_rows if r['f_cdr'] != '')
    n_f_scd = sum(1 for r in out_rows if r['f_scd'] != '')
    n_f_ln  = sum(1 for r in out_rows if r['f_ln']  != '')
    print(f"\nCoverage summary:")
    print(f"  f_cdr present: {n_f_cdr:,} / {len(out_rows):,} ({100*n_f_cdr/len(out_rows):.1f}%)")
    print(f"  f_scd present: {n_f_scd:,} / {len(out_rows):,} ({100*n_f_scd/len(out_rows):.1f}%)")
    print(f"  f_ln  present: {n_f_ln:,}  / {len(out_rows):,} ({100*n_f_ln/len(out_rows):.1f}%)")


if __name__ == "__main__":
    build_extended()
