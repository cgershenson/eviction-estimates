# Methods Report Addendum: v11 → v12 Covariate Additions

**Date:** 2026-05-08
**Models:** v11 (baseline), v12 (with three new covariates + KS data load)

## Summary

Between v11 and v12, three new covariates were added to test whether richer
predictor structure could reduce residual log-variance (sigma) of the
eviction-filings model. The result: **adding these covariates yielded
essentially no improvement in sigma**, but improved the model's diagnostic
health and explanatory completeness. This addendum documents the test, what
was learned, and what is retained.

---

## v12 changes from v11

### 1. New covariates added to `ccov` (k = 11 → 14)

#### filing_fee
- **Source:** Gomory et al., Eviction Lab — *Tenants Pay for Cheap Evictions*
  (`https://evictionlab.org/tenants-pay-for-cheap-evictions/`).
- **Definition:** county-level dollar amount of the eviction filing fee.
  County-static (one value per county; fees rarely change year-over-year).
- **Range observed:** $15 – $350 across 3,118 US counties; median $97,
  mean $110.
- **Transformation:** `log(filing_fee)` then standardized to mean 0, SD 1
  (consistent with all other ccov columns).
- **Rationale:** filing fees are a direct policy lever. Higher fees raise
  the cost of filing, predicting deterrence and lower filing counts.
  Provides a within-state heterogeneity dimension (filing fees vary by
  county within a state) that the state random effect cannot absorb.

#### tri (Tenant Rights Index)
- **Source:** Coulson, Le, Ortego-Marti, Shen 2025 (Journal of Urban Economics
  Vol 147), Table 2.
- **Definition:** state-level standardized index from PCA on twelve
  landlord-tenant law provisions (deposit limits, deposit-return deadlines,
  rent withholding rights, regular and lease-violation termination notice
  requirements, repair-and-deduct, self-help eviction rules, right to stay,
  rent-control preemption). Already standardized to mean 0, SD 1 across
  states.
- **Range observed:** −3.36 (Utah, most landlord-friendly) to +3.47 (Hawaii,
  most tenant-friendly).
- **Transformation:** none beyond the standardization the loop applies.
- **Rationale:** captures the legal regime governing landlord-tenant
  disputes. Tenant-friendly states might see *fewer* filings (deterrence)
  or *more* (more cases reach the docket); the literature is mixed.

#### rent_burden
- **Definition:** `log((med_rent × 12) / med_inc + 0.01)` per county-year.
  Annualizes rent so the ratio is dimensionally comparable to income.
- **Source:** ACS year-vintage covariates already loaded for v11
  (`acs_covariates_county_year.csv`).
- **Rationale:** rent burden (housing-cost stress) is a non-additive
  interaction of `med_inc` and `med_rent`. The pre-v12 model included
  both as separate covariates, but their additive form cannot capture
  the stress effect of high rent *at low income*.

### 2. Data update: Kansas 2000–2025 loaded

The Kansas Office of Judicial Administration provided their forcible-detainer
filing counts (LM + CV "Forcible Detainer" case types, "Original Filings"
only) for 2000-2025. The data was extracted via
`Raw Data/Kansas/extract_kansas.py` and merged into the workingfile,
adding 1,617 county-year cells. Per the source's caveat ("take 2000-2006
with a grain of salt"), those years were marked `undercount=1`. The fiscal
view was rebuilt and the model input regenerated, yielding 1,472 newly
**clean** f_cdr rows that anchor the y_a likelihood.

The "FY2018" sheet's Date Range header confirmed it is calendar 2018,
not fiscal — the sheet name was misleading. It was treated as `year=2018,
fiscal_year=NULL` consistent with all other Kansas years.

---

## Results

### Sampler diagnostics (v11 vs v12)

| Metric | v11 | v12 | Direction |
|---|---|---|---|
| Divergent transitions | 9 | **5** | v12 cleaner |
| Treedepth saturated | 0 | 0 | unchanged |
| All Rhat ≤ 1.005 | ✓ | ✓ | unchanged |
| Coverage @ 90% predictive CI | 92.2% | 91.9% | v12 closer to 90% nominal |
| Wall time per chain | ~14 hr | ~12-14 hr | v12 marginally faster |

Both runs are well-converged. v12 has the cleanest sampler diagnostics of
any run in the project.

### Residual log-variance (sigma)

| Run | sigma |
|---|---|
| v1repeat (Gromis 2025-model code on rebuilt input) | 0.327 |
| v9 (full COVID exclusion) | 0.291 |
| v10 (+ post-2023 county shift) | 0.272 |
| v11 (+ time-varying econ + per_hsp) | 0.272 |
| **v12 (+ filing_fee + tri + rent_burden + KS data)** | **0.269** |
| Gromis 2018 reference (paper) | ~0.19 |

The v11 → v12 sigma reduction is **0.003** (about 1% of v11's value).

### Per-covariate variance contribution (v12)

The variance decomposition computes each component's contribution to the
total variance of `lambda_a` (the log linear-predictor):

| Component | Variance | % of total |
|---|---|---|
| Covariates (14 of them) | 2.25 | **71.5%** |
| beta_state (state random effect) | 0.43 | 13.7% |
| beta_division (4 Census regions) | 0.18 | 5.8% |
| beta_county | 0.11 | 3.6% |
| delta_county_post2023 | 0.08 | 2.7% |
| sigma (residual) | 0.07 | 2.3% |
| Other (year, interactions) | 0.013 | 0.4% |

Within the covariate block, `hh` (log renter household count) dominates at
**98.3%** of covariate variance. The three new v12 covariates contribute
collectively ~0.18% of total log-variance:

| Covariate | β median | Variance contribution | % of total |
|---|---|---|---|
| filing_fee | −0.073 | 0.0053 | 0.17% |
| tri | +0.012 | 0.00014 | 0.005% |
| rent_burden | +0.009 | 0.00009 | 0.003% |

### Baldwin AL 2018 (running spot-check)

| Run | q05 | q50 | q95 | width | σ_eff |
|---|---|---|---|---|---|
| Gromis 2022 | 598 | 852 | 1165 | 567 | 0.19 |
| v11 | 522 | 799 | 1247 | 725 | 0.29 |
| v12 | 525 | 801 | 1226 | 700 | 0.27 |

CI width tightened by ~3.5% v11 → v12 — a small improvement consistent
with the small sigma reduction.

---

## Interpretation: why the new covariates are nearly null

### TRI (≈ 0% contribution): redundant with beta_state

The state random effect, `beta_state`, is a vector with a normal prior
parameterized by a learned hyperparameter `tau_beta_state`. With 52
states (including state2 splits) and ample data per state, this random
effect can fit any state-level signal, including the TRI dimension. TRI
is essentially a fixed linear projection of one direction in state space;
`beta_state` already spans that direction (and every other state-level
direction).

This is a general point: **once a state random effect is in the model,
adding state-static covariates produces near-zero additional fit**.
Coefficient estimates on such covariates may be statistically distinguishable
from zero in some samples, but their contribution to predictive variance
is negligible compared to what the state RE already captures.

### rent_burden (≈ 0% contribution): redundant with inc + rent

Both `inc` (log standardized income) and `rent` (log standardized rent) are
already in the model as separate additive covariates. Their linear
combination spans the rent_burden direction. The model fits the data
identically whether rent_burden is included as a third variable or omitted.
Including it primarily widens the posterior CIs on the individual `inc`
and `rent` coefficients (multicollinearity) without changing the joint
posterior on `lambda_a` or the predictive distribution.

For a model whose primary use is *prediction* (not causal estimation of
individual coefficients), this redundancy is harmless. The variable is
retained no longer than necessary.

### filing_fee (~0.2% contribution): real but small

Filing_fee earns a coefficient β = −0.073, directionally consistent with
the deterrence hypothesis (higher fees → fewer filings) found in Gomory et
al. The effect is statistically distinguishable from zero, but its
absolute contribution to log-variance is small.

The reason is partially redundancy with `beta_state` (state-level filing
fee differences are absorbed by the state RE), and partially that filing
fees range over a relatively narrow log-band (log $15 to log $350 ≈ 2.7
to 5.9 in log-dollars; standardized SD ≈ 1, so the contribution to
log-filings via β × ccov is on the order of 0.07 standard deviations of
the size-of-county effect).

`filing_fee` retains methodological value as a policy-relevant covariate
that aligns with prior literature, even though its contribution to the
predictive distribution is small.

---

## Decisions for v13+

1. **Drop `tri`.** Pure redundancy with state random effect. No predictive value.
2. **Drop `rent_burden`.** Pure redundancy with `inc + rent`. No predictive value.
3. **Retain `filing_fee`.** Small but directionally meaningful contribution, defensible policy variable.

## Generalizable lesson

This experiment confirms that **static state-level covariates contribute
negligibly** to a model that already includes a state random effect. The
only state-level covariates with meaningful effect are those that vary
*within* the state random effect's residual structure — e.g., variables
that interact with time when the state RE is time-invariant.

Future model improvements aimed at reducing sigma should target either:

1. **Within-state heterogeneity** — county-specific time trends, county ×
   era effects, or higher-resolution time variables.
2. **More direct y_a observations** — additional clean f_cdr cells from
   data sources we haven't yet incorporated. The Kansas data load in v12
   added 1,472 such cells, contributing more to model identification than
   any of the three new covariates.

The remaining sigma gap to Gromis 2018 (~0.08) likely reflects irreducible
county-year heterogeneity in the larger 2000-2025 dataset that no
state-level static covariate can absorb.
