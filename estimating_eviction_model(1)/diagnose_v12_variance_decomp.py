"""
Variance decomposition of v12's lambda_a (the linear predictor for log
filings). Each county-year's lambda_a is a sum of independent additive
components (beta_county, beta_state, beta_division, beta_year, etc.).
The variance contribution of each component, summed over all rows, tells
us how much each one explains.

For the random-effect-style components (beta_state, beta_county, beta_year,
beta_int_*), variance contribution = empirical variance of the realized
draws. For the 4-element beta_division (Census region fixed effects),
variance contribution = empirical variance across the 4 regions weighted
by row counts.
"""

import csv
import math
import os
import statistics
from collections import defaultdict

BASE = os.path.dirname(os.path.abspath(__file__))
N_WARMUP_ROWS = 250


def parse_chain(path, params, n_warmup):
    """Stream a chain CSV; return {param: [post-warmup samples]}."""
    samples = {p: [] for p in params}
    with open(path, encoding="utf-8") as f:
        for line in f:
            if line.startswith("#"):
                continue
            header = line.rstrip("\n").split(",")
            break
        col_idx = {n: i for i, n in enumerate(header)}
        param_cols = {p: col_idx[p] for p in params if p in col_idx}
        for i, line in enumerate(f):
            if i < n_warmup:
                continue
            cells = line.rstrip("\n").split(",")
            for p, c in param_cols.items():
                try:
                    samples[p].append(float(cells[c]))
                except (ValueError, IndexError):
                    pass
    return samples


def main():
    # Globals for variance decomposition: scale parameters from each
    # hierarchical block + beta_division values + sigma_state.
    globals_to_pull = [
        "sigma",
        "tau_beta_state",
        "tau_beta_county",
        "tau_beta_year",
        "tau_beta_int_1",
        "tau_beta_int_2",
        "tau_beta_int_3",
        "tau_delta_county_post2023",
        "beta_division.1",
        "beta_division.2",
        "beta_division.3",
        "beta_division.4",
    ]
    # Pull beta values too (for covariates × beta). v12 has 14 covariates:
    # 1 hh, 2 hhlow, 3 hhden, 4 njury, 5 pblk, 6 pblk40, 7 inc, 8 rent,
    # 9 rent1300, 10 unemp, 11 phsp, 12 filing_fee, 13 tri, 14 rent_burden.
    beta_params = [f"beta.{i}" for i in range(1, 15)]
    BETA_LABELS = {1:"hh", 2:"hhlow", 3:"hhden", 4:"njury", 5:"pblk",
                   6:"pblk40", 7:"inc", 8:"rent", 9:"rent1300", 10:"unemp",
                   11:"phsp", 12:"filing_fee", 13:"tri", 14:"rent_burden"}

    chains = sorted(
        f for f in os.listdir(BASE)
        if f.startswith("model_comb_v12_") and f.endswith(".csv")
    )
    if not chains:
        print("No v12 chain CSVs found.")
        return

    pooled = defaultdict(list)
    for cf in chains:
        path = os.path.join(BASE, cf)
        s = parse_chain(path, globals_to_pull + beta_params, N_WARMUP_ROWS)
        for p, lst in s.items():
            pooled[p].extend(lst)

    print(f"Chains pooled: {len(chains)}")
    print(f"Total post-warmup draws: {len(pooled.get('sigma', []))}\n")

    # Posterior medians and 90% CIs for each global
    def post_summary(vals):
        if not vals:
            return None
        s = sorted(vals)
        n = len(s)
        return {
            "mean": sum(vals)/n,
            "median": s[n//2],
            "p05": s[int(0.05*n)],
            "p95": s[int(0.95*n)],
            "sd": statistics.stdev(vals) if n > 1 else 0.0,
        }

    print(f"{'param':<32} {'median':>10} {'p05':>10} {'p95':>10}")
    for p in globals_to_pull:
        s = post_summary(pooled[p])
        if s is None:
            continue
        print(f"  {p:<30} {s['median']:>10.4g} {s['p05']:>10.4g} {s['p95']:>10.4g}")

    # ── Variance decomposition ──
    # All on log scale (since lambda_a is log scale).
    # For random-effect-style components, the per-realization variance ≈
    # tau^2. (Strictly, the variance of the realized vector for fitted data
    # is closer to tau^2 with shrinkage; but for parsimony we use tau^2.)
    # For beta_division (4 fixed effects), we compute variance across the
    # 4 region means, unweighted as a rough estimate of "explained variance
    # if you knew only region".
    print(f"\n=== Variance decomposition of lambda_a (log scale) ===")
    print(f"{'component':<28} {'variance':>12} {'SD':>10} {'% of explained':>16}")

    components = []
    # Random-effect components: variance ≈ tau^2
    for tau_name, label in [
        ("tau_beta_state",            "beta_state (state RE)"),
        ("tau_beta_county",           "beta_county (county RE)"),
        ("tau_beta_year",             "beta_year (national year RE)"),
        ("tau_beta_int_1",            "beta_int_1 (state×density)"),
        ("tau_beta_int_2",            "beta_int_2 (state×rent)"),
        ("tau_beta_int_3",            "beta_int_3 (state×unemp)"),
        ("tau_delta_county_post2023", "delta_county_post2023 (post-COVID shift)"),
    ]:
        tau_med = post_summary(pooled[tau_name])
        if tau_med is None:
            continue
        var = tau_med["median"] ** 2
        components.append((label, var, math.sqrt(var)))

    # Region: variance across the 4 region means
    bd_meds = []
    for i in range(1, 5):
        s = post_summary(pooled.get(f"beta_division.{i}", []))
        if s:
            bd_meds.append(s["median"])
    if len(bd_meds) == 4:
        var_region = statistics.variance(bd_meds)
        components.append(("beta_division (4 Census regions)", var_region, math.sqrt(var_region)))

    # beta (covariate effects): contribution depends on covariate variance.
    # Covariates were standardized in R (mean 0, sd 1), so each covariate
    # contributes beta_i^2 to the variance of lambda_a per row.
    # Print per-covariate breakdown so we can attribute v12's three new ones.
    beta_var_total = 0
    n_beta = 0
    per_cov_breakdown = []
    for i in range(1, 15):
        s = post_summary(pooled.get(f"beta.{i}", []))
        if s:
            v = s["median"] ** 2
            beta_var_total += v
            n_beta += 1
            per_cov_breakdown.append((BETA_LABELS.get(i, f"beta.{i}"), s["median"], v))
    if n_beta > 0:
        components.append((f"covariates ({n_beta} total)", beta_var_total, math.sqrt(beta_var_total)))

    # Per-covariate breakdown (printed AFTER main components, but cached here)
    print(f"\n=== Per-covariate variance contribution (sorted by magnitude) ===")
    print(f"{'covariate':<14} {'beta median':>12} {'variance':>10} {'% of cov tot':>13}")
    per_cov_breakdown.sort(key=lambda x: -x[2])
    for label, beta, var in per_cov_breakdown:
        pct = 100 * var / beta_var_total if beta_var_total else 0
        print(f"  {label:<14} {beta:>+12.4f} {var:>10.4g} {pct:>12.1f}%")

    # sigma (residual)
    sigma_med = post_summary(pooled["sigma"])
    if sigma_med:
        components.append(("sigma (residual log-noise)", sigma_med["median"]**2, sigma_med["median"]))

    grand_total = sum(v for _label, v, _sd in components)
    for label, var, sd in components:
        pct = 100 * var / grand_total if grand_total > 0 else 0
        print(f"  {label:<40} {var:>12.4g} {sd:>10.4f} {pct:>15.1f}%")
    print(f"  {'TOTAL':<40} {grand_total:>12.4g} {math.sqrt(grand_total):>10.4f}")

    print(f"\nNote: random-effect variance approximated by tau^2 (the prior")
    print(f"scale). For the actual realized contribution, the per-fitted-row")
    print(f"variance is shrunk somewhat toward zero by the data.")


if __name__ == "__main__":
    main()
