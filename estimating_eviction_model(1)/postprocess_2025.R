# Post-processing for the 2025 model run.
# Loads the saved fit from model_comb_2025.RData and regenerates all output files.
# Run this after a successful Stan fit when the post-processing step failed.

library(readr)
library(ggplot2)
library(rstan)
library(dplyr)

# ── Recreate data objects needed for post-processing ─────────────────────────
evict <- as.data.frame(read_csv("eviction_filings_input_extended.csv", guess_max=21474835))
evict$f_cdr <- as.numeric(evict$f_cdr)
evict$cnty <- paste0(evict$county,"_", evict$state)
evict$ln_col <- paste0(evict$collid,"_", evict$state)

regions <- as.data.frame(read_csv("state-regions.csv"))
evict$state_region <- regions$Region[match(tolower(evict$state), tolower(regions$Name))]
evict$state_division <- regions$Division[match(tolower(evict$state), tolower(regions$Name))]

sub <- unique(evict$cnty)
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
dat$unemp_rate[is.na(dat$unemp_rate)] <- median(dat$unemp_rate, na.rm=TRUE)
dat$is_ln_0 <- dat$f_ln == 0 & !is.na(dat$f_ln)
dat$f_ln[dat$is_ln_0] <- NA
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
for(i in 1:length(ccov)){
  ccov[[i]][!is.finite(ccov[[i]])] <- mean(ccov[[i]][is.finite(ccov[[i]])], na.rm=TRUE)
  ccov[[i]] <- (ccov[[i]] - mean(ccov[[i]])) / sd(ccov[[i]])
}
ccov <- as.matrix(ccov)

# ── Load fit ──────────────────────────────────────────────────────────────────
cat("Loading fit object...\n")
load("model_comb_2025.RData")

dir <- "results_2025/"
`%s%` <- function(x,y) paste0(x,y)

# ── Predictions ───────────────────────────────────────────────────────────────
cat("Extracting predictions...\n")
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

mean_ests   <- apply(preds, 2, mean,   na.rm=TRUE)
median_ests <- apply(preds, 2, median, na.rm=TRUE)

cat("Computing county-level quantiles...\n")
quant <- as.data.frame(t(apply(preds, 2, function(x) quantile(x, probs=(1:99)/100, na.rm=TRUE))))
quant$cofips <- evict$cofips
quant$year   <- evict$year
quant$mean_ests   <- mean_ests
quant$median_ests <- median_ests
quant$observed_value <- ifelse(is.finite(dat$y_a), dat$y_a, NA)
quant$observed_value_land_ten <- dat$land_ten
write_csv(quant, dir %s% "evict_pred.csv")
cat("  Wrote evict_pred.csv\n")

# ── State by year ─────────────────────────────────────────────────────────────
cat("Computing state-by-year totals...\n")
not_na_ya <- !is.na(dat$y_a) & is.finite(dat$y_a)
total_evictions <- as.data.frame(apply(t(preds), 2, function(x){
  x[not_na_ya] <- dat$y_a[not_na_ya]
  x
}))
for(i in 1:ncol(total_evictions)){
  total_evictions[,i] <- pmax(0, exp(log(total_evictions[,i] + 10) - beta_land_ten[i] * dat$land_ten) - 10)
}
total_evictions$year  <- evict$year
total_evictions$state <- evict$state
total_evictions <- total_evictions %>% group_by(year, state) %>% summarise_all(sum)
yr <- total_evictions$year
st <- total_evictions$state
total_evictions <- total_evictions %>% ungroup() %>% select(-year, -state)
mean_ests   <- apply(total_evictions, 1, mean,   na.rm=TRUE)
median_ests <- apply(total_evictions, 1, median, na.rm=TRUE)
sd_ests     <- apply(total_evictions, 1, sd,     na.rm=TRUE)

te <- as.data.frame(t(apply(total_evictions, 1, function(x) quantile(x, probs=(1:199)/200, na.rm=TRUE))))
te$state  <- st
te$year   <- yr
te$mean   <- mean_ests
te$median <- median_ests
te$sd     <- sd_ests
te <- te %>% arrange(state, year)
pdf(dir %s% "state_by_year_plot.pdf", width=12, height=9)
ggplot(te, aes(x=year, y=mean)) +
  geom_line(aes(y=`97.5%`), color="red", alpha=.5) +
  geom_line(aes(y=`2.5%`),  color="red", alpha=.5) +
  geom_line() +
  facet_wrap(~state, scales="free_y") +
  ylab("# of Evictions (95% Probability Interval)") + xlab("") +
  theme_bw()
dev.off()
write.csv(te, dir %s% "evictions_by_state_by_year.csv")
cat("  Wrote evictions_by_state_by_year.csv\n")

# ── National by year ──────────────────────────────────────────────────────────
cat("Computing national by-year totals...\n")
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
mean_ests   <- apply(total_evictions, 1, mean,   na.rm=TRUE)
median_ests <- apply(total_evictions, 1, median, na.rm=TRUE)
sd_ests     <- apply(total_evictions, 1, sd,     na.rm=TRUE)

te <- as.data.frame(t(apply(total_evictions, 1, function(x) quantile(x, probs=(1:199)/200, na.rm=TRUE))))
te$year   <- yr
te$mean   <- mean_ests
te$median <- median_ests
te$sd     <- sd_ests
te <- te %>% arrange(year)
pdf(dir %s% "year_plot.pdf")
ggplot(te, aes(x=year, y=mean)) +
  geom_line(aes(y=`2.5%`),  color="red", alpha=.5) +
  geom_line(aes(y=`97.5%`), color="red", alpha=.5) +
  geom_line() +
  scale_x_continuous(breaks=min(evict$year):max(evict$year)) +
  theme_bw() + ylab("# of Evictions (95% Probability Interval)") + xlab("Year")
dev.off()
write.csv(te, dir %s% "evictions_by_year.csv")
cat("  Wrote evictions_by_year.csv\n")

# ── National total ────────────────────────────────────────────────────────────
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
mean_ests   <- apply(total_evictions, 1, mean,   na.rm=TRUE)
median_ests <- apply(total_evictions, 1, median, na.rm=TRUE)
sd_ests     <- apply(total_evictions, 1, sd,     na.rm=TRUE)

te <- as.data.frame(t(apply(total_evictions, 1, function(x) quantile(x, probs=(1:199)/200, na.rm=TRUE))))
te$mean   <- mean_ests
te$median <- median_ests
te$sd     <- sd_ests
write.csv(te, dir %s% "evictions_all.csv")
cat("  Wrote evictions_all.csv\n")

# ── Parameter summaries ───────────────────────────────────────────────────────
cat("Writing parameter summaries...\n")
bsum <- summary(fit, "beta")$summary
rownames(bsum) <- colnames(ccov)
write.csv(bsum, dir %s% "evict_beta.csv")

bint1 <- summary(fit, "beta_int_1")$summary
rownames(bint1) <- paste0(colnames(ccov)[3], "_", levels(as.factor(evict_sub$state2)))
write.csv(bint1, dir %s% "evict_hhden_interaction.csv")

bint1 <- summary(fit, "beta_int_2")$summary
rownames(bint1) <- paste0(colnames(ccov)[8], "_", levels(as.factor(evict_sub$state2)))
write.csv(bint1, dir %s% "evict_rent_interaction.csv")

bint1 <- summary(fit, "beta_int_3")$summary
rownames(bint1) <- paste0(colnames(ccov)[10], "_", levels(as.factor(evict_sub$state2)))
write.csv(bint1, dir %s% "evict_unemp_interaction.csv")

btaubeta <- summary(fit, c("tau_beta_int_1","tau_beta_int_2","tau_beta_int_3"))$summary
write.csv(btaubeta, dir %s% "evict_interaction_variability.csv")

blt <- summary(fit, c("beta_land_ten","alpha_land_ten"))$summary
write_csv(as.data.frame(blt), dir %s% "evict_blt_5.csv")

bregion <- summary(fit, c("beta_division"))$summary
write.csv(bregion, dir %s% "evict_bregion_5.csv")

bstate <- summary(fit, c("beta_state"))$summary
rownames(bstate) <- levels(as.factor(evict_sub$state2))
write.csv(bstate, dir %s% "evict_bstate.csv")

bcounty <- summary(fit, c("beta_county"))$summary
rownames(bcounty) <- levels(as.factor(evict_sub$cnty))
write.csv(bcounty, dir %s% "evict_bcounty.csv")

byear <- summary(fit, c("beta_year"))$summary
write.csv(byear, dir %s% "evict_byear.csv")

bresult <- summary(fit, c("alpha_land_ten","mu_alpha_pcds0","tau_alpha_pcds0","mu_alpha_pbns0","tau_alpha_pbns0",
                          "mu_alpha_pcds0_pbns0","tau_alpha_pcds0_pbns0","mu_alpha_auto_ln","tau_alpha_auto_ln",
                          "mu_alpha_nups","tau_alpha_nups","tau_alpha_state","alpha_0","tau_alpha_ln_col"))$summary
write.csv(bresult, dir %s% "evict_mu|tau_alpha.csv")

bstate <- summary(fit, c("alpha_state"))$summary
rownames(bstate) <- levels(as.factor(evict_sub$state2))
write.csv(bstate, dir %s% "evict_alpha_state.csv")

bstate <- summary(fit, c("alpha_auto_ln"))$summary
rownames(bstate) <- levels(as.factor(evict_sub$state2))
write.csv(bstate, dir %s% "evict_alpha_auto_ln_state.csv")

bstate <- summary(fit, c("alpha_pbns0"))$summary
rownames(bstate) <- levels(as.factor(evict_sub$state2))
write.csv(bstate, dir %s% "evict_alpha_pbns0_state.csv")

bstate <- summary(fit, c("alpha_pcds0"))$summary
rownames(bstate) <- levels(as.factor(evict_sub$state2))
write.csv(bstate, dir %s% "evict_alpha_pcds0_state.csv")

bstate <- summary(fit, c("alpha_pcds0_pbns0"))$summary
rownames(bstate) <- levels(as.factor(evict_sub$state2))
write.csv(bstate, dir %s% "evict_alpha_pcds0_pbns0_state.csv")

bstate <- summary(fit, c("alpha_nups"))$summary
rownames(bstate) <- levels(as.factor(evict_sub$state2))
write.csv(bstate, dir %s% "evict_alpha_nups_state.csv")

bresult <- summary(fit, c("mu_sigma_sq_ln","mu_sigma_sq_auto_ln","tau_sigma_sq_auto_ln","mu_sigma_sq_pbns0","tau_sigma_sq_pbns0",
                          "mu_sigma_sq_pcds0","tau_sigma_sq_pcds0","mu_sigma_sq_pcds0_pbns0","tau_sigma_sq_pcds0_pbns0"))$summary
write.csv(bresult, dir %s% "evict_mu|tau_log_sigma_sq.csv")

bsigma_state <- summary(fit, "sigma_state")$summary
write.csv(bsigma_state, dir %s% "evict_sigma_state.csv")

cat("\nPost-processing complete. Output files written to", dir, "\n")
