# Author: Ian E. Fellows
library(readr)
library(ggplot2)
library(rstan)
library(dplyr)

evict <- as.data.frame(read_csv("eviction_filings_input.csv", guess_max=21474835))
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
dat$f_cdr[!is.na(evict_sub$cdr_suspect) & evict_sub$cdr_suspect == 1] <- NA
dat$f_scd[!is.na(evict_sub$scd_suspect) & evict_sub$scd_suspect == 1] <- NA
dat$y_a <- dat$f_scd
dat$land_ten <- dat$scd_lt
dat$land_ten[is.na(dat$y_a)] <- dat$cdr_lt[is.na(dat$y_a)]
dat$y_a[is.na(dat$y_a)] <- dat$f_cdr[is.na(dat$y_a)]
dat$land_ten[is.na(dat$y_a)] <- 0
dat$land_ten[is.na(dat$land_ten)] <- 0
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
  unemp = log(dat$unemp_rate + 1)
)
for(i in 1:length(ccov)){
  ccov[[i]][is.na(ccov[[i]])] <- mean(ccov[[i]], na.rm=TRUE)
  ccov[[i]] <- (ccov[[i]] - mean(ccov[[i]])) / sd(ccov[[i]])
}
ccov <- as.matrix(ccov)



n <- nrow(dat)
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


str(data)


fit <- stan(file="model_comb_2018.stan", 
            data=data, 
            verbose=TRUE, 
            chains=10,
            iter=1250, 
            warmup=500, 
            thin=2, 
            sample_file="model_comb_2018.csv",
            cores=10)



dir <- "results_2018/"

save(fit, file="model_comb_2018.RData")
`%s%` <- function(x,y) paste0(x,y)


preds <- extract(fit, "y_pred_sim")[[1]]
beta_land_ten <- extract(fit, "beta_land_ten")[[1]]
for(i in 1:nrow(preds)){
  preds[i,] <- preds[i,] - beta_land_ten[i] * dat$land_ten
}
preds <- exp(preds) - 10
preds <- pmax(preds, 0)
for(i in 1:nrow(evict)){
  preds[,i] <- pmin(preds[,i], evict$re_co[i])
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



mean_ests <- apply(preds,2,mean)
median_ests <- apply(preds,2,median)

quant <- as.data.frame(t(apply(preds,2,function(x) quantile(x, probs=(1:99) / 100))))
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
mean_ests <- apply(total_evictions,1,mean)
median_ests <- apply(total_evictions,1,median)
sd_ests <- apply(total_evictions,1,sd)

te <- as.data.frame(t(apply(total_evictions,1,function(x) quantile(x, probs=(1:199) / 200))))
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
mean_ests <- apply(total_evictions,1,mean)
median_ests <- apply(total_evictions,1,median)
sd_ests <- apply(total_evictions,1,sd)

te <- as.data.frame(t(apply(total_evictions,1,function(x) quantile(x, probs=(1:199) / 200))))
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
  scale_x_continuous(breaks=2000:2018) +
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

te <- as.data.frame(t(apply(total_evictions,1,function(x) quantile(x, probs=(1:199) / 200))))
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
write.csv(bint1,dir %s% "evict_interaction_variability.csv")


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
marginal_pred <- sweep(marginal_pred, 2, byear[19,], "+") #2018

#marginal_pred <- apply(marginal_pred, 1, function(x) x + mean(bintercept))
total_evictions <- exp(marginal_pred) - 10

mean_ests <- apply(total_evictions,1,mean)
median_ests <- apply(total_evictions,1,median)
sd_ests <- apply(total_evictions,1,sd)

te <- as.data.frame(t(apply(total_evictions,1,function(x) quantile(x, probs=(1:199) / 200))))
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
for(i in 1:19){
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

te <- as.data.frame(t(apply(total_evictions,1,function(x) quantile(x, probs=(1:199) / 200))))

te$year <- unlist(lapply(2000:2018, function(x) rep(x,length(levels(as.factor(evict_sub$state2))))))
te$state <- rep(levels(as.factor(evict_sub$state2)), 19)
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
marginal_pred <- sweep(marginal_pred, 1, byear[17,], "+")

total_evictions <- t(exp(marginal_pred) - 10)

mean_ests <- apply(total_evictions,1,mean)
median_ests <- apply(total_evictions,1,median)
sd_ests <- apply(total_evictions,1,sd)

te <- as.data.frame(t(apply(total_evictions,1,function(x) quantile(x, probs=(1:199) / 200))))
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



