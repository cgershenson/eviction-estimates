# Catch-up post-fit summaries for v12.
# stan_prog_v12.R crashed at the write_csv(blt, ...) call (matrix vs data.frame
# bug inherited from v1) before generating the per-state alpha summaries,
# beta_state, beta_county, beta_year, beta_division, sigma_state, etc.
#
# This script loads the saved fit and writes the missing files. Uses
# write.csv (base R) which handles matrices, instead of readr's write_csv.

library(readr)
library(rstan)

# Recreate evict_sub for the rownames (state2, cnty)
evict <- as.data.frame(read_csv("eviction_filings_input_extended.csv", guess_max=21474835))
evict$cnty <- paste0(evict$county, "_", evict$state)
sub <- unique(evict$cnty)
evict_sub <- evict[evict$cnty %in% sub, ]
evict_sub$state2 <- evict_sub$state
evict_sub$state2[evict_sub$state == "North Carolina"] <- "North Carolina 2005-2018"
evict_sub$state2[evict_sub$state == "North Carolina" & evict_sub$year < 2005] <- "North Carolina 2000-2004"
evict_sub$state2[evict_sub$state == "Georgia"] <- "Georgia 2007-2018"
evict_sub$state2[evict_sub$state == "Georgia" & evict_sub$year < 2007] <- "Georgia 2000-2006"

cat("Loading model_comb_v12.RData (~9.1 GB)...\n")
load("model_comb_v12.RData")
cat("Loaded.\n")

dir <- "results_v12/"
`%s%` <- function(x, y) paste0(x, y)

# ── Land tenure + alpha_land_ten ─────────────────────────────────────────────
blt <- summary(fit, c("beta_land_ten", "alpha_land_ten"))$summary
write.csv(blt, dir %s% "evict_blt_5.csv")

# ── Region (beta_division) ───────────────────────────────────────────────────
bregion <- summary(fit, c("beta_division"))$summary
write.csv(bregion, dir %s% "evict_bregion_5.csv")

# ── State effects ────────────────────────────────────────────────────────────
bstate <- summary(fit, c("beta_state"))$summary
rownames(bstate) <- levels(as.factor(evict_sub$state2))
write.csv(bstate, dir %s% "evict_bstate.csv")

# ── County effects ───────────────────────────────────────────────────────────
bcounty <- summary(fit, c("beta_county"))$summary
rownames(bcounty) <- levels(as.factor(evict_sub$cnty))
write.csv(bcounty, dir %s% "evict_bcounty.csv")

# ── Year effects ─────────────────────────────────────────────────────────────
byear <- summary(fit, c("beta_year"))$summary
write.csv(byear, dir %s% "evict_byear.csv")

# ── Mu/tau alpha block ───────────────────────────────────────────────────────
bresult <- summary(fit, c(
  "alpha_land_ten",
  "mu_alpha_pcds0", "tau_alpha_pcds0",
  "mu_alpha_pbns0", "tau_alpha_pbns0",
  "mu_alpha_pcds0_pbns0", "tau_alpha_pcds0_pbns0",
  "mu_alpha_auto_ln", "tau_alpha_auto_ln",
  "mu_alpha_nups", "tau_alpha_nups",
  "tau_alpha_state",
  "alpha_0",
  "tau_alpha_ln_col"
))$summary
write.csv(bresult, dir %s% "evict_mu_tau_alpha.csv")

# ── Per-state alpha summaries ────────────────────────────────────────────────
state_levels <- levels(as.factor(evict_sub$state2))
for (param in c("alpha_state", "alpha_auto_ln", "alpha_pbns0",
                "alpha_pcds0", "alpha_pcds0_pbns0", "alpha_nups")) {
  out <- summary(fit, param)$summary
  rownames(out) <- state_levels
  write.csv(out, dir %s% sprintf("evict_%s_state.csv", param))
}

# ── log_sigma_sq mu/tau block ────────────────────────────────────────────────
bresult <- summary(fit, c(
  "mu_sigma_sq_ln", "mu_sigma_sq_auto_ln", "tau_sigma_sq_auto_ln",
  "mu_sigma_sq_pbns0", "tau_sigma_sq_pbns0",
  "mu_sigma_sq_pcds0", "tau_sigma_sq_pcds0",
  "mu_sigma_sq_pcds0_pbns0", "tau_sigma_sq_pcds0_pbns0"
))$summary
write.csv(bresult, dir %s% "evict_mu_tau_log_sigma_sq.csv")

# ── sigma_state ──────────────────────────────────────────────────────────────
bsigma_state <- summary(fit, "sigma_state")$summary
write.csv(bsigma_state, dir %s% "evict_sigma_state.csv")

# ── delta_county_post2023 (v10+) ─────────────────────────────────────────────
bdelta <- summary(fit, "delta_county_post2023")$summary
rownames(bdelta) <- levels(as.factor(evict_sub$cnty))
write.csv(bdelta, dir %s% "evict_delta_county_post2023.csv")

cat("\nDone. Files written to ", dir, "\n", sep="")
