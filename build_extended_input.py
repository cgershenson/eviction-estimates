"""
Build eviction_filings_input_extended.csv (2000–2025) by joining:
  1. Original eviction_filings_input.csv (2000–2018 baseline)
  2. County Database fiscal view (f_cdr for all years; year column is FY-end
     for fiscal-year states, calendar year for calendar-year states)
  3. LexisNexis counts (f_ln, 2000–2023)
  4. Supplementary f_scd (ETS + LSC, 2016–2025)
  5. ACS 2023 5-year covariates (for 2019–2025 rows)
  6. BLS-derived unemployment rate (already in ACS output as unemp_rate)

Output: eviction_filings_input_extended.csv with separate `undercount` and
`overcount` columns (replacing the v2 `cdr_suspect` flag) so the v3 Stan
model can treat the two cases as one-sided bounds rather than missing data.

Usage: python3 build_extended_input.py
"""

import csv
import os
import openpyxl
from collections import defaultdict

BASE_DIR = os.path.dirname(os.path.abspath(__file__))
MODEL_DIR = os.path.join(BASE_DIR, "estimating_eviction_model(1)")

ORIGINAL_INPUT  = os.path.join(MODEL_DIR, "eviction_filings_input.csv")
COUNTY_DB_XLSX  = "/Users/carleg/Documents/Claude Projects/County Database/Output/County Court Fiscal.xlsx"
LN_FILE         = os.path.join(BASE_DIR, "lexis-court-counts-260424.csv")
FSCD_SUPP       = os.path.join(BASE_DIR, "f_scd_supplement.csv")
ACS_FILE        = os.path.join(BASE_DIR, "acs_covariates_county.csv")              # static (re_co, hh_co, ihh_den, per_blk)
ACS_YEAR_FILE   = os.path.join(BASE_DIR, "acs_covariates_county_year.csv")         # v11: time-varying (med_inc, med_rent, per_hsp)
BLS_UNEMP_FILE  = os.path.join(BASE_DIR, "bls_unemployment_county_year.csv")       # v11: time-varying unemp_rate
FILING_FEE_FILE = os.path.join(BASE_DIR, "filing_fees.csv")                         # v12: county-static filing fee (Gomory)
TRI_FILE        = os.path.join(BASE_DIR, "coulson_tri_by_state.csv")               # v12: state-static Tenant Rights Index (Coulson et al.)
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


def load_acs_year_varying():
    """v11: Return (cofips5, year) -> {med_inc, med_rent, per_hsp}.

    Year-varying ACS covariates fetched by vintage (acs_covariates_county_year.csv).
    See fetch_acs_year_varying_covariates.py.
    """
    data = {}
    if not os.path.exists(ACS_YEAR_FILE):
        print(f"  WARNING: {ACS_YEAR_FILE} not found — falling back to static ACS only")
        return data
    with open(ACS_YEAR_FILE, encoding='utf-8') as f:
        for row in csv.DictReader(f):
            cofips = row['cofips'].zfill(5)
            try:
                year = int(row['year'])
            except (TypeError, ValueError):
                continue
            data[(cofips, year)] = {
                'med_inc':  row.get('med_inc', ''),
                'med_rent': row.get('med_rent', ''),
                'per_hsp':  row.get('per_hsp', ''),
            }
    print(f"  ACS year-varying: {len(data):,} county-year cells")
    return data


def load_bls_unemp():
    """v11: Return (cofips5, year) -> unemp_rate (BLS year-varying)."""
    data = {}
    if not os.path.exists(BLS_UNEMP_FILE):
        print(f"  WARNING: {BLS_UNEMP_FILE} not found")
        return data
    with open(BLS_UNEMP_FILE, encoding='utf-8') as f:
        for row in csv.DictReader(f):
            try:
                cofips = row['cofips'].zfill(5)
                year = int(row['year'])
                v = safe_float(row['unemp_rate'])
            except (TypeError, ValueError, KeyError):
                continue
            if v is not None:
                data[(cofips, year)] = v
    print(f"  BLS unemployment: {len(data):,} county-year cells")
    return data


def load_filing_fees():
    """v12: Return cofips5 -> filing_fee (Gomory et al. county-static)."""
    data = {}
    if not os.path.exists(FILING_FEE_FILE):
        print(f"  WARNING: {FILING_FEE_FILE} not found")
        return data
    with open(FILING_FEE_FILE, encoding='utf-8') as f:
        for row in csv.DictReader(f):
            try:
                cofips = str(row['GEOID']).zfill(5)
                v = safe_float(row['fee'])
            except (TypeError, ValueError, KeyError):
                continue
            if v is not None:
                data[cofips] = v
    print(f"  Filing fees: {len(data):,} counties")
    return data


def load_tri():
    """v12: Return state_name -> tri (Coulson et al. state-static Tenant Rights Index).

    TRI is a standardized index (mean 0, sd 1), so negative values are valid
    (most landlord-friendly states). Cannot use safe_float() because that
    drops negatives.
    """
    data = {}
    if not os.path.exists(TRI_FILE):
        print(f"  WARNING: {TRI_FILE} not found")
        return data
    with open(TRI_FILE, encoding='utf-8') as f:
        for row in csv.DictReader(f):
            v = row.get('tri', '')
            if v in (None, '', 'NA', 'nan'):
                continue
            try:
                data[row['state']] = float(v)
            except (TypeError, ValueError):
                continue
    print(f"  TRI (Coulson): {len(data):,} states")
    return data


def load_county_db():
    """
    Load f_cdr, undercount, and overcount from the County Database fiscal view.

    The fiscal view (`County Court Fiscal.xlsx`) has the `year` column re-keyed
    so that fiscal-year states' rows are placed at their FY end-year, giving a
    single uniform calendar timeline across all states.

    Returns (cofips5, year) -> {'f_cdr', 'undercount', 'overcount'}. Suspect
    flags are kept separate so v3's Stan model can apply one-sided bound
    likelihoods (undercount → lower bound, overcount → upper bound).
    """
    if not os.path.exists(COUNTY_DB_XLSX):
        print(f"  WARNING: County Database xlsx not found at {COUNTY_DB_XLSX}")
        return {}

    print(f"  Loading County Database xlsx: {os.path.basename(COUNTY_DB_XLSX)}")
    wb = openpyxl.load_workbook(COUNTY_DB_XLSX, read_only=True, data_only=True)
    ws = wb.active
    rows_iter = ws.iter_rows(values_only=True)
    hdr = list(next(rows_iter))
    idx = {h: n for n, h in enumerate(hdr)}

    data = {}
    for row in rows_iter:
        try:
            raw_fips = row[idx['fips_county']]
            if raw_fips is None:
                continue
            fips = str(int(float(raw_fips))).zfill(5)
            year_v = row[idx['year']]
            if year_v is None:
                continue
            year = int(float(year_v))

            obs = row[idx['filings_observed']]
            f_cdr = safe_float(obs) if obs is not None else None

            under = row[idx['undercount']] if 'undercount' in idx else None
            over  = row[idx['overcount']]  if 'overcount'  in idx else None
            under = 1 if under == 1 else 0
            over  = 1 if over  == 1 else 0

            data[(fips, year)] = {
                'f_cdr':      f_cdr,
                'undercount': under,
                'overcount':  over,
            }
        except (TypeError, ValueError):
            continue
    wb.close()
    print(f"  County Database: {len(data):,} county-year cells")
    return data


# ── Main assembly ─────────────────────────────────────────────────────────────

def build_extended():
    print("Loading inputs...")
    original = load_original_input()
    ln_data  = load_ln_data()
    fscd     = load_fscd_supplement()
    acs      = load_acs()
    acs_yv   = load_acs_year_varying()   # v11
    bls_unemp = load_bls_unemp()         # v11
    filing_fee = load_filing_fees()      # v12
    tri       = load_tri()                # v12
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

    # Output columns. v3 schema: cdr_suspect replaced by separate
    # `undercount` and `overcount` columns so the model can apply bound
    # likelihoods. cdr_suspect retained for back-compat / debugging.
    fieldnames = [
        'state', 'county', 'year', 'cofips',
        'hh_co', 'ow_co', 're_co',
        'f_cdr', 'undercount', 'overcount', 'cdr_suspect', 'cdr_lt',
        'f_scd', 'scd_suspect', 'scd_lt',
        'f_ln',
        'pauto', 'pcds', 'pbns', 'nups', 'collid',
        'med_inc', 'med_rent', 'per_wht', 'per_blk', 'per_hsp',
        'ihh_den', 'unemp_rate', 'njurevict',
        'filing_fee', 'tri',  # v12 additions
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

        # Suspect flags: County DB has separate undercount/overcount.
        # Original (pre-2019) Gromis input only has a binary `cdr_suspect`
        # without sign — for those rows we treat as missing (drop f_cdr) so
        # they don't get coerced into a bound the data can't justify.
        if (cofips, year) in cdb:
            undercount    = db.get('undercount', 0)
            overcount     = db.get('overcount', 0)
        else:
            undercount    = 0
            overcount     = 0
            orig_suspect  = safe_float(orig.get('cdr_suspect', ''))
            if orig_suspect == 1:
                f_cdr = None  # treat as missing in v3 (no signed-bound info)
        cdr_suspect = 1 if (undercount == 1 or overcount == 1) else 0

        # f_scd: original if available (2000-2018), then supplementary
        f_scd_orig    = safe_float(orig.get('f_scd', ''))
        f_scd_supp    = fscd.get((cofips, year))
        f_scd         = f_scd_orig if f_scd_orig is not None else f_scd_supp

        # f_ln: from LN file (2000-2023)
        f_ln = ln_data.get((cofips, year))

        # Covariates split into static (housing structure / race) and
        # year-varying (income, rent, unemployment, % Hispanic — v11).
        # Static covariates: original 2000-2018, static ACS for 2019+
        use_acs = (year >= 2019) or not orig
        hh_co    = acs_row.get('hh_co')    if use_acs else get('hh_co',    orig)
        re_co    = acs_row.get('re_co')    if use_acs else get('re_co',    orig)
        per_blk  = acs_row.get('per_blk')  if use_acs else get('per_blk',  orig)
        ihh_den  = acs_row.get('ihh_den')  if use_acs else get('ihh_den',  orig)

        # v11 year-varying covariates: prefer the year-varying ACS file for
        # all years; fall back to static ACS / Gromis original where missing.
        yv = acs_yv.get((cofips, year), {})
        med_inc  = yv.get('med_inc')  or (acs_row.get('med_inc')  if use_acs else get('med_inc',  orig))
        med_rent = yv.get('med_rent') or (acs_row.get('med_rent') if use_acs else get('med_rent', orig))
        per_hsp  = yv.get('per_hsp')  or ''   # v11 NEW; no fallback needed (just blank if missing)

        # v11 unemployment from BLS year-varying file; fall back to ACS static
        bls_v = bls_unemp.get((cofips, year))
        if bls_v is not None:
            unemp = bls_v
        else:
            unemp = acs_row.get('unemp_rate') if use_acs else get('unemp_rate', orig)

        # For 2019+: collid = 'court_only' (no LN collector)
        collid   = orig.get('collid', 'court_only') if orig else 'court_only'
        if year >= 2024:
            collid = 'court_only'

        state_name, county_name = fips_to_name.get(cofips, ('', ''))
        # Resolve final state name (used for TRI lookup); fall back to original
        # input's state field if fips_to_name lookup was empty.
        final_state = state_name or get('state', orig)
        row = {
            'state':      final_state,
            'county':     county_name or get('county', orig),
            'year':       year,
            'cofips':     cofips,
            'hh_co':      hh_co,
            'ow_co':      get('ow_co', orig),
            're_co':      re_co,
            'f_cdr':      '' if f_cdr is None else f_cdr,
            'undercount': undercount,
            'overcount':  overcount,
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
            'per_hsp':    per_hsp,
            'ihh_den':    ihh_den,
            'unemp_rate': unemp,
            'njurevict':  get('njurevict', orig),
            # v12 covariates
            'filing_fee': filing_fee.get(cofips, ''),
            'tri':        tri.get(final_state, ''),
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
    n_under = sum(1 for r in out_rows if r['undercount'] == 1)
    n_over  = sum(1 for r in out_rows if r['overcount']  == 1)
    n_clean = sum(1 for r in out_rows
                  if r['f_cdr'] != '' and r['undercount'] != 1 and r['overcount'] != 1)
    print(f"\nCoverage summary:")
    print(f"  f_cdr present: {n_f_cdr:,} / {len(out_rows):,} ({100*n_f_cdr/len(out_rows):.1f}%)")
    print(f"    clean:       {n_clean:,}")
    print(f"    undercount:  {n_under:,}")
    print(f"    overcount:   {n_over:,}")
    print(f"  f_scd present: {n_f_scd:,} / {len(out_rows):,} ({100*n_f_scd/len(out_rows):.1f}%)")
    print(f"  f_ln  present: {n_f_ln:,}  / {len(out_rows):,} ({100*n_f_ln/len(out_rows):.1f}%)")

    # v11: time-varying covariate coverage
    n_hsp = sum(1 for r in out_rows if r['per_hsp'] not in ('', None))
    n_inc = sum(1 for r in out_rows if r['med_inc'] not in ('', None))
    n_rnt = sum(1 for r in out_rows if r['med_rent'] not in ('', None))
    n_unmp = sum(1 for r in out_rows if r['unemp_rate'] not in ('', None))
    print(f"\n  v11 covariate coverage:")
    print(f"    med_inc:    {n_inc:,} ({100*n_inc/len(out_rows):.1f}%)")
    print(f"    med_rent:   {n_rnt:,} ({100*n_rnt/len(out_rows):.1f}%)")
    print(f"    per_hsp:    {n_hsp:,} ({100*n_hsp/len(out_rows):.1f}%)")
    print(f"    unemp_rate: {n_unmp:,} ({100*n_unmp/len(out_rows):.1f}%)")


if __name__ == "__main__":
    build_extended()
