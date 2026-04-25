# Smoke test: 1 chain, 100 iterations (50 warmup).
# Goal: verify data loads, Stan model compiles, and sampler runs without errors.
# Not for inference — convergence is not expected at this scale.

library(readr)
library(rstan)
library(dplyr)

# ── Source the data-prep logic from stan_prog_2025.R ─────────────────────────
# We re-run the prep inline rather than source() to avoid triggering the full fit.

evict <- as.data.frame(read_csv("eviction_filings_input_extended.csv", guess_max=21474835))
evict$f_cdr <- as.numeric(evict$f_cdr)
evict$cnty  <- paste0(evict$county, "_", evict$state)
evict$ln_col <- paste0(evict$collid, "_", evict$state)

regions <- as.data.frame(read_csv("state-regions.csv"))
evict$state_region   <- regions$Region[match(tolower(evict$state),   tolower(regions$Name))]
evict$state_division <- regions$Division[match(tolower(evict$state), tolower(regions$Name))]

sub <- unique(evict$cnty)
evict_sub <- evict[evict$cnty %in% sub, ]

evict_sub$state2 <- evict_sub$state
evict_sub$state2[evict_sub$state == "North Carolina"] <- "North Carolina 2005-2018"
evict_sub$state2[evict_sub$state == "North Carolina" & evict_sub$year < 2005] <- "North Carolina 2000-2004"
evict_sub$state2[evict_sub$state == "Georgia"] <- "Georgia 2007-2018"
evict_sub$state2[evict_sub$state == "Georgia" & evict_sub$year < 2007] <- "Georgia 2000-2006"

evict_sub$cnty_id   <- as.integer(as.factor(evict_sub$cnty))
evict_sub$state_id  <- as.integer(as.factor(evict_sub$state2))
evict_sub$ln_col_id <- as.integer(as.factor(evict_sub$ln_col))

n_cnty   <- max(evict_sub$cnty_id)
n_state  <- max(evict_sub$state_id)
n_ln_col <- max(evict_sub$ln_col_id)

dat <- evict_sub[c("f_ln", "f_cdr", "f_scd", "re_co", "ihh_den", "per_blk",
                   "cnty_id", "state_id", "ln_col_id", "state_region", "state_division",
                   "scd_lt", "cdr_lt", "unemp_rate")]
dat$f_cdr[!is.na(evict_sub$cdr_suspect) & evict_sub$cdr_suspect == 1] <- NA
dat$f_scd[!is.na(evict_sub$scd_suspect) & evict_sub$scd_suspect == 1] <- NA
dat$y_a      <- dat$f_scd
dat$land_ten <- dat$scd_lt
dat$land_ten[is.na(dat$y_a)] <- dat$cdr_lt[is.na(dat$y_a)]
dat$y_a[is.na(dat$y_a)]      <- dat$f_cdr[is.na(dat$y_a)]
dat$land_ten[is.na(dat$y_a)] <- 0
dat$land_ten[is.na(dat$land_ten)] <- 0
dat$unemp_rate[is.na(dat$unemp_rate)] <- median(dat$unemp_rate, na.rm=TRUE)

not_miss_y_a         <- which(!is.na(dat$y_a))
dat$is_ln_0          <- dat$f_ln == 0 & !is.na(dat$f_ln)
dat$f_ln[dat$is_ln_0] <- NA
dat$auto             <- ifelse(is.na(evict_sub$pauto), 0, evict_sub$pauto > 50)
only_y_ln            <- which(!is.na(dat$f_ln) & is.na(dat$y_a))
not_miss_y_ln_y_a    <- which(!is.na(dat$f_ln) & !is.na(dat$y_a))

dat$y_miss_ind <- !is.na(dat$y_a)
n_miss <- sum(is.na(dat$y_a))
dat$y_miss_ind[is.na(dat$y_a)] <- 1:n_miss

dat$year_ind <- as.numeric(as.factor(evict_sub$year))
nyears       <- max(dat$year_ind)
year_mat     <- model.matrix(~ factor(dat$year_ind) - 1)

dat$pcds0 <- as.numeric(evict_sub$pcds == 0 & !is.na(evict_sub$pcds))
dat$pbns0 <- as.numeric(evict_sub$pbns == 0 & !is.na(evict_sub$pbns))

dat$per_blk[is.na(dat$per_blk)] <- 0
dat[is.na(dat)] <- Inf

ccov <- data.frame(
  hh      = log(pmax(1500, dat$re_co) + 10),
  hhlow   = pmax(log(pmax(1500, dat$re_co) + 10) - 10.0, 0.0),
  hhden   = log(dat$ihh_den + 1),
  njury   = log(pmax(0, evict_sub$njurevict) + 1),
  pblk    = log(pmax(0, evict_sub$per_blk) + 1),
  pblk40  = evict_sub$per_blk > 40,
  inc     = log(pmin(pmax(evict_sub$med_inc, 20000), 75000)),
  rent    = log(evict_sub$med_rent + 1),
  rent1300 = evict_sub$med_rent > 1300,
  unemp   = log(dat$unemp_rate + 1)
)
for (i in 1:length(ccov)) {
  ccov[[i]][!is.finite(ccov[[i]])] <- mean(ccov[[i]][is.finite(ccov[[i]])], na.rm=TRUE)
  ccov[[i]] <- (ccov[[i]] - mean(ccov[[i]])) / sd(ccov[[i]])
}
ccov <- as.matrix(ccov)

n <- nrow(dat)
year_id    <- dat$year_ind
sort_order <- order(dat$state_id, year_id)
sorted_row_idx <- sort_order
sorted_s   <- dat$state_id[sorted_row_idx]
sorted_yr  <- year_id[sorted_row_idx]

state_year_count <- matrix(0L, nrow=n_state, ncol=nyears)
state_year_start <- matrix(0L, nrow=n_state, ncol=nyears)
run_tbl <- rle(sorted_s * 1000L + sorted_yr)
pos <- 1L
for (k in seq_along(run_tbl$lengths)) {
  s  <- run_tbl$values[k] %/% 1000L
  yr <- run_tbl$values[k] %% 1000L
  state_year_start[s, yr] <- pos
  state_year_count[s, yr] <- run_tbl$lengths[k]
  pos <- pos + run_tbl$lengths[k]
}

state_totals_file <- "state_totals.csv"
if (file.exists(state_totals_file)) {
  st_tot <- as.data.frame(read_csv(state_totals_file))
  year_levels <- sort(unique(evict_sub$year))
  state2_levels <- levels(as.factor(evict_sub$state2))
  state_year_to_state2 <- unique(evict_sub[, c("state", "year", "state2")])
  st_tot$sid <- mapply(function(sname, yr) {
    s2 <- state_year_to_state2$state2[state_year_to_state2$state == sname &
                                       state_year_to_state2$year == yr]
    if (length(s2) == 0) return(NA_integer_)
    match(s2[1], state2_levels)
  }, st_tot$state_name, st_tot$year)
  st_tot$yid <- match(st_tot$year, year_levels)
  st_tot <- st_tot[!is.na(st_tot$sid) & !is.na(st_tot$yid), ]
  n_state_obs        <- nrow(st_tot)
  state_obs_state_id <- st_tot$sid
  state_obs_year_id  <- st_tot$yid
  y_state            <- st_tot$y_state
} else {
  n_state_obs        <- 0L
  state_obs_state_id <- integer(0)
  state_obs_year_id  <- integer(0)
  y_state            <- numeric(0)
}

b          <- 10
poly_degree <- 1

data <- list(
  y_a               = dat$y_a,
  y_ln              = dat$f_ln,
  cnty_id           = dat$cnty_id,
  state_id          = dat$state_id,
  ln_col_id         = dat$ln_col_id,
  auto_ln           = dat$auto,
  k                 = ncol(ccov),
  ccov              = ccov,
  int_var_1         = ccov[,3],
  int_var_2         = ccov[,8],
  int_var_3         = ccov[,10],
  land_ten          = dat$land_ten,
  hh                = poly(log(pmax(1500, dat$re_co) + b), poly_degree, raw=TRUE),
  hh_den            = poly(log(dat$ihh_den + 1),            poly_degree, raw=TRUE),
  per_blk           = poly(log(dat$per_blk + 1),            poly_degree, raw=TRUE),
  y_miss_ind        = dat$y_miss_ind,
  not_miss_y_a      = not_miss_y_a,
  only_y_ln         = only_y_ln,
  not_miss_y_ln_y_a = not_miss_y_ln_y_a,
  year_mat          = year_mat,
  state_region      = dat$state_region,
  state_division    = dat$state_division,
  poly_degree       = poly_degree,
  n                 = n,
  n_cnty            = n_cnty,
  n_state           = n_state,
  n_state_region    = 4,
  n_ln_col          = n_ln_col,
  n_miss            = n_miss,
  n_year_var        = ncol(year_mat),
  n_not_miss_y_ln_y_a = length(not_miss_y_ln_y_a),
  n_only_y_ln       = length(only_y_ln),
  pcds0             = dat$pcds0,
  pbns0             = dat$pbns0,
  nups              = as.numeric(evict_sub$nups <= 10 & !is.na(evict_sub$nups)),
  sorted_row_idx    = sorted_row_idx,
  n_state_obs       = n_state_obs,
  state_obs_state_id = state_obs_state_id,
  state_obs_year_id  = state_obs_year_id,
  y_state           = y_state,
  state_year_start  = state_year_start,
  state_year_count  = state_year_count
)

cat("Data assembled. Dimensions:\n")
cat("  n =", n, "  n_cnty =", n_cnty, "  n_state =", n_state,
    "  nyears =", nyears, "  n_ln_col =", n_ln_col, "\n")
cat("  not_miss_y_a:", length(not_miss_y_a),
    "  not_miss_y_ln_y_a:", length(not_miss_y_ln_y_a),
    "  only_y_ln:", length(only_y_ln), "\n")
cat("  n_state_obs:", n_state_obs, "\n")

# ── Smoke run: 1 chain, 100 iterations ───────────────────────────────────────
cat("\nStarting smoke run (1 chain, 100 iterations)...\n")
fit_smoke <- stan(
  file    = "model_comb_2025.stan",
  data    = data,
  chains  = 1,
  iter    = 100,
  warmup  = 50,
  thin    = 1,
  cores   = 1,
  verbose = TRUE
)

cat("\n--- Smoke test summary (first 10 params) ---\n")
print(summary(fit_smoke, pars=c("sigma","tau_beta_state","tau_beta_county",
                                 "tau_beta_year","alpha_0","sigma_state"))$summary)
cat("\nSmoke test complete. Check for divergences and unexpected NaN/Inf above.\n")
