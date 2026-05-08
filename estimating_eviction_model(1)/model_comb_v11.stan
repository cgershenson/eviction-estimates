// Author: Ian E. Fellows
// v11 = v10 + time-varying economic covariates + per_hsp covariate.
// No structural changes to the Stan code — k goes from 10 to 11 (R-side
// adds per_hsp to ccov), and the input data has med_inc, med_rent,
// unemp_rate that now vary by year instead of being static per-county.
// All Stan-side parameters and priors are unchanged from v10.
//
// What changed in the input (R-side):
//   med_inc, med_rent: now from acs_covariates_county_year.csv (per-vintage
//     ACS 5-year, with linear interpolation 2001-2008 and Census 2000 SF3
//     anchor). Previously a single static ACS snapshot per county.
//   unemp_rate:        now from bls_unemployment_county_year.csv (BLS
//     county-year LAUS rate). Previously a single static ACS value.
//   per_hsp:           NEW covariate, % Hispanic from ACS B03003_003E /
//     B03003_001E by vintage.
//
// v11 inherits v10's: post-2023 county shift, full COVID exclusion,
// state-total constraint, no lambda_a_eff splice.
data{
  int<lower=0> n;
  int<lower=0> k;
  int<lower=0> n_cnty;
  int<lower=0> n_state;
  int<lower=0> n_ln_col;
  int<lower=0> n_miss;
  int<lower=0> n_year_var;
  int<lower=0> n_state_region;
  int<lower=0> n_not_miss_y_ln_y_a;
  int<lower=0> n_only_y_ln;
  int poly_degree;
  vector<lower=0>[n] y_a;
  vector<lower=0>[n] y_ln;
  row_vector[poly_degree] hh[n];
  row_vector[poly_degree] hh_den[n];
  row_vector[poly_degree] per_blk[n];
  
  vector[n] auto_ln;
  
  int state_id[n];
  int cnty_id[n];
  int ln_col_id[n];
  int y_miss_ind[n];
  int state_region[n];
  int state_division[n];
  int only_y_ln[n_only_y_ln];
  int not_miss_y_ln_y_a[n_not_miss_y_ln_y_a];
  int not_miss_y_a[n - n_miss];
  vector[n] land_ten;
  matrix[n, k] ccov;
  matrix[n, n_year_var] year_mat;
  
  vector[n] pcds0;
  vector[n] pbns0;
  vector[n] nups;
  
  vector[n] int_var_1;
  vector[n] int_var_2;
  vector[n] int_var_3;

  // State-level total constraint (new in 2025 model)
  // sorted_row_idx is a permutation of 1:n sorted by (state_id, year_id).
  // state_year_start/count index into sorted_row_idx, not into the original data array.
  int sorted_row_idx[n];                                  // permutation: sorted_row_idx[pos] = original row index
  int<lower=0> n_state_obs;                               // number of (state,year) pairs with observed totals
  int<lower=1,upper=n_state> state_obs_state_id[n_state_obs];   // which state
  int<lower=1,upper=n_year_var> state_obs_year_id[n_state_obs]; // which year index
  real<lower=0> y_state[n_state_obs];                    // observed state filing total
  int state_year_start[n_state, n_year_var];             // first position (1-based) in sorted_row_idx for this (state,year); 0 if no rows
  int state_year_count[n_state, n_year_var];             // number of rows for this (state,year)

  // v10: era indicator for county-level post-2023 shift.
  // post2023_ind=1 for 2023+. Pre-2023 = 0.
  vector[n] post2023_ind;

  //real b;
}
transformed data{
  //vector<lower=0>[n] ly_a;
  //ly_a = log(y_a + 10.0);
}
parameters{
  vector[4] beta_division;
  vector[n_state] beta_state;
  vector[n_cnty] beta_county;
  vector[n_year_var] beta_year;
  
  real beta_land_ten;
  real<lower=0.0> sigma;
  
  vector[n_state] alpha_state;
  vector[n_ln_col] alpha_ln_col;
  vector[n_state] alpha_auto_ln;
  real mu_alpha_auto_ln;
  real<lower=0> tau_alpha_auto_ln;
  
  vector[n_state] log_sigma_sq_auto_ln;
  real mu_sigma_sq_auto_ln;
  real<lower=0.0> tau_sigma_sq_auto_ln;
  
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
  real<lower=0> tau_alpha_ln_col;
  real mu_sigma_sq_ln;
  real alpha_land_ten;
  vector[k] beta;
  
  vector[n_state] beta_int_1;
  vector[n_state] beta_int_2;
  vector[n_state] beta_int_3;
  real<lower=0> tau_beta_int_1;
  real<lower=0> tau_beta_int_2;
  real<lower=0> tau_beta_int_3;

  real<lower=0> sigma_state; // SD for state-total likelihood (count scale)

  // v10: county-level post-2023 shift. Pre-2023 has none (baseline).
  // Tests permanent post-COVID shifts (e.g. Philadelphia/NYC tenant policies).
  vector[n_cnty] delta_county_post2023;
  real<lower=0> tau_delta_county_post2023;
}
transformed parameters{
  vector[n] lambda_a;
  vector[n] lambda_b;
  vector[n] sigma_ln;
  lambda_a =
      beta_county[cnty_id] +
      beta_state[state_id] +
      beta_division[state_region] +
      year_mat * beta_year +
      (beta_land_ten * land_ten) +
      ccov * beta +
      beta_int_1[state_id] .* int_var_1 +
      beta_int_2[state_id] .* int_var_2 +
      beta_int_3[state_id] .* int_var_3 +
      delta_county_post2023[cnty_id] .* post2023_ind;
  lambda_b = alpha_0 + 
            alpha_ln_col[ln_col_id] + 
            alpha_state[state_id] + 
            (alpha_nups[state_id] .* nups) +
            (alpha_pbns0[state_id] .* pbns0) +
            (alpha_pcds0[state_id] .* pcds0) +
            (alpha_pcds0_pbns0[state_id] .* pcds0 .* pbns0) +
            (alpha_auto_ln[state_id] .* auto_ln) - 
            alpha_land_ten * land_ten;
  
  sigma_ln = sqrt(exp( 
      mu_sigma_sq_ln + 
      log_sigma_sq_auto_ln[state_id] .* auto_ln +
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
  
  mu_sigma_sq_ln ~ normal(0.0, 10.0);
  
  log_sigma_sq_auto_ln ~ normal(mu_sigma_sq_auto_ln, tau_sigma_sq_auto_ln);
  mu_sigma_sq_auto_ln ~ normal(0.0, 10.0);
  tau_sigma_sq_auto_ln ~  cauchy(0.0, 5.0);
  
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
  
  alpha_auto_ln ~ normal(mu_alpha_auto_ln, tau_alpha_auto_ln);
  mu_alpha_auto_ln ~ normal(0.0, 10.0);
  tau_alpha_auto_ln ~ cauchy(0.0, 5.0);
  
  alpha_pbns0 ~ normal(mu_alpha_pbns0, tau_alpha_pbns0);
  mu_alpha_pbns0 ~ normal(0.0, 10.0);
  tau_alpha_pbns0 ~ cauchy(0.0, 5.0);
  
  alpha_pcds0 ~ normal(mu_alpha_pcds0, tau_alpha_pcds0);
  mu_alpha_pcds0 ~ normal(0.0, 10.0);
  tau_alpha_pcds0 ~ cauchy(0.0, 5.0);
  
  alpha_pcds0_pbns0 ~ normal(mu_alpha_pcds0_pbns0, tau_alpha_pcds0_pbns0);
  mu_alpha_pcds0_pbns0 ~ normal(0.0, 10.0);
  tau_alpha_pcds0_pbns0 ~ cauchy(0.0, 5.0);
  
  alpha_ln_col ~ normal(0.0, tau_alpha_ln_col);
  tau_alpha_ln_col ~ cauchy(0.0, 5.0);

  // v10: county-level post-2023 shift. Centered prior; if convergence is bad,
  // could non-center, but keeping consistent with the rest of the model.
  delta_county_post2023 ~ normal(0.0, tau_delta_county_post2023);
  tau_delta_county_post2023 ~ cauchy(0.0, 5.0);

  log(y_a[not_miss_y_a] + 10) ~  normal(lambda_a[not_miss_y_a], sigma);
  log(y_ln[not_miss_y_ln_y_a] + 10) ~  normal(lambda_b[not_miss_y_ln_y_a] + log(y_a[not_miss_y_ln_y_a] + 10),
      sigma_ln[not_miss_y_ln_y_a]);
  log(y_ln[only_y_ln] + 10) ~  normal(lambda_b[only_y_ln] + lambda_a[only_y_ln],
    sqrt(sigma_ln[only_y_ln] .* sigma_ln[only_y_ln] + sigma * sigma));

  // State-level soft-sum constraint
  sigma_state ~ cauchy(0.0, 5000.0);
  if (n_state_obs > 0) {
    for (kk in 1:n_state_obs) {
      int s = state_obs_state_id[kk];
      int yr = state_obs_year_id[kk];
      int start = state_year_start[s, yr];
      int cnt   = state_year_count[s, yr];
      real state_pred = 0;
      for (j in start:(start + cnt - 1)) {
        state_pred += exp(lambda_a[sorted_row_idx[j]]) - 10;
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
    vector[n] ln_var;
    ln_var = (sigma_ln + .0000001) .* (sigma_ln + .0000001);
     log_y_pred_mean = lambda_a + (log(y_ln + 10) - lambda_b - lambda_a) * sigma * sigma ./ (sigma * sigma + ln_var);
    //log_y_pred_mean = lambda_a .* ln_var ./ (sigma * sigma + ln_var) + 
    //                  log(y_ln + 10) * sigma * sigma ./ (sigma * sigma + ln_var);
    log_y_pred_var = (sigma * sigma * ln_var) ./ (sigma * sigma + ln_var);
    for(i in 1:n)
      if(y_ln[i] != positive_infinity())
        y_pred_sim[i] = normal_rng(log_y_pred_mean[i], sqrt(log_y_pred_var[i]));
      else
        y_pred_sim[i] = normal_rng(lambda_a[i], sigma); 
  }
}
