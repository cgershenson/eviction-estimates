// Author: Ian E. Fellows
// v7: y_a = f_cdr (administrative totals); y_scrape = f_scd || f_ln (record-level scrapes).
//     - Clean f_cdr rows (undercount=0 AND overcount=0): contribute the y_a
//       likelihood log(y_a + 10) ~ normal(lambda_a_lp, sigma) so the linear
//       predictor parameters are identified.
//     - undercount/overcount/missing rows: no y_a observation; identified via
//       scrape data and the state-total soft-sum constraint.
//     There is a single lambda_a (= lambda_a_lp). v3-v5's lambda_a_eff splice
//     stays removed: the model does not pin observed-f_cdr rows to log(y_a+10).
//     For reporting, overwrite clean rows with their observed values in
//     post-processing.
//
//     v7 changes from v6:
//       Restored the state-total soft-sum constraint that v5 removed. v5/v6
//       triage showed that without the constraint the hierarchical scale
//       parameters (tau_alpha_*, tau_beta_int_*, tau_beta_year) funnel — chains
//       got stuck in disjoint regions with split-Rhat 2-26. v1 (which had
//       this constraint) had Rhat ≤ 1.01 on the same parameters. The constraint
//       was load-bearing for HMC geometry in addition to whatever statistical
//       role it plays. The constraint here uses lambda_a_lp (no splice), so
//       clean f_cdr rows contribute via their modeled value with sigma noise,
//       not via a deterministic pin. Same as v4 minus the splice.
//
//     v6 changes from v5 (kept):
//       Removed lambda_a_eff splice. y_pred_sim reflects the linear
//       predictor + scrape signal for clean rows too (with sigma noise).
//
//     v4 changes from v3 (kept):
//       Removed normal_lccdf/lcdf bound likelihoods (caused 1,159 divergences).
data{
  int<lower=0> n;
  int<lower=0> k;
  int<lower=0> n_cnty;
  int<lower=0> n_state;
  int<lower=0> n_scrape_col;
  int<lower=0> n_miss;            // v3: kept in data block but unused (back-compat)
  int<lower=0> n_year_var;
  int<lower=0> n_state_region;
  int<lower=0> n_not_miss_y_scrape_y_a;
  int<lower=0> n_only_y_scrape;
  int poly_degree;
  vector<lower=0>[n] y_a;
  vector<lower=0>[n] y_scrape;
  row_vector[poly_degree] hh[n];
  row_vector[poly_degree] hh_den[n];
  row_vector[poly_degree] per_blk[n];

  vector[n] auto_scrape;

  int state_id[n];
  int cnty_id[n];
  int scrape_col_id[n];
  int y_miss_ind[n];              // v3: kept in data block but unused (back-compat)
  int state_region[n];
  int state_division[n];
  int only_y_scrape[n_only_y_scrape];
  int not_miss_y_scrape_y_a[n_not_miss_y_scrape_y_a];
  int not_miss_y_a[n - n_miss];   // v3: unused (replaced by clean_idx/under_idx/over_idx)
  vector[n] land_ten;
  matrix[n, k] ccov;
  matrix[n, n_year_var] year_mat;

  vector[n] pcds0;
  vector[n] pbns0;
  vector[n] nups;

  vector[n] int_var_1;
  vector[n] int_var_2;
  vector[n] int_var_3;

  // v7: state-level total constraint restored (was removed in v5).
  // sorted_row_idx maps the model-row index space to a state-then-year sort,
  // so the constraint loop can sum exp(lambda_a_lp) across the counties of
  // each (state, year) using a contiguous index range.
  int sorted_row_idx[n];
  int<lower=0> n_state_obs;
  int<lower=1,upper=n_state> state_obs_state_id[n_state_obs];
  int<lower=1,upper=n_year_var> state_obs_year_id[n_state_obs];
  real<lower=0> y_state[n_state_obs];
  int state_year_start[n_state, n_year_var];
  int state_year_count[n_state, n_year_var];

  // v6: only "clean" f_cdr rows contribute the y_a likelihood that identifies
  // the linear predictor. Undercount/overcount/missing rows have no y_a
  // observation in the model.
  int<lower=0> n_clean;
  int<lower=1,upper=n> clean_idx[n_clean];
}
transformed data{
  // v6: precompute log(y_a + 10) only for clean rows. Default 0 elsewhere;
  // never read for non-clean rows. Used by the y_a likelihood loop below.
  vector[n] log_y_a_obs;
  for (i in 1:n) log_y_a_obs[i] = 0;
  for (kk in 1:n_clean) log_y_a_obs[clean_idx[kk]] = log(y_a[clean_idx[kk]] + 10);
}
parameters{
  vector[4] beta_division;
  vector[n_state] beta_state;
  vector[n_cnty] beta_county;
  vector[n_year_var] beta_year;

  real beta_land_ten;
  real<lower=0.0> sigma;

  vector[n_state] alpha_state;
  vector[n_scrape_col] alpha_scrape_col;
  vector[n_state] alpha_auto_scrape;
  real mu_alpha_auto_scrape;
  real<lower=0> tau_alpha_auto_scrape;

  vector[n_state] log_sigma_sq_auto_scrape;
  real mu_sigma_sq_auto_scrape;
  real<lower=0.0> tau_sigma_sq_auto_scrape;

  vector[n_state] log_sigma_sq_pbns0;
  real mu_sigma_sq_pbns0;
  real<lower=0.0> tau_sigma_sq_pbns0;

  vector[n_state] log_sigma_sq_pcds0;
  real mu_sigma_sq_pcds0;
  real<lower=0.0> tau_sigma_sq_pcds0;

  vector[n_state] log_sigma_sq_pcds0_pbns0;
  real mu_sigma_sq_pcds0_pbns0;
  real<lower=0.0> tau_sigma_sq_pcds0_pbns0;

  vector[n_state] alpha_nups;
  real mu_alpha_nups;
  real<lower=0> tau_alpha_nups;

  vector[n_state] alpha_pbns0;
  real mu_alpha_pbns0;
  real<lower=0> tau_alpha_pbns0;

  vector[n_state] alpha_pcds0;
  real mu_alpha_pcds0;
  real<lower=0> tau_alpha_pcds0;

  vector[n_state] alpha_pcds0_pbns0;
  real mu_alpha_pcds0_pbns0;
  real<lower=0> tau_alpha_pcds0_pbns0;

  real alpha_0;

  real<lower=0> tau_beta_state;
  real<lower=0> tau_beta_county;
  real<lower=0> tau_beta_year;

  real<lower=1.0> nu_beta_county;

  real<lower=0> tau_alpha_state;
  real<lower=0> tau_alpha_scrape_col;
  real mu_sigma_sq_scrape;
  real alpha_land_ten;
  vector[k] beta;

  vector[n_state] beta_int_1;
  vector[n_state] beta_int_2;
  vector[n_state] beta_int_3;
  real<lower=0> tau_beta_int_1;
  real<lower=0> tau_beta_int_2;
  real<lower=0> tau_beta_int_3;

  // v7: state-total constraint noise scale (restored from v4).
  real<lower=0> sigma_state;
}
transformed parameters{
  vector[n] lambda_a_lp;     // v6: single linear-predictor lambda (no splice)
  vector[n] lambda_b;
  vector[n] sigma_scrape;
  lambda_a_lp =
      beta_county[cnty_id] +
      beta_state[state_id] +
      beta_division[state_region] +
      year_mat * beta_year +
      (beta_land_ten * land_ten) +
      ccov * beta +
      beta_int_1[state_id] .* int_var_1 +
      beta_int_2[state_id] .* int_var_2 +
      beta_int_3[state_id] .* int_var_3;

  lambda_b = alpha_0 +
            alpha_scrape_col[scrape_col_id] +
            alpha_state[state_id] +
            (alpha_nups[state_id] .* nups) +
            (alpha_pbns0[state_id] .* pbns0) +
            (alpha_pcds0[state_id] .* pcds0) +
            (alpha_pcds0_pbns0[state_id] .* pcds0 .* pbns0) +
            (alpha_auto_scrape[state_id] .* auto_scrape) -
            alpha_land_ten * land_ten;

  sigma_scrape = sqrt(exp(
      mu_sigma_sq_scrape +
      log_sigma_sq_auto_scrape[state_id] .* auto_scrape +
      (log_sigma_sq_pbns0[state_id] .* pbns0) +
      (log_sigma_sq_pcds0[state_id] .* pcds0)+
      (log_sigma_sq_pcds0_pbns0[state_id] .* pcds0 .* pbns0)
  ));
}
model{
  beta_land_ten ~ normal(0.0, 10.0);
  beta_division ~ normal(0.0, 10.0);
  beta_state ~ normal(0.0, tau_beta_state);
  beta_county ~ student_t(nu_beta_county, 0.0, tau_beta_county);
  beta_year ~ normal(0.0, tau_beta_year);

  beta ~ normal(0.0, 10.0);

  beta_int_1 ~ student_t(1.0, 0.0, tau_beta_int_1);
  beta_int_2 ~ student_t(1.0, 0.0, tau_beta_int_2);
  beta_int_3 ~ student_t(1.0, 0.0, tau_beta_int_3);
  tau_beta_int_1 ~ cauchy(0.0, 5.0);
  tau_beta_int_2 ~ cauchy(0.0, 5.0);
  tau_beta_int_3 ~ cauchy(0.0, 5.0);

  sigma ~ cauchy(0.0, 5.0);

  tau_beta_state ~ cauchy(0.0, 5.0);
  tau_beta_county ~ cauchy(0.0, 5.0);
  tau_beta_year ~ cauchy(0.0, 5.0);

  nu_beta_county ~ normal(1.0, 5.0);

  mu_sigma_sq_scrape ~ normal(0.0, 10.0);

  log_sigma_sq_auto_scrape ~ normal(mu_sigma_sq_auto_scrape, tau_sigma_sq_auto_scrape);
  mu_sigma_sq_auto_scrape ~ normal(0.0, 10.0);
  tau_sigma_sq_auto_scrape ~  cauchy(0.0, 5.0);

  log_sigma_sq_pbns0 ~ normal(mu_sigma_sq_pbns0, tau_sigma_sq_pbns0);
  mu_sigma_sq_pbns0~ normal(0.0, 10.0);
  tau_sigma_sq_pbns0 ~  cauchy(0.0, 5.0);

  log_sigma_sq_pcds0 ~ normal(mu_sigma_sq_pcds0, tau_sigma_sq_pcds0);
  mu_sigma_sq_pcds0~ normal(0.0, 10.0);
  tau_sigma_sq_pcds0 ~  cauchy(0.0, 5.0);

  log_sigma_sq_pcds0_pbns0 ~ normal(mu_sigma_sq_pcds0_pbns0, tau_sigma_sq_pcds0_pbns0);
  mu_sigma_sq_pcds0_pbns0~ normal(0.0, 10.0);
  tau_sigma_sq_pcds0_pbns0 ~  cauchy(0.0, 5.0);

  alpha_state ~ normal(0.0, tau_alpha_state);
  tau_alpha_state ~ cauchy(0.0, 5.0);

  alpha_nups ~ normal(mu_alpha_nups, tau_alpha_nups);
  mu_alpha_nups ~ normal(0.0, 10.0);
  tau_alpha_nups ~ cauchy(0.0, 5.0);

  alpha_auto_scrape ~ normal(mu_alpha_auto_scrape, tau_alpha_auto_scrape);
  mu_alpha_auto_scrape ~ normal(0.0, 10.0);
  tau_alpha_auto_scrape ~ cauchy(0.0, 5.0);

  alpha_pbns0 ~ normal(mu_alpha_pbns0, tau_alpha_pbns0);
  mu_alpha_pbns0 ~ normal(0.0, 10.0);
  tau_alpha_pbns0 ~ cauchy(0.0, 5.0);

  alpha_pcds0 ~ normal(mu_alpha_pcds0, tau_alpha_pcds0);
  mu_alpha_pcds0 ~ normal(0.0, 10.0);
  tau_alpha_pcds0 ~ cauchy(0.0, 5.0);

  alpha_pcds0_pbns0 ~ normal(mu_alpha_pcds0_pbns0, tau_alpha_pcds0_pbns0);
  mu_alpha_pcds0_pbns0 ~ normal(0.0, 10.0);
  tau_alpha_pcds0_pbns0 ~ cauchy(0.0, 5.0);

  alpha_scrape_col ~ normal(0.0, tau_alpha_scrape_col);
  tau_alpha_scrape_col ~ cauchy(0.0, 5.0);

  // v6: y_a likelihood applies only to clean rows (linear-predictor identification).
  for (kk in 1:n_clean) {
    int i = clean_idx[kk];
    log_y_a_obs[i] ~ normal(lambda_a_lp[i], sigma);
  }

  log(y_scrape[not_miss_y_scrape_y_a] + 10) ~  normal(lambda_b[not_miss_y_scrape_y_a] + log(y_a[not_miss_y_scrape_y_a] + 10),
      sigma_scrape[not_miss_y_scrape_y_a]);
  log(y_scrape[only_y_scrape] + 10) ~  normal(lambda_b[only_y_scrape] + lambda_a_lp[only_y_scrape],
    sqrt(sigma_scrape[only_y_scrape] .* sigma_scrape[only_y_scrape] + sigma * sigma));

  // v7: state-level soft-sum constraint restored. Uses lambda_a_lp (no splice
  // — clean rows contribute via their modeled value with sigma noise, not a
  // deterministic pin).
  sigma_state ~ cauchy(0.0, 5000.0);
  if (n_state_obs > 0) {
    for (kk in 1:n_state_obs) {
      int s = state_obs_state_id[kk];
      int yr = state_obs_year_id[kk];
      int start = state_year_start[s, yr];
      int cnt   = state_year_count[s, yr];
      real state_pred = 0;
      for (j in start:(start + cnt - 1)) {
        state_pred += exp(lambda_a_lp[sorted_row_idx[j]]) - 10;
      }
      y_state[kk] ~ normal(state_pred, sigma_state);
    }
  }
}
generated quantities{
  vector[n] y_pred_sim;
  for(m in 1:1){
    vector[n] b_county;
    vector[n] log_y_pred_mean;
    vector[n] log_y_pred_var;
    vector[n] scrape_var;
    scrape_var = (sigma_scrape + .0000001) .* (sigma_scrape + .0000001);
    // v7: use lambda_a_lp throughout (no splice). Clean rows have posterior
    // spread from sigma noise; overwrite them with the observed y_a in
    // post-processing for final reports.
    log_y_pred_mean = lambda_a_lp + (log(y_scrape + 10) - lambda_b - lambda_a_lp) * sigma * sigma ./ (sigma * sigma + scrape_var);
    log_y_pred_var = (sigma * sigma * scrape_var) ./ (sigma * sigma + scrape_var);
    for(i in 1:n)
      if(y_scrape[i] != positive_infinity())
        y_pred_sim[i] = normal_rng(log_y_pred_mean[i], sqrt(log_y_pred_var[i]));
      else
        y_pred_sim[i] = normal_rng(lambda_a_lp[i], sigma);
  }
}
