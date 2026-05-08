# Post-process v1repeat — re-run the prediction/summary portion that crashed
# when stan_prog_v1repeat.R hit `quantile()` on rows with NA predictions.
# Uses saved model_comb_v1repeat.RData and the same input CSV.
#
# The fix: na.rm=TRUE in quantile() calls; guard pmin cap by re_co finiteness.
#
# Run with: Rscript -e 'mem.maxVSize(120 * 1024); source("postprocess_v1repeat.R")'
library(readr)
library(ggplot2)
library(rstan)
library(dplyr)

# --- Rebuild the data structures the post-fit code expects ---
evict <- as.data.frame(read_csv("eviction_filings_input_extended.csv", guess_max=21474835))
evict$f_cdr <- as.numeric(evict$f_cdr)
evict$cnty <- paste0(evict$county,"_", evict$state)
evict$ln_col <- paste0(evict$collid,"_", evict$state)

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
evict_sub$ln_col_id <- as.integer(as.factor(evict_sub$ln_col))

dat <- evict_sub[c("f_ln", "f_cdr", "f_scd", "re_co", "ihh_den", "per_blk",
                   "cnty_id", "state_id", "ln_col_id","state_region","state_division", "scd_lt","cdr_lt", "unemp_rate")]
dat$f_cdr[!is.na(evict_sub$cdr_suspect) & evict_sub$cdr_suspect == 1] <- NA
dat$f_scd[!is.na(evict_sub$scd_suspect) & evict_sub$scd_suspect == 1] <- NA
dat$y_a <- dat$f_scd
dat$land_ten <- dat$scd_lt
dat$land_ten[is.na(dat$y_a)] <- dat$cdr_lt[is.na(dat$y_a)]
dat$y_a[is.na(dat$y_a)] <- dat$f_cdr[is.na(dat$y_a)]
dat$land_ten[is.na(dat$y_a)] <- 0
dat$land_ten[is.na(dat$land_ten)] <- 0

# --- Load the fit ---
cat("Loading model_comb_v1repeat.RData (9 GB)...\n")
load("model_comb_v1repeat.RData")
cat("Loaded.\n")

dir <- "results_v1repeat/"
dir.create(dir, showWarnings = FALSE)
`%s%` <- function(x,y) paste0(x,y)

# --- Predictions ---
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
mean_ests <- apply(preds, 2, mean, na.rm=TRUE)
median_ests <- apply(preds, 2, median, na.rm=TRUE)

quant <- as.data.frame(t(apply(preds, 2, function(x) quantile(x, probs=(1:99)/100, na.rm=TRUE))))
quant$cofips <- evict$cofips
quant$year <- evict$year
quant$mean_ests <- mean_ests
quant$median_ests <- median_ests
quant$observed_value <- ifelse(is.finite(dat$y_a), dat$y_a, NA)
quant$observed_value_land_ten <- dat$land_ten
write_csv(quant, dir %s% "evict_pred.csv")
cat("Wrote evict_pred.csv\n")

# --- State-by-year totals ---
total_evictions <- as.data.frame(apply(t(preds), 2, function(x){
  x[not_na_ya] <- dat$y_a[not_na_ya]
  x
}))
for(i in 1:ncol(total_evictions)){
  total_evictions[,i] <- pmax(0, exp(log(total_evictions[,i] + 10) - beta_land_ten[i] * dat$land_ten) - 10)
}
total_evictions$year <- evict$year
total_evictions$state <- evict$state
total_evictions <- total_evictions %>% group_by(year,state) %>% summarise_all(sum, na.rm=TRUE)
yr <- total_evictions$year
st <- total_evictions$state
total_evictions <- total_evictions %>% ungroup() %>% select(-year, -state)

te <- as.data.frame(t(apply(total_evictions, 1, function(x) quantile(x, probs=(1:199)/200, na.rm=TRUE))))
te$state <- st
te$year <- yr
te$mean <- apply(total_evictions, 1, mean, na.rm=TRUE)
te$median <- apply(total_evictions, 1, median, na.rm=TRUE)
te$sd <- apply(total_evictions, 1, sd, na.rm=TRUE)
te <- te %>% arrange(state, year)
write.csv(te, dir %s% "evictions_by_state_by_year.csv")
cat("Wrote evictions_by_state_by_year.csv\n")

# --- National year totals ---
total_evictions <- as.data.frame(apply(t(preds), 2, function(x){
  x[not_na_ya] <- dat$y_a[not_na_ya]
  x
}))
for(i in 1:ncol(total_evictions)){
  total_evictions[,i] <- pmax(0, exp(log(total_evictions[,i] + 10) - beta_land_ten[i] * dat$land_ten) - 10)
}
total_evictions$year <- evict$year
total_evictions <- total_evictions %>% group_by(year) %>% summarise_all(sum, na.rm=TRUE)
yr <- total_evictions$year
total_evictions <- total_evictions %>% ungroup() %>% select(-year)

te <- as.data.frame(t(apply(total_evictions, 1, function(x) quantile(x, probs=(1:199)/200, na.rm=TRUE))))
te$year <- yr
te$mean <- apply(total_evictions, 1, mean, na.rm=TRUE)
te$median <- apply(total_evictions, 1, median, na.rm=TRUE)
te$sd <- apply(total_evictions, 1, sd, na.rm=TRUE)
te <- te %>% arrange(year)
write.csv(te, dir %s% "evictions_by_year.csv")
cat("Wrote evictions_by_year.csv\n")

# --- Parameter summaries ---
write.csv(summary(fit, "beta")$summary, dir %s% "evict_beta.csv")
write.csv(summary(fit, "beta_division")$summary, dir %s% "evict_bregion_5.csv")
bstate <- summary(fit, "beta_state")$summary
rownames(bstate) <- levels(as.factor(evict_sub$state2))
write.csv(bstate, dir %s% "evict_bstate.csv")
write.csv(summary(fit, "beta_year")$summary, dir %s% "evict_byear.csv")
write.csv(summary(fit, c("tau_beta_int_1","tau_beta_int_2","tau_beta_int_3"))$summary,
          dir %s% "evict_interaction_variability.csv")
write.csv(summary(fit, "sigma_state")$summary, dir %s% "evict_sigma_state.csv")
cat("Wrote parameter summary CSVs.\n")

cat("\nDone. See ", dir, "for outputs.\n", sep="")
