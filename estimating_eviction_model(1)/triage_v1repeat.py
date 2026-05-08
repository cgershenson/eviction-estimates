"""
v1repeat triage on completed chain CSVs (sampling phase only).

Drops first 250 saved rows (warmup) and analyzes the remaining 375 sampling
rows per chain. Compares per-chain mixing for diagnostic and key global
parameters; reports approximate Rhat for each.
"""

import csv
import math
import os
import sys

BASE = os.path.dirname(os.path.abspath(__file__))
N_WARMUP_ROWS = 250
MAX_TREEDEPTH = 10

KEY_PARAMS = [
    "lp__",
    "sigma",
    "sigma_state",
    "alpha_0",
    "alpha_land_ten",
    "tau_beta_state",
    "tau_beta_county",
    "tau_beta_year",
    "tau_alpha_state",
    "tau_alpha_ln_col",
    "tau_alpha_auto_ln",
    "tau_alpha_nups",
    "tau_alpha_pbns0",
    "tau_alpha_pcds0",
    "tau_alpha_pcds0_pbns0",
    "tau_beta_int_1",
    "tau_beta_int_2",
    "tau_beta_int_3",
    "tau_sigma_sq_auto_ln",
    "tau_sigma_sq_pbns0",
    "tau_sigma_sq_pcds0",
    "tau_sigma_sq_pcds0_pbns0",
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

        col_idx = {name: i for i, name in enumerate(header)}
        div_col = col_idx["divergent__"]
        td_col = col_idx["treedepth__"]
        param_cols = {p: col_idx[p] for p in params if p in col_idx}

        for i, line in enumerate(f):
            if i < N_WARMUP_ROWS:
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
        (f for f in os.listdir(BASE) if f.startswith("model_comb_v1repeat_") and f.endswith(".csv")),
        key=lambda x: int(x.replace("model_comb_v1repeat_", "").replace(".csv", "")),
    )
    if not chain_files:
        print("No v1repeat chain CSVs found.", file=sys.stderr)
        sys.exit(1)
    print(f"Processing {len(chain_files)} chains, dropping first {N_WARMUP_ROWS} warmup rows...\n")

    per_chain_div = {}
    per_chain_td = {}
    per_chain_n = {}
    per_chain_samples = {}

    for cf in chain_files:
        chain_id = int(cf.replace("model_comb_v1repeat_", "").replace(".csv", ""))
        path = os.path.join(BASE, cf)
        sys.stdout.write(f"  chain {chain_id}: ")
        sys.stdout.flush()
        n_div, n_td, n_total, samples = process_chain(path, KEY_PARAMS)
        per_chain_div[chain_id] = n_div
        per_chain_td[chain_id] = n_td
        per_chain_n[chain_id] = n_total
        per_chain_samples[chain_id] = samples
        sys.stdout.write(f"{n_total} sampling draws | div={n_div} | td_sat={n_td}\n")

    print("\n=== DIAGNOSTIC COUNTS PER CHAIN (sampling only) ===")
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
    print(f"{'TOTAL':>6} {total_div:>5,} {total_td:>7,} {100*total_div/total_n:>6.2f}% {100*total_td/total_n:>8.2f}%")

    print("\n=== PER-CHAIN POSTERIOR SUMMARIES + APPROX RHAT ===")
    for p in KEY_PARAMS:
        present_chains = [c for c in chains_sorted if per_chain_samples[c].get(p)]
        if not present_chains:
            print(f"\n  {p}: NOT PRESENT")
            continue
        print(f"\n  {p}:")
        print(f"    {'chain':>5} {'n':>5} {'mean':>11} {'sd':>11} {'q025':>11} {'q50':>11} {'q975':>11}")
        chain_means, chain_vars, chain_ns = [], [], []
        for c in present_chains:
            s = summarize(per_chain_samples[c][p])
            chain_means.append(s["mean"])
            chain_vars.append(s["sd"] ** 2)
            chain_ns.append(s["n"])
            print(f"    {c:>5} {s['n']:>5} {s['mean']:>11.4g} {s['sd']:>11.4g} "
                  f"{s['q025']:>11.4g} {s['q500']:>11.4g} {s['q975']:>11.4g}")
        if len(chain_means) > 1:
            grand_mean = sum(chain_means) / len(chain_means)
            B = sum((m - grand_mean) ** 2 for m in chain_means) / (len(chain_means) - 1)
            W = sum(chain_vars) / len(chain_vars)
            mean_n = sum(chain_ns) / len(chain_ns)
            if W > 0:
                var_plus = ((mean_n - 1) / mean_n) * W + B
                rhat_approx = math.sqrt(var_plus / W)
                flag = "  *** BAD ***" if rhat_approx > 1.05 else ("  ~ok" if rhat_approx <= 1.01 else "  borderline")
                print(f"    cross-chain: B={B:.4g} W={W:.4g} approx_Rhat={rhat_approx:.4f}{flag}")


if __name__ == "__main__":
    main()
