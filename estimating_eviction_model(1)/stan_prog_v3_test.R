# Test runner for model_comb_v3 — 1 chain, ~50 iters, just to verify the
# model compiles and behaves. Reuses all data prep from stan_prog_v3.R.

# Source the prep portion only (everything before the stan() call).
script_lines <- readLines("stan_prog_v3.R")
end_marker <- grep("^fit <- stan", script_lines)[1]
local_env <- new.env()
eval(parse(text = paste(script_lines[1:(end_marker - 1)], collapse = "\n")), envir = local_env)

# Sanity: clean / under / over counts must be sensible
cat(sprintf("\nTEST: clean=%d under=%d over=%d total_n=%d\n",
            local_env$n_clean, local_env$n_under, local_env$n_over, local_env$n))

# Short fit
library(rstan)
fit <- stan(file="model_comb_v3.stan",
            data=local_env$data,
            verbose=FALSE,
            chains=1,
            iter=60,
            warmup=30,
            cores=1,
            refresh=10)

# Inspect: lambda_a_eff for clean rows should be pinned (zero variance)
draws <- as.array(fit, pars="lambda_a_eff")
sample_clean <- local_env$clean_idx[1:min(5, local_env$n_clean)]
for (i in sample_clean) {
  v <- draws[, , i]
  cat(sprintf("  row %d (clean): lambda_a_eff sd=%.6e  expected log(y_a+10)=%.4f  observed=%.4f\n",
              i, sd(v), log(local_env$y_a_stan[i] + 10), v[1]))
}
cat("\nv3 test fit: OK\n")
