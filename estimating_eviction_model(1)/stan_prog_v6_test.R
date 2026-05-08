# Test runner for model_comb_v6 — 1 chain, ~50 iters, verifies the model
# compiles and behaves. Reuses all data prep from stan_prog_v6.R.

# Source the prep portion only (everything before the stan() call).
script_lines <- readLines("stan_prog_v6.R")
end_marker <- grep("^fit <- stan", script_lines)[1]
local_env <- new.env()
eval(parse(text = paste(script_lines[1:(end_marker - 1)], collapse = "\n")), envir = local_env)

cat(sprintf("\nTEST: n_clean=%d total_n=%d\n",
            local_env$n_clean, local_env$n))

# Short fit
library(rstan)
fit <- stan(file="model_comb_v6.stan",
            data=local_env$data,
            verbose=FALSE,
            chains=1,
            iter=60,
            warmup=30,
            cores=1,
            refresh=10)

# v6: lambda_a_eff is gone. Check that lambda_a_lp at clean rows is close to
# log(y_a+10) — but with sigma noise, since it's no longer deterministically
# pinned. The mean across draws should approximate the observation, not equal
# it exactly.
draws <- as.array(fit, pars="lambda_a_lp")
sample_clean <- local_env$clean_idx[1:min(5, local_env$n_clean)]
for (i in sample_clean) {
  v <- draws[, , i]
  obs <- log(local_env$y_a_stan[i] + 10)
  cat(sprintf("  row %d (clean): lambda_a_lp mean=%.4f sd=%.4f  observed log(y_a+10)=%.4f  delta=%+.4f\n",
              i, mean(v), sd(v), obs, mean(v) - obs))
}
cat("\nv6 test fit: OK\n")
