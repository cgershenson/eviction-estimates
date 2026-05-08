# Author: Ian E. Fellows
# v7: y_a = f_cdr (administrative totals); y_scrape = f_scd || f_ln.
#     - Clean f_cdr rows: y_a likelihood identifies the linear predictor.
#     - undercount/overcount/missing rows: no y_a observation; identified via
#       scrape data and the state-total soft-sum constraint.
#     v7 = v6 + state-total constraint restored. v5/v6 triage showed that
#     without the constraint the hierarchical scale parameters funnel and
#     chains get stuck in disjoint regions (split-Rhat 2-26). v1 (which had
#     the constraint) had clean Rhat ≤ 1.01 throughout. The constraint is
#     load-bearing for HMC geometry. Here it uses lambda_a_lp (no splice), so
#     clean rows contribute via their modeled value with sigma noise.
#     v6 inherited (kept): lambda_a_eff splice removed; single lambda_a_lp.
#     v4 inherited (kept): no normal_lccdf/lcdf bound likelihoods.
library(readr)
library(ggplot2)
library(rstan)
library(dplyr)

evict <- as.data.frame(read_csv("eviction_filings_input_extended.csv", guess_max=21474835))
evict$f_cdr <- as.numeric(evict$f_cdr)
evict$cnty <- paste0(evict$county,"_", evict$state)

regions <- as.data.frame(read_csv("state-regions.csv"))
evict$state_region <- regions$Region[match(tolower(evict$state), tolower(regions$Name))]
evict$state_division <- regions$Division[match(tolower(evict$state), tolower(regions$Name))]

cnty_nms <- unique(evict$cnty)
sub <- cnty_nms
evict_sub <- evict[evict$cnty %in% sub,]

evict_sub$state2 <- evict_sub$state
evict_sub$state2[evict_sub$state == "North Carolina"] <- "North Carolina 2005-2018"
evict_sub$state2[evict_sub$state == "North Carolina" & evict_sub$year < 2005] <- "North Carolina 2000-2004"
evict_sub$state2[evict_sub$state == "Georgia"] <- "Georgia 2007-2018"
evict_sub$state2[evict_sub$state == "Georgia" & evict_sub$year < 2007] <- "Georgia 2000-2006"

evict_sub$cnty_id <- as.integer(as.factor(evict_sub$cnty))
evict_sub$state_id <- as.integer(as.factor(evict_sub$state2))

n_cnty <- max(evict_sub$cnty_id)
n_state <- max(evict_sub$state_id)

dat <- evict_sub[c("f_ln", "f_cdr", "f_scd", "re_co", "ihh_den", "per_blk",
                   "cnty_id", "state_id", "state_region","state_division", "cdr_lt", "unemp_rate")]

# v4: read undercount/overcount but treat both as missing (no usable y_a).
# This is a deliberate simplification from v3, which used one-sided bound
# likelihoods for these rows but suffered convergence problems.
dat$undercount <- ifelse(!is.na(evict_sub$undercount) & evict_sub$undercount == 1, 1L, 0L)
dat$overcount  <- ifelse(!is.na(evict_sub$overcount)  & evict_sub$overcount  == 1, 1L, 0L)

# scd_suspect handling unchanged from v2 (no signed-bound info for scd).
dat$f_scd[!is.na(evict_sub$scd_suspect) & evict_sub$scd_suspect == 1] <- NA

# v4: y_a = f_cdr only for CLEAN rows; NA for suspect (under/over) and missing.
# Suspect rows go to the same bucket as truly missing rows.
dat$y_a <- dat$f_cdr
dat$y_a[dat$undercount == 1 | dat$overcount == 1] <- NA
dat$land_ten <- dat$cdr_lt
dat$land_ten[is.na(dat$land_ten)] <- 0

# v2: y_scrape = f_scd (LSC/ETS/court scrapes) || f_ln (LexisNexis), in that priority
dat$y_scrape <- dat$f_scd
dat$y_scrape[is.na(dat$y_scrape)] <- dat$f_ln[is.na(dat$y_scrape)]

# Track which source supplies y_scrape for each row (determines collector ID and auto flag)
dat$scrape_is_f_scd <- !is.na(dat$f_scd)  # TRUE if y_scrape came from f_scd

# scrape_col_id: f_scd rows use per-state collector; f_ln rows use original LexisNexis collid
evict_sub$scrape_col <- ifelse(
  dat$scrape_is_f_scd,
  paste0("f_scd_", evict_sub$state),
  paste0(evict_sub$collid, "_", evict_sub$state)
)
evict_sub$scrape_col[!dat$scrape_is_f_scd & is.na(evict_sub$f_ln)] <- "none"
evict_sub$scrape_col_id <- as.integer(as.factor(evict_sub$scrape_col))
n_scrape_col <- max(evict_sub$scrape_col_id)

# auto_scrape: 0 for f_scd rows (no automation concept); pauto-based for LexisNexis rows
dat$auto_scrape <- ifelse(dat$scrape_is_f_scd, 0,
                          ifelse(is.na(evict_sub$pauto), 0, as.numeric(evict_sub$pauto > 50)))

dat$unemp_rate[is.na(dat$unemp_rate)] <- median(dat$unemp_rate, na.rm=TRUE)

# v4: only "clean" rows feed the y_a likelihood + lambda_a_eff pinning.
# Suspect rows (undercount/overcount) had their y_a set to NA above, so
# is.na(dat$y_a) covers all "no usable y_a" cases.
clean_mask <- !is.na(dat$y_a)
clean_idx  <- which(clean_mask)
n_clean    <- length(clean_idx)

# v2 back-compat: Stan still declares not_miss_y_a in the data block (now
# unused inside the model). Pass all clean rows so the declared length matches.
not_miss_y_a <- clean_idx

# Zero LexisNexis rows are treated as missing (scraping artifact, not a true zero)
dat$is_ln_0 <- dat$f_ln == 0 & !is.na(dat$f_ln)
dat$f_ln[dat$is_ln_0] <- NA
# Rebuild y_scrape after zeroing out LN zeros
dat$y_scrape <- dat$f_scd
dat$y_scrape[is.na(dat$y_scrape)] <- dat$f_ln[is.na(dat$y_scrape)]

# v4: for the y_scrape ~ normal(lambda_b + log(y_a+10), ...) likelihood, we
# only trust log(y_a+10) for CLEAN rows. All other rows (including the now-
# missing under/over rows) get treated as 'only_y_scrape'.
only_y_scrape         <- which(!is.na(dat$y_scrape) & !clean_mask)
not_miss_y_scrape_y_a <- which(!is.na(dat$y_scrape) &  clean_mask)

dat$y_miss_ind <- !is.na(dat$y_a)
n_miss <- sum(is.na(dat$y_a))
dat$y_miss_ind[is.na(dat$y_a)] <- 1:n_miss

dat$year_ind <- as.numeric(as.factor(evict_sub$year))
nyears <- max(dat$year_ind)
year_mat <- model.matrix(~ factor(dat$year_ind) - 1)

dat$pcds0 <- as.numeric(evict_sub$pcds == 0 & !is.na(evict_sub$pcds))
dat$pbns0 <- as.numeric(evict_sub$pbns == 0 & !is.na(evict_sub$pbns))

dat$per_blk[is.na(dat$per_blk)] <- 0
dat[is.na(dat)] <- Inf

ccov <- data.frame(
  hh = log(pmax(1500,dat$re_co) + 10),
  hhlow = pmax(log(pmax(1500,dat$re_co) + 10) - 10.0, 0.0),
  hhden = log(dat$ihh_den + 1),
  njury = log(pmax(0, evict_sub$njurevict) + 1),
  pblk = log(pmax(0, evict_sub$per_blk) + 1),
  pblk40 = evict_sub$per_blk > 40,
  inc = log(pmin(pmax(evict_sub$med_inc, 20000), 75000)),
  rent = log(evict_sub$med_rent + 1),
  rent1300 = evict_sub$med_rent > 1300,
  unemp = log(dat$unemp_rate + 1)
)
for(i in 1:length(ccov)){
  ccov[[i]][!is.finite(ccov[[i]])] <- mean(ccov[[i]][is.finite(ccov[[i]])], na.rm=TRUE)
  ccov[[i]] <- (ccov[[i]] - mean(ccov[[i]])) / sd(ccov[[i]])
}
ccov <- as.matrix(ccov)

n <- nrow(dat)

# v7: state-total constraint restored. Build the sort-order index that lets
# the Stan model sum exp(lambda_a_lp) per (state, year) using contiguous slices.
year_id    <- dat$year_ind
sort_order <- order(dat$state_id, year_id)
sorted_row_idx <- sort_order
sorted_s   <- dat$state_id[sorted_row_idx]
sorted_yr  <- year_id[sorted_row_idx]

state_year_count <- matrix(0L, nrow = n_state, ncol = nyears)
state_year_start <- matrix(0L, nrow = n_state, ncol = nyears)
run_tbl <- rle(sorted_s * 1000L + sorted_yr)
pos <- 1L
for (k in seq_along(run_tbl$lengths)) {
  s  <- run_tbl$values[k] %/% 1000L
  yr <- run_tbl$values[k] %% 1000L
  state_year_start[s, yr] <- pos
  state_year_count[s, yr] <- run_tbl$lengths[k]
  pos <- pos + run_tbl$lengths[k]
}

# Read state-level observed totals when available. Mapping uses the raw state
# name (not state2), so Georgia 2018-2021 rows correctly resolve even though
# state2 splits Georgia at year 2007.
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

b <- 10
poly_degree <- 1

# Stan can't accept NA — replace missing y_a with 0 (read only via clean_idx /
# under_idx / over_idx, never as a missing-row entry). Same for y_scrape.
y_a_stan      <- dat$y_a;      y_a_stan[is.na(y_a_stan)] <- 0
y_scrape_stan <- dat$y_scrape; y_scrape_stan[is.na(y_scrape_stan)] <- Inf

data <- list(y_a = y_a_stan,
             y_scrape = y_scrape_stan,
             cnty_id = dat$cnty_id,
             state_id = dat$state_id,
             scrape_col_id = evict_sub$scrape_col_id,
             auto_scrape = dat$auto_scrape,
             k = ncol(ccov),
             ccov = ccov,
             int_var_1 = ccov[,3],
             int_var_2 = ccov[,8],
             int_var_3 = ccov[,10],
             land_ten = dat$land_ten,
             hh = poly(log(pmax(1500,dat$re_co) + b), poly_degree, raw = TRUE),
             hh_den = poly(log(dat$ihh_den + 1), poly_degree, raw = TRUE),
             per_blk = poly(log(dat$per_blk + 1), poly_degree, raw = TRUE),
             y_miss_ind = dat$y_miss_ind,
             not_miss_y_a = not_miss_y_a,
             only_y_scrape = only_y_scrape,
             not_miss_y_scrape_y_a = not_miss_y_scrape_y_a,
             year_mat = year_mat,
             state_region = dat$state_region,
             state_division = dat$state_division,
             poly_degree = poly_degree,
             n=n,
             n_cnty=n_cnty,
             n_state=n_state,
             n_state_region = 4,
             n_scrape_col = n_scrape_col,
             n_miss = n_miss,
             n_year_var = ncol(year_mat),
             n_not_miss_y_scrape_y_a = length(not_miss_y_scrape_y_a),
             n_only_y_scrape = length(only_y_scrape),
             pcds0=dat$pcds0,
             pbns0=dat$pbns0,
             nups = as.numeric(evict_sub$nups <= 10 & !is.na(evict_sub$nups))
)

# v7: state-total constraint data fields restored (same as v4).
data$sorted_row_idx     <- sorted_row_idx
data$n_state_obs        <- n_state_obs
data$state_obs_state_id <- state_obs_state_id
data$state_obs_year_id  <- state_obs_year_id
data$y_state            <- y_state
data$state_year_start   <- state_year_start
data$state_year_count   <- state_year_count

# v4: only the clean-row index vector. Suspect rows (under/over) treated as
# missing — no separate index needed.
data$n_clean    <- n_clean
data$clean_idx  <- clean_idx

n_under <- sum(dat$undercount == 1)
n_over  <- sum(dat$overcount == 1)
cat(sprintf("v4 row classes: clean=%d  missing(incl under=%d, over=%d)=%d  total=%d\n",
            n_clean, n_under, n_over, n - n_clean, n))

str(data)

dir <- "results_v7/"
dir.create(dir, showWarnings = FALSE)

fit <- stan(file="model_comb_v7.stan",
            data=data,
            verbose=TRUE,
            chains=10,
            iter=1250,
            warmup=500,
            thin=2,
            sample_file="model_comb_v7.csv",
            cores=10)

save(fit, file="model_comb_v7.RData")
`%s%` <- function(x,y) paste0(x,y)


preds <- extract(fit, "y_pred_sim")[[1]]
beta_land_ten <- extract(fit, "beta_land_ten")[[1]]
for(i in 1:nrow(preds)){
  preds[i,] <- preds[i,] - beta_land_ten[i] * dat$land_ten
}
preds <- exp(preds) - 10
preds <- pmax(preds, 0)
for(i in 1:nrow(evict)){
  cap <- evict$re_co[i]
  if (!is.na(cap) && is.finite(cap)) preds[,i] <- pmin(preds[,i], cap)
}

not_na_ya <- !is.na(dat$y_a) & is.finite(dat$y_a)

mean_ests <- apply(preds,2,mean)
median_ests <- apply(preds,2,median)

quant <- as.data.frame(t(apply(preds,2,function(x) quantile(x, probs=(1:99) / 100, na.rm=TRUE))))
quant$cofips <- evict$cofips
quant$year <- evict$year
quant$mean_ests <- mean_ests
quant$median_ests <- median_ests
quant$observed_value <- ifelse(is.finite(dat$y_a), dat$y_a, NA)
quant$observed_value_land_ten <- dat$land_ten
write_csv(quant, dir %s% "evict_pred.csv")

# Slim summary (no per-percentile columns except 2% and 98%)
pred_summary <- data.frame(
  cofips = evict$cofips,
  year   = evict$year,
  median_ests = median_ests,
  observed_value = ifelse(is.finite(dat$y_a), dat$y_a, NA),
  `2%`  = quant[["2%"]],
  `98%` = quant[["98%"]],
  check.names = FALSE
)
write_csv(pred_summary, dir %s% "evict_pred_summary.csv")


total_evictions <- as.data.frame(apply(t(preds), 2, function(x){
  x[not_na_ya] <- dat$y_a[not_na_ya]
  x
}))
for(i in 1:ncol(total_evictions)){
  total_evictions[,i] <- pmax(0, exp(log(total_evictions[,i] + 10) - beta_land_ten[i] * dat$land_ten) - 10)
}
total_evictions$year <- evict$year
total_evictions$state <- evict$state
total_evictions <- total_evictions %>% group_by(year,state) %>% summarise_all(sum)
yr <- total_evictions$year
st <- total_evictions$state
total_evictions <- total_evictions %>% ungroup() %>% select(-year, -state)
mean_ests <- apply(total_evictions,1,mean)
median_ests <- apply(total_evictions,1,median)
sd_ests <- apply(total_evictions,1,sd)

te <- as.data.frame(t(apply(total_evictions,1,function(x) quantile(x, probs=(1:199) / 200, na.rm=TRUE))))
te$state <- st
te$year <- yr
te$mean <- mean_ests
te$median <- median_ests
te$sd <- sd_ests
te <- te %>% arrange(state,year)
pdf(dir %s% "state_by_year_plot.pdf", width = 12,height = 9)
ggplot(te,aes(x=year,y=mean)) +
  geom_line(aes(y=`97.5%`),color="red",alpha=.5) +
  geom_line(aes(y=`2.5%`),color="red",alpha=.5) +
  geom_line() +
  facet_wrap(~state,scales="free_y") +
  ylab("# of Evictions (95% Probability Interval)") +
  xlab("") +
  theme_bw()
dev.off()
write.csv(te,dir %s% "evictions_by_state_by_year.csv")


total_evictions <- as.data.frame(apply(t(preds), 2, function(x){
  x[not_na_ya] <- dat$y_a[not_na_ya]
  x
}))
for(i in 1:ncol(total_evictions)){
  total_evictions[,i] <- pmax(0, exp(log(total_evictions[,i] + 10) - beta_land_ten[i] * dat$land_ten) - 10)
}
total_evictions$year <- evict$year
total_evictions <- total_evictions %>% group_by(year) %>% summarise_all(sum)
yr <- total_evictions$year
total_evictions <- total_evictions %>% ungroup() %>% select(-year)
mean_ests <- apply(total_evictions,1,mean)
median_ests <- apply(total_evictions,1,median)
sd_ests <- apply(total_evictions,1,sd)

te <- as.data.frame(t(apply(total_evictions,1,function(x) quantile(x, probs=(1:199) / 200, na.rm=TRUE))))
te$year <- yr
te$mean <- mean_ests
te$median <- median_ests
te$sd <- sd_ests
te <- te %>% arrange(year)
pdf(dir %s% "year_plot.pdf")
ggplot(te,aes(x=year,y=mean)) +
  geom_line(aes(y=`2.5%`),color="red",alpha=.5) +
  geom_line(aes(y=`97.5%`),color="red",alpha=.5) +
  geom_line() +
  scale_x_continuous(breaks=min(evict$year):max(evict$year)) +
  theme_bw() + ylab("# of Evictions (95% Probability Interval)") + xlab("Year")
dev.off()
write.csv(te,dir %s% "evictions_by_year.csv")


total_evictions <- as.data.frame(apply(t(preds), 2, function(x){
  x[not_na_ya] <- dat$y_a[not_na_ya]
  x
}))
for(i in 1:ncol(total_evictions)){
  total_evictions[,i] <- pmax(0, exp(log(total_evictions[,i] + 10) - beta_land_ten[i] * dat$land_ten) - 10)
}
total_evictions$year <- evict$year
total_evictions <- total_evictions %>% summarise_all(sum)
yr <- total_evictions$year
total_evictions <- total_evictions %>% ungroup() %>% select(-year)
mean_ests <- apply(total_evictions,1,mean)
median_ests <- apply(total_evictions,1,median)
sd_ests <- apply(total_evictions,1,sd)

te <- as.data.frame(t(apply(total_evictions,1,function(x) quantile(x, probs=(1:199) / 200, na.rm=TRUE))))
te$mean <- mean_ests
te$median <- median_ests
te$sd <- sd_ests
write.csv(te,dir %s% "evictions_all.csv")


bsum <- summary(fit,"beta")$summary
rownames(bsum) <- colnames(ccov)
bsum
write.csv(bsum,dir %s% "evict_beta.csv")

bint1 <- summary(fit,"beta_int_1")$summary
rownames(bint1) <- paste0(colnames(ccov)[3],"_",levels(as.factor(evict_sub$state2)))
write.csv(bint1,dir %s% "evict_hhden_interaction.csv")

bint1 <- summary(fit,"beta_int_2")$summary
rownames(bint1) <- paste0(colnames(ccov)[8],"_",levels(as.factor(evict_sub$state2)))
write.csv(bint1,dir %s% "evict_rent_interaction.csv")

bint1 <- summary(fit,"beta_int_3")$summary
rownames(bint1) <- paste0(colnames(ccov)[10],"_",levels(as.factor(evict_sub$state2)))
write.csv(bint1,dir %s% "evict_unemp_interaction.csv")

btaubeta <- summary(fit,c("tau_beta_int_1","tau_beta_int_2","tau_beta_int_3"))$summary
write.csv(btaubeta,dir %s% "evict_interaction_variability.csv")

blt <- summary(fit,c("beta_land_ten","alpha_land_ten"))$summary
write_csv(blt,dir %s% "evict_blt_5.csv")

bregion <- summary(fit,c("beta_division"))$summary
bregion
write.csv(bregion,dir %s% "evict_bregion_5.csv")

bstate <- summary(fit,c("beta_state"))$summary
rownames(bstate) <- levels(as.factor(evict_sub$state2))
bstate[,c(1,3)]
write.csv(bstate,dir %s% "evict_bstate.csv")

bcounty <- summary(fit,c("beta_county"))$summary
rownames(bcounty) <- levels(as.factor(evict_sub$cnty))
bcounty[,c(1,3)]
write.csv(bcounty,dir %s% "evict_bcounty.csv")

byear <- summary(fit,c("beta_year"))$summary
byear[,c(1,3)]
write.csv(byear,dir %s% "evict_byear.csv")

bresult <- summary(fit, c("alpha_land_ten","mu_alpha_pcds0","tau_alpha_pcds0","mu_alpha_pbns0","tau_alpha_pbns0",
                          "mu_alpha_pcds0_pbns0","tau_alpha_pcds0_pbns0","mu_alpha_auto_scrape","tau_alpha_auto_scrape",
                          "mu_alpha_nups","tau_alpha_nups","tau_alpha_state","alpha_0","tau_alpha_scrape_col"))$summary
write.csv(bresult,dir %s% "evict_mu|tau_alpha.csv")

bstate <- summary(fit,c("alpha_state"))$summary
rownames(bstate) <- levels(as.factor(evict_sub$state2))
bstate[,c(1,3)]
write.csv(bstate,dir %s% "evict_alpha_state.csv")

bstate <- summary(fit,c("alpha_auto_scrape"))$summary
rownames(bstate) <- levels(as.factor(evict_sub$state2))
bstate[,c(1,3)]
write.csv(bstate,dir %s% "evict_alpha_auto_scrape_state.csv")

bstate <- summary(fit,c("alpha_pbns0"))$summary
rownames(bstate) <- levels(as.factor(evict_sub$state2))
write.csv(bstate,dir %s% "evict_alpha_pbns0_state.csv")

bstate <- summary(fit,c("alpha_pcds0"))$summary
rownames(bstate) <- levels(as.factor(evict_sub$state2))
write.csv(bstate,dir %s% "evict_alpha_pcds0_state.csv")

bstate <- summary(fit,c("alpha_pcds0_pbns0"))$summary
rownames(bstate) <- levels(as.factor(evict_sub$state2))
write.csv(bstate,dir %s% "evict_alpha_pcds0_pbns0_state.csv")

bstate <- summary(fit,c("alpha_nups"))$summary
rownames(bstate) <- levels(as.factor(evict_sub$state2))
write.csv(bstate,dir %s% "evict_alpha_nups_state.csv")

bresult <- summary(fit, c("mu_sigma_sq_scrape","mu_sigma_sq_auto_scrape","tau_sigma_sq_auto_scrape",
                           "mu_sigma_sq_pbns0","tau_sigma_sq_pbns0",
                           "mu_sigma_sq_pcds0","tau_sigma_sq_pcds0",
                           "mu_sigma_sq_pcds0_pbns0","tau_sigma_sq_pcds0_pbns0"))$summary
bresult
write.csv(bresult,dir %s% "evict_mu|tau_log_sigma_sq.csv")

# v5: sigma_state no longer exists in the model.
