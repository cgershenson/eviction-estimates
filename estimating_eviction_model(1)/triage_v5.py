"""
v5 quick-triage diagnostic: stream chain CSVs, report
  - per-chain divergence and treedepth-saturation counts (post-warmup)
  - per-chain summaries (mean/sd/q025/q975) for key globals: lp__, sigma,
    alpha_0, tau_beta_*, tau_alpha_*
  - cross-chain mean spread (rough Rhat indicator) on the same params

Goal: identify whether v5's bad diagnostics (683 div, 3067 treedepth) come
from one stuck chain vs structural funnel geometry, and whether any tau is
pinned to a boundary (the funnel signature).

Stan output rows: 250 warmup + 375 sampling (thin=2, warmup=500).
Skip first 250 data rows of each chain.
"""

import csv
import math
import os
import sys
from collections import defaultdict

BASE = os.path.dirname(os.path.abspath(__file__))
N_WARMUP_ROWS = 250
MAX_TREEDEPTH = 10  # Stan default

# Parameters of interest. Diagnostic columns (lp__, treedepth__, divergent__)
# are picked up by name; tau_* and sigma are listed below.
KEY_PARAMS = [
    "lp__",
    "sigma",
    "alpha_0",
    "tau_beta_state",
    "tau_beta_county",
    "tau_beta_year",
    "tau_alpha_state",
    "tau_alpha_scrape_col",
    "tau_alpha_auto_scrape",
    "tau_alpha_nups",
    "tau_alpha_pbns0",
    "tau_alpha_pcds0",
    "tau_alpha_pcds0_pbns0",
    "tau_beta_int_1",
    "tau_beta_int_2",
    "tau_beta_int_3",
]


def quantile(sorted_vals, q):
    if not sorted_vals:
        return float("nan")
    n = len(sorted_vals)
    pos = q * (n - 1)
    lo = int(math.floor(pos))
    hi = int(math.ceil(pos))
    if lo == hi:
        return sorted_vals[lo]
    frac = pos - lo
    return sorted_vals[lo] * (1 - frac) + sorted_vals[hi] * frac


def summarize(samples):
    n = len(samples)
    if n == 0:
        return dict(n=0, mean=float("nan"), sd=float("nan"),
                    q025=float("nan"), q500=float("nan"), q975=float("nan"))
    mean = sum(samples) / n
    sd = math.sqrt(sum((x - mean) ** 2 for x in samples) / max(1, n - 1))
    s = sorted(samples)
    return dict(n=n, mean=mean, sd=sd,
                q025=quantile(s, 0.025),
                q500=quantile(s, 0.5),
                q975=quantile(s, 0.975))


def process_chain(path, params):
    """Stream a chain CSV; return (n_diverg, n_treedepth_sat, {param: [samples]})."""
    n_div = 0
    n_td = 0
    samples = {p: [] for p in params}

    with open(path, encoding="utf-8") as f:
        # skip Stan comment lines until header
        header = None
        for line in f:
            if line.startswith("#"):
                continue
            header = line.rstrip("\n").split(",")
            break
        if header is None:
            raise RuntimeError(f"No header in {path}")

        col_idx = {name: i for i, name in enumerate(header)}
        div_col = col_idx["divergent__"]
        td_col = col_idx["treedepth__"]

        # find param columns (some may be absent if parameter not in this model)
        param_cols = {}
        for p in params:
            if p in col_idx:
                param_cols[p] = col_idx[p]

        # iterate data rows; skip warmup
        for i, line in enumerate(f):
            if i < N_WARMUP_ROWS:
                continue
            cells = line.rstrip("\n").split(",")
            try:
                if int(float(cells[div_col])) == 1:
                    n_div += 1
                if int(float(cells[td_col])) >= MAX_TREEDEPTH:
                    n_td += 1
            except (ValueError, IndexError):
                continue
            for p, c in param_cols.items():
                try:
                    samples[p].append(float(cells[c]))
                except (ValueError, IndexError):
                    pass

    return n_div, n_td, samples


def main():
    chain_files = sorted(
        (f for f in os.listdir(BASE) if f.startswith("model_comb_v5_") and f.endswith(".csv")),
        key=lambda x: int(x.replace("model_comb_v5_", "").replace(".csv", "")),
    )
    if not chain_files:
        print("No v5 chain CSVs found.", file=sys.stderr)
        sys.exit(1)
    print(f"Processing {len(chain_files)} chains...\n")

    per_chain_div = {}
    per_chain_td = {}
    per_chain_samples = {}  # chain_id -> {param: [samples]}

    for cf in chain_files:
        chain_id = int(cf.replace("model_comb_v5_", "").replace(".csv", ""))
        path = os.path.join(BASE, cf)
        sys.stdout.write(f"  chain {chain_id}: ")
        sys.stdout.flush()
        n_div, n_td, samples = process_chain(path, KEY_PARAMS)
        per_chain_div[chain_id] = n_div
        per_chain_td[chain_id] = n_td
        per_chain_samples[chain_id] = samples
        n_samp = len(samples.get("lp__", []))
        sys.stdout.write(f"{n_samp} sampling draws | div={n_div} | td_sat={n_td}\n")

    # 1. Diagnostic counts table
    print("\n=== DIAGNOSTIC COUNTS PER CHAIN (post-warmup) ===")
    print(f"{'chain':>6} {'divergent':>10} {'td_sat':>8} {'%div':>7} {'%td_sat':>9}")
    chains_sorted = sorted(per_chain_div.keys())
    total_draws = sum(len(per_chain_samples[c].get("lp__", [])) for c in chains_sorted)
    for c in chains_sorted:
        n = len(per_chain_samples[c].get("lp__", []))
        pct_div = 100 * per_chain_div[c] / max(1, n)
        pct_td = 100 * per_chain_td[c] / max(1, n)
        print(f"{c:>6} {per_chain_div[c]:>10,} {per_chain_td[c]:>8,} {pct_div:>6.1f}% {pct_td:>8.1f}%")
    total_div = sum(per_chain_div.values())
    total_td = sum(per_chain_td.values())
    print(f"{'TOTAL':>6} {total_div:>10,} {total_td:>8,} {100*total_div/total_draws:>6.1f}% {100*total_td/total_draws:>8.1f}%")

    # 2. Per-chain summaries for key params
    print("\n=== PER-CHAIN POSTERIOR SUMMARIES (post-warmup) ===")
    for p in KEY_PARAMS:
        present_chains = [c for c in chains_sorted if per_chain_samples[c].get(p)]
        if not present_chains:
            print(f"\n  {p}: NOT PRESENT in chain CSVs")
            continue
        print(f"\n  {p}:")
        print(f"    {'chain':>5} {'n':>5} {'mean':>10} {'sd':>10} {'q025':>10} {'q50':>10} {'q975':>10}")
        chain_means = []
        chain_vars = []
        chain_ns = []
        for c in present_chains:
            s = summarize(per_chain_samples[c][p])
            chain_means.append(s["mean"])
            chain_vars.append(s["sd"] ** 2)
            chain_ns.append(s["n"])
            print(f"    {c:>5} {s['n']:>5} {s['mean']:>10.4g} {s['sd']:>10.4g} "
                  f"{s['q025']:>10.4g} {s['q500']:>10.4g} {s['q975']:>10.4g}")
        # rough Rhat indicator: ratio of cross-chain mean SD to mean within-chain SD
        if len(chain_means) > 1:
            grand_mean = sum(chain_means) / len(chain_means)
            B = sum((m - grand_mean) ** 2 for m in chain_means) / (len(chain_means) - 1)
            W = sum(chain_vars) / len(chain_vars)
            mean_n = sum(chain_ns) / len(chain_ns)
            if W > 0:
                # Standard split-Rhat formula approximation (treats each chain whole, not split)
                var_plus = ((mean_n - 1) / mean_n) * W + B
                rhat_approx = math.sqrt(var_plus / W) if W > 0 else float("nan")
                print(f"    cross-chain: B={B:.4g} W={W:.4g} approx_Rhat={rhat_approx:.4f}")

    print("\n=== INTERPRETATION GUIDE ===")
    print("• Divergences/td_sat concentrated in 1-2 chains → stuck region; rerun with init.")
    print("• Spread uniformly across all 10 chains → structural geometry; needs reparam.")
    print("• Any tau_* with q025 ~ 0 and chain-to-chain mean spread → funnel; non-center it.")
    print("• approx_Rhat > 1.05 → chains haven't mixed; tau or alpha may need attention.")
    print("• lp__ spread between chains (e.g., chain X is 100+ lower) → different mode.")


if __name__ == "__main__":
    main()
