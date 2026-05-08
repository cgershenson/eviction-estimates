"""
v7 late-warmup triage on partial chain CSVs (run was stopped mid-warmup).

Skips early adaptation phase (first 100 saved rows ≈ iter 1-200) and looks
only at "late warmup" (saved rows 100+, ≈ iter 200+) to see whether HMC has
settled. Compares to v5's sampling-phase rates as a reference point.

Caveats:
  - Warmup samples are NOT posterior draws. Rhat/n_eff calculations would be
    misleading and aren't included.
  - lp__ comparison across chains during late warmup is suggestive of
    multimodality if chains are settling at different log-prob levels — but
    treat it as an early signal, not a verdict.
"""

import csv
import math
import os
import sys

BASE = os.path.dirname(os.path.abspath(__file__))
SKIP_ROWS = 100  # skip first ~100 saved warmup rows (early adaptation)
MAX_TREEDEPTH = 10

KEY_PARAMS = [
    "lp__",
    "sigma",
    "sigma_state",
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


def quantile(s, q):
    if not s:
        return float("nan")
    n = len(s)
    pos = q * (n - 1)
    lo = int(math.floor(pos))
    hi = int(math.ceil(pos))
    if lo == hi:
        return s[lo]
    frac = pos - lo
    return s[lo] * (1 - frac) + s[hi] * frac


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
    n_div = 0
    n_td = 0
    n_total = 0
    samples = {p: [] for p in params}

    with open(path, encoding="utf-8") as f:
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
        param_cols = {p: col_idx[p] for p in params if p in col_idx}

        for i, line in enumerate(f):
            if i < SKIP_ROWS:
                continue
            cells = line.rstrip("\n").split(",")
            try:
                if int(float(cells[div_col])) == 1:
                    n_div += 1
                if int(float(cells[td_col])) >= MAX_TREEDEPTH:
                    n_td += 1
                n_total += 1
            except (ValueError, IndexError):
                continue
            for p, c in param_cols.items():
                try:
                    samples[p].append(float(cells[c]))
                except (ValueError, IndexError):
                    pass

    return n_div, n_td, n_total, samples


def main():
    chain_files = sorted(
        (f for f in os.listdir(BASE) if f.startswith("model_comb_v7_") and f.endswith(".csv")),
        key=lambda x: int(x.replace("model_comb_v7_", "").replace(".csv", "")),
    )
    if not chain_files:
        print("No v7 chain CSVs found.", file=sys.stderr)
        sys.exit(1)
    print(f"Processing {len(chain_files)} chains, skipping first {SKIP_ROWS} saved rows (early warmup)...\n")

    per_chain_div = {}
    per_chain_td = {}
    per_chain_n = {}
    per_chain_samples = {}

    for cf in chain_files:
        chain_id = int(cf.replace("model_comb_v7_", "").replace(".csv", ""))
        path = os.path.join(BASE, cf)
        sys.stdout.write(f"  chain {chain_id}: ")
        sys.stdout.flush()
        n_div, n_td, n_total, samples = process_chain(path, KEY_PARAMS)
        per_chain_div[chain_id] = n_div
        per_chain_td[chain_id] = n_td
        per_chain_n[chain_id] = n_total
        per_chain_samples[chain_id] = samples
        sys.stdout.write(f"{n_total} late-warmup draws | div={n_div} | td_sat={n_td}\n")

    print("\n=== LATE-WARMUP DIAGNOSTIC COUNTS PER CHAIN ===")
    print("Compare to v5 sampling totals: 18.2% div, 81.8% td_sat overall")
    print(f"{'chain':>6} {'div':>5} {'td_sat':>7} {'%div':>7} {'%td_sat':>9}")
    chains_sorted = sorted(per_chain_div.keys())
    total_div = sum(per_chain_div.values())
    total_td = sum(per_chain_td.values())
    total_n = sum(per_chain_n.values())
    for c in chains_sorted:
        n = per_chain_n[c]
        pct_div = 100 * per_chain_div[c] / max(1, n)
        pct_td = 100 * per_chain_td[c] / max(1, n)
        print(f"{c:>6} {per_chain_div[c]:>5,} {per_chain_td[c]:>7,} {pct_div:>6.1f}% {pct_td:>8.1f}%")
    print(f"{'TOTAL':>6} {total_div:>5,} {total_td:>7,} {100*total_div/total_n:>6.1f}% {100*total_td/total_n:>8.1f}%")

    print("\n=== PER-CHAIN LATE-WARMUP DESCRIPTIVES (NOT POSTERIOR) ===")
    for p in KEY_PARAMS:
        present_chains = [c for c in chains_sorted if per_chain_samples[c].get(p)]
        if not present_chains:
            print(f"\n  {p}: NOT PRESENT in chain CSVs")
            continue
        print(f"\n  {p}:")
        print(f"    {'chain':>5} {'n':>5} {'mean':>10} {'sd':>10} {'q025':>10} {'q50':>10} {'q975':>10}")
        chain_means = []
        for c in present_chains:
            s = summarize(per_chain_samples[c][p])
            chain_means.append(s["mean"])
            print(f"    {c:>5} {s['n']:>5} {s['mean']:>10.4g} {s['sd']:>10.4g} "
                  f"{s['q025']:>10.4g} {s['q500']:>10.4g} {s['q975']:>10.4g}")
        if len(chain_means) > 1:
            mn, mx = min(chain_means), max(chain_means)
            print(f"    cross-chain mean range: [{mn:.4g}, {mx:.4g}]  spread={mx-mn:.4g}")

    print("\n=== INTERPRETATION ===")
    print("• If td_sat % is dropping below ~50% in late warmup, HMC is finding workable step sizes.")
    print("• If divergences are still 5%+ in late warmup, geometry is still bad.")
    print("• lp__ cross-chain spread: small (<10) = healthy; large (>50) = chains in different modes.")
    print("• Compare each tau_*'s cross-chain mean range to v5's full triage spread:")
    print("  v5 had tau_beta_year spread of ~0.8 (chain 1 at 0.897 vs others at 0.08-0.11).")
    print("  v5 had tau_beta_int_1 spread of ~0.04 across very tight per-chain SDs.")
    print("  If v7's late-warmup spread is much smaller, the constraint is helping.")


if __name__ == "__main__":
    main()
