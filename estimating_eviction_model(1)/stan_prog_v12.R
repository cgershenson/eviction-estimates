# Author: Ian E. Fellows
# v12 = v11 + three new covariates:
#   12. filing_fee — log dollar amount of county eviction filing fee
#       (Gomory et al., Eviction Lab "Tenants Pay for Cheap Evictions").
#       County-static.
#   13. tri        — Tenant Rights Index per state (Coulson, Le, Ortego-
#       Marti, Shen 2025), PCA-standardized. State-static.
#   14. rent_burden — log((med_rent * 12) / med_inc), captures the non-
#       additive interaction of rent and income that v11's separate inc
#       and rent terms cannot.
# k goes from 11 to 14. No Stan-side parameter or prior changes; just
# wider ccov.
#
# Also incorporates updated workingfile (rebuilt fiscal view): Kansas
# 2000-2025 newly populated (2000-2006 marked undercount=1 per source's
# data quality caveat).
#
# v11 inherited: time-varying econ covariates (med_inc, med_rent,
# unemp_rate) + per_hsp.
# v10 inherited: post-2023 county shift, FULL COVID exclusion (y_a, y_ln,
# state-totals all drop 2020-2022), state-total constraint, single
# lambda_a (no splice).
# v8 inherited: County DB primary y_a; undercount/overcount filter for
# f_cdr; scd_suspect filter for f_scd.
library(readr)
library(ggplot2)
library(rstan)
library(dplyr)

evict <- as.data.frame(read_csv("eviction_filings_input_extended.csv", guess_max=21474835))
evict$f_cdr <- as.numeric(evict$f_cdr)
evict$cnty <- paste0(evict$county,"_", evict$state)
evict$ln_col <- paste0(evict$collid,"_", evict$state)

regions <- as.data.frame(read_csv("state-regions.csv"))
evict$state_region <- regions$Region[match(tolower(evict$state), tolower(regions$Name))]
evict$state_division <- regions$Division[match(tolower(evict$state), tolower(regions$Name))]

cnty_nms <- unique(evict$cnty)
#sub <- sample(cnty_nms, 500)
sub <- cnty_nms
evict_sub <- evict[evict$cnty %in% sub,]

evict_sub$state2 <- evict_sub$state
evict_sub$state2[evict_sub$state == "North Carolina"] <- "North Carolina 2005-2018"
evict_sub$state2[evict_sub$state == "North Carolina" & evict_sub$year < 2005] <- "North Carolina 2000-2004"
evict_sub$state2[evict_sub$state == "Georgia"] <- "Georgia 2007-2018"
evict_sub$state2[evict_sub$state == "Georgia" & evict_sub$year < 2007] <- "Georgia 2000-2006"

evict_sub$cnty_id <- as.integer(as.factor(evict_sub$cnty))
evict_sub$state_id <- as.integer(as.factor(evict_sub$state2))
evict_sub$ln_col_id <- as.integer(as.factor(evict_sub$ln_col))

n_cnty <- max(evict_sub$cnty_id)
n_state <- max(evict_sub$state_id)
n_ln_col <- max(evict_sub$ln_col_id)


dat <- evict_sub[c("f_ln", "f_cdr", "f_scd", "re_co", "ihh_den", "per_blk",
                   "cnty_id", "state_id", "ln_col_id","state_region","state_division", "scd_lt","cdr_lt", "unemp_rate")]
# v9: filter f_cdr by under/over (v3+ schema), filter f_scd by scd_suspect (legacy)
dat$undercount <- ifelse(!is.na(evict_sub$undercount) & evict_sub$undercount == 1, 1L, 0L)
dat$overcount  <- ifelse(!is.na(evict_sub$overcount)  & evict_sub$overcount  == 1, 1L, 0L)
dat$f_cdr[dat$undercount == 1 | dat$overcount == 1] <- NA
dat$f_scd[!is.na(evict_sub$scd_suspect) & evict_sub$scd_suspect == 1] <- NA

# v9: County DB primary for y_a, f_scd as fallback (flipped from v1).
# land_ten uses cdr_lt by default; falls back to scd_lt only on f_cdr-missing rows.
dat$y_a <- dat$f_cdr
dat$land_ten <- dat$cdr_lt
dat$land_ten[is.na(dat$y_a)] <- dat$scd_lt[is.na(dat$y_a)]
dat$y_a[is.na(dat$y_a)] <- dat$f_scd[is.na(dat$y_a)]
dat$land_ten[is.na(dat$y_a)] <- 0
dat$land_ten[is.na(dat$land_ten)] <- 0

# v9: drop 2020-2022 from y_a likelihood (COVID-era state-specific variance
# inflates sigma when included; the model still predicts these years via LN
# + state totals + linear predictor).
covid_years <- 2020:2022
post2023_years <- 2023:2025

# v10: full COVID exclusion. y_a, y_ln, AND state_totals all drop 2020-2022
# entries so the posterior is identified entirely by non-COVID observations.
# The model still produces predictions for 2020-2022 from the linear predictor
# (less accurate, but doesn't pollute sigma / sigma_ln / sigma_state).
dat$y_a[evict_sub$year %in% covid_years]  <- NA
dat$f_ln[evict_sub$year %in% covid_years] <- NA

# v10: era indicator (0/1) for the post-2023 county-level shift.
post2023_ind <- as.numeric(evict_sub$year %in% post2023_years)
cat(sprintf("v10: post2023_ind sum = %d rows\n", sum(post2023_ind)))
cat(sprintf("v9: blanked y_a for %d county-year rows in 2020-2022\n",
            sum(evict_sub$year %in% covid_years)))
dat$unemp_rate[is.na(dat$unemp_rate)] <- median(dat$unemp_rate, na.rm=TRUE)
not_miss_y_a <- which(!is.na(dat$y_a))
dat$is_ln_na <- is.na(dat$f_ln)
dat$is_ln_0 <- dat$f_ln == 0 & !is.na(dat$f_ln)
dat$f_ln[dat$is_ln_0] <- NA
dat$auto <- ifelse(is.na(evict_sub$pauto), 0, evict_sub$pauto > 50)
only_y_ln <- which(!is.na(dat$f_ln) & is.na(dat$y_a))
not_miss_y_ln_y_a <- which(!is.na(dat$f_ln) & !is.na(dat$y_a))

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
#rmv <- !is.finite(dat$y_a)
#dat <- dat[!rmv,]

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
  unemp = log(dat$unemp_rate + 1),
  # v11: % Hispanic (time-varying ACS, B03003_003E / B03003_001E * 100).
  # log(per_hsp + 1) parallels pblk transform. No threshold indicator yet.
  phsp = log(pmax(0, as.numeric(evict_sub$per_hsp)) + 1),
  # v12: filing fee in dollars (Gomory et al., county-static).
  fee = log(pmax(1, as.numeric(evict_sub$filing_fee))),
  # v12: Tenant Rights Index (Coulson et al., state-static, mean 0 sd 1).
  # Already standardized but the loop below re-standardizes. Either way OK.
  tri = as.numeric(evict_sub$tri),
  # v12: rent burden = annualized median rent / median household income.
  # Captures non-additive interaction of rent and income.
  rent_burden = log((as.numeric(evict_sub$med_rent) * 12) /
                    pmax(1, as.numeric(evict_sub$med_inc)) + 0.01)
)
for(i in 1:length(ccov)){
  ccov[[i]][!is.finite(ccov[[i]])] <- mean(ccov[[i]][is.finite(ccov[[i]])], na.rm=TRUE)
  ccov[[i]] <- (ccov[[i]] - mean(ccov[[i]])) / sd(ccov[[i]])
}
ccov <- as.matrix(ccov)



n <- nrow(dat)

# --- State-level constraint data ---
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

# Read state-level observed totals when available.
# Expected columns: state_name (plain state name, e.g. "Georgia"), year, y_state.
# Mapping to state_id uses the raw state column (not state2), so that Georgia 2018-2021
# rows correctly resolve even though state2 splits GA at year 2007.
state_totals_file <- "state_totals.csv"
if (file.exists(state_totals_file)) {
  st_tot <- as.data.frame(read_csv(state_totals_file))
  # v10: full COVID exclusion — drop state-totals for 2020-2022 too.
  n_before <- nrow(st_tot)
  st_tot <- st_tot[!st_tot$year %in% covid_years, ]
  cat(sprintf("v10: dropped %d state-total rows for 2020-2022 (kept %d)\n",
              n_before - nrow(st_tot), nrow(st_tot)))
  year_levels <- sort(unique(evict_sub$year))
  # Build state-name → state2-id mapping via the data: for each plain state name,
  # find the state2 level(s) that contain rows from that state in the relevant year.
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

data <- list(y_a = dat$y_a, 
             y_ln = dat$f_ln,
             cnty_id = dat$cnty_id,
             state_id = dat$state_id,
             ln_col_id = dat$ln_col_id,
             auto_ln = dat$auto,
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
             only_y_ln = only_y_ln,
             not_miss_y_ln_y_a = not_miss_y_ln_y_a,
             year_mat = year_mat,
             state_region = dat$state_region,
             state_division = dat$state_division,
             poly_degree = poly_degree,
             n=n,
             n_cnty=n_cnty,
             n_state=n_state,
             n_state_region = 4,
             n_ln_col = n_ln_col,
             n_miss = n_miss,
             n_year_var = ncol(year_mat),
             n_not_miss_y_ln_y_a = length(not_miss_y_ln_y_a),
             n_only_y_ln = length(only_y_ln),
             pcds0=dat$pcds0,
             pbns0=dat$pbns0,
             nups = as.numeric(evict_sub$nups <= 10 & !is.na(evict_sub$nups))
)

data$sorted_row_idx     <- sorted_row_idx
data$n_state_obs        <- n_state_obs
data$state_obs_state_id <- state_obs_state_id
data$state_obs_year_id  <- state_obs_year_id
data$y_state            <- y_state
data$state_year_start   <- state_year_start
data$state_year_count   <- state_year_count

# v10: pass era indicator
data$post2023_ind <- post2023_ind

str(data)


fit <- stan(file="model_comb_v12.stan",
            data=data,
            verbose=TRUE,
            chains=10,
            iter=1250,
            warmup=500,
            thin=2,
            sample_file="model_comb_v12.csv",
            cores=10)



dir <- "results_v12/"
dir.create(dir, showWarnings = FALSE)

save(fit, file="model_comb_v12.RData")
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
total_evictions <- as.data.frame(apply(t(preds), 2, function(x){
  x[not_na_ya] <- dat$y_a[not_na_ya]
  x
}))
for(i in 1:ncol(total_evictions)){
  total_evictions[,i] <- pmax(0, exp(log(total_evictions[,i] + 10) - beta_land_ten[i] * dat$land_ten) - 10)
}
save(total_evictions, evict, file = dir %s% "model_output.RData")



mean_ests <- apply(preds,2,mean,na.rm=TRUE)
median_ests <- apply(preds,2,median,na.rm=TRUE)

quant <- as.data.frame(t(apply(preds,2,function(x) quantile(x, probs=(1:99) / 100, na.rm=TRUE))))
quant$cofips <- evict$cofips
quant$year <- evict$year
quant$mean_ests <- mean_ests
quant$median_ests <- median_ests
quant$observed_value <- ifelse(is.finite(dat$y_a), dat$y_a, NA)
quant$observed_value_land_ten <- dat$land_ten
write_csv(quant,dir %s% "evict_pred.csv")


not_na_ya <- !is.na(dat$y_a) & is.finite(dat$y_a)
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
mean_ests <- apply(total_evictions,1,mean,na.rm=TRUE)
median_ests <- apply(total_evictions,1,median,na.rm=TRUE)
sd_ests <- apply(total_evictions,1,sd,na.rm=TRUE)

te <- as.data.frame(t(apply(total_evictions,1,function(x) quantile(x, probs=(1:199) / 200, na.rm=TRUE))))
te$state <- st
te$year <- yr
te$mean <- mean_ests
te$median <- median_ests
te$sd <- sd_ests
te <- te %>% arrange(state,year)
pdf( dir %s% "state_by_year_plot.pdf", width = 12,height = 9)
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
#total_evictions <- total_evictions[-c(1,2)]
mean_ests <- apply(total_evictions,1,mean,na.rm=TRUE)
median_ests <- apply(total_evictions,1,median,na.rm=TRUE)
sd_ests <- apply(total_evictions,1,sd,na.rm=TRUE)

te <- as.data.frame(t(apply(total_evictions,1,function(x) quantile(x, probs=(1:199) / 200, na.rm=TRUE))))
te$year <- yr
te$mean <- mean_ests
te$median <- median_ests
te$sd <- sd_ests
te <- te %>% arrange(year)
pdf( dir %s% "year_plot.pdf")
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
mean_ests <- apply(total_evictions,1,mean,na.rm=TRUE)
median_ests <- apply(total_evictions,1,median,na.rm=TRUE)
sd_ests <- apply(total_evictions,1,sd,na.rm=TRUE)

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
                          "mu_alpha_pcds0_pbns0","tau_alpha_pcds0_pbns0","mu_alpha_auto_ln","tau_alpha_auto_ln",
                          "mu_alpha_nups","tau_alpha_nups","tau_alpha_state","alpha_0","tau_alpha_ln_col"))$summary
write.csv(bresult,dir %s% "evict_mu|tau_alpha.csv")


bstate <- summary(fit,c("alpha_state"))$summary
rownames(bstate) <- levels(as.factor(evict_sub$state2))
bstate[,c(1,3)]
write.csv(bstate,dir %s% "evict_alpha_state.csv")

bstate <- summary(fit,c("alpha_auto_ln"))$summary
rownames(bstate) <- levels(as.factor(evict_sub$state2))
bstate[,c(1,3)]
write.csv(bstate,dir %s% "evict_alpha_auto_ln_state.csv")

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


bresult <- summary(fit, c("mu_sigma_sq_ln","mu_sigma_sq_auto_ln", "tau_sigma_sq_auto_ln","mu_sigma_sq_pbns0", "tau_sigma_sq_pbns0",
                          "mu_sigma_sq_pcds0", "tau_sigma_sq_pcds0", "mu_sigma_sq_pcds0_pbns0", "tau_sigma_sq_pcds0_pbns0"))$summary
bresult
write.csv(bresult,dir %s% "evict_mu|tau_log_sigma_sq.csv")

bsigma_state <- summary(fit, "sigma_state")$summary
write.csv(bsigma_state, dir %s% "evict_sigma_state.csv")



# lambda_a = 
#   beta_county[cnty_id] + 
#   beta_state[state_id] + 
#   beta_division[state_region] +  
#   year_mat * beta_year +
#   (beta_land_ten * land_ten) +
#   ccov * beta +
#   beta_int_1[state_id] .* int_var_1 +
#   beta_int_2[state_id] .* int_var_2 +
#   beta_int_3[state_id] .* int_var_3;

#bintercept <- t(extract(fit,"nu_beta_county")$nu_beta_county)
bstate <- t(extract(fit,"beta_state")$beta_state)
bdiv <- t(extract(fit,"beta_division")$beta_division)
byear <- t(extract(fit,"beta_year")$beta_year)
map <- apply(table(as.numeric(as.factor(evict_sub$state2)),evict_sub$state_region), 1, function(x) which(x > 0))
bdivstate <- apply(bdiv,2, function(x) x[map])

marginal_pred <- bstate + bdivstate
marginal_pred <- sweep(marginal_pred, 2, byear[nyears,], "+")

#marginal_pred <- apply(marginal_pred, 1, function(x) x + mean(bintercept))
total_evictions <- exp(marginal_pred) - 10

mean_ests <- apply(total_evictions,1,mean)
median_ests <- apply(total_evictions,1,median)
sd_ests <- apply(total_evictions,1,sd)

te <- as.data.frame(t(apply(total_evictions,1,function(x) quantile(x, probs=(1:199) / 200, na.rm=TRUE))))
te$state <- levels(as.factor(evict_sub$state2))
te$mean <- mean_ests
te$median <- median_ests
te$sd <- sd_ests
te <- te %>% arrange(mean)
te <- te[te$state != "North Carolina 2000-2004",]
te <- te[te$state != "Georgia 2000-2006",]
pdf( dir %s% "marginal_by_state_plot.pdf", width = 12,height = 9)
ggplot(te,aes(y=state,x=mean)) + 
  geom_segment(aes(yend=state, x=`2.5%`,xend=`97.5%`),color="grey") +
  geom_point() + 
  scale_y_discrete(limits=te$state) + 
  theme_bw() + xlab("# of Evictions In A Typical County (95% Probability Interval)") + ylab("State")
dev.off()
write.csv(te,dir %s% "marginal_by_state.csv")



bstate <- t(extract(fit,"beta_state")$beta_state)
bdiv <- t(extract(fit,"beta_division")$beta_division)
byear <- t(extract(fit,"beta_year")$beta_year)
map <- apply(table(as.numeric(as.factor(evict_sub$state2)),evict_sub$state_region), 1, function(x) which(x > 0))
bdivstate <- apply(bdiv,2, function(x) x[map])

marginal_pred_base <- bstate + bdivstate
for(i in 1:nyears){
  if(i == 1)
    marginal_pred <- sweep(marginal_pred_base, 2, byear[i,], "+")
  else
    marginal_pred <- rbind(marginal_pred, sweep(marginal_pred_base, 2, byear[i,], "+"))
}

#marginal_pred <- apply(marginal_pred, 1, function(x) x + mean(bintercept))
total_evictions <- exp(marginal_pred) - 10

mean_ests <- apply(total_evictions,1,mean)
median_ests <- apply(total_evictions,1,median)
sd_ests <- apply(total_evictions,1,sd)

te <- as.data.frame(t(apply(total_evictions,1,function(x) quantile(x, probs=(1:199) / 200, na.rm=TRUE))))

te$year <- unlist(lapply(sort(unique(evict_sub$year)), function(x) rep(x, length(levels(as.factor(evict_sub$state2))))))
te$state <- rep(levels(as.factor(evict_sub$state2)), nyears)
#rep(2000:2016,length(levels(as.factor(evict_sub$state2))))
te$mean <- mean_ests
te$median <- median_ests
te$sd <- sd_ests
te <- te %>% arrange(mean)
te <- te[te$state != "North Carolina 2000-2004",]
te <- te[te$state != "Georgia 2000-2006",]
pdf( dir %s% "marginal_state_by_year_plot.pdf", width = 12,height = 7)
ggplot(te,aes(x=year,y=mean)) + 
  geom_line(aes(y=`97.5%`),color="red",alpha=.5) + 
  geom_line(aes(y=`2.5%`),color="red",alpha=.5) + 
  geom_line() + 
  facet_wrap(~state) + 
  ylab("# of Evictions (95% Probability Interval)") + 
  xlab("") +
  theme_bw()
dev.off()
write.csv(te,dir %s% "marginal_by_state_by_year.csv")










#bintercept <- t(extract(fit,"nu_beta_county")$nu_beta_county)
beta <- t(extract(fit,"beta")$beta)[5:6,]
bdiv <- t(extract(fit,"beta_division")$beta_division)
byear <- t(extract(fit,"beta_year")$beta_year)

normed <- quantile(ccov[,5], probs = (1:199)/200)
pb <- evict_sub$per_blk
pb[is.na(pb)] <- mean(pb, na.rm=TRUE)
unnormed <- quantile(pb, probs = (1:199)/200)

normed_gt <- ifelse(unnormed > 40, max(ccov[,6]), min(ccov[,6]))


marginal_pred <- apply(beta,  2, function(x){
  x[1] * normed + x[2] * normed_gt
})
marginal_pred <- apply(marginal_pred, 1, function(x) x + mean(bdiv))
marginal_pred <- sweep(marginal_pred, 1, byear[nyears,], "+")

total_evictions <- t(exp(marginal_pred) - 10)

mean_ests <- apply(total_evictions,1,mean)
median_ests <- apply(total_evictions,1,median)
sd_ests <- apply(total_evictions,1,sd)

te <- as.data.frame(t(apply(total_evictions,1,function(x) quantile(x, probs=(1:199) / 200, na.rm=TRUE))))
te$per_black <- unnormed
te$mean <- mean_ests
te$median <- median_ests
te$sd <- sd_ests
pdf( dir %s% "marginal_per_black_plot.pdf")
ggplot(te,aes(x=per_black,y=mean)) + 
  geom_line(aes(y=`2.5%`),color="red",alpha=.5) + 
  geom_line(aes(y=`97.5%`),color="red",alpha=.5) + 
  geom_line() + 
  theme_bw() + ylab("# of Evictions In A Typical County (95% Probability Interval)") + xlab("% Black")
dev.off()
write.csv(te,dir %s% "marginal_by_per_black.csv")



