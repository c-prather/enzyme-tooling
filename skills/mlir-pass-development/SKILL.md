---
name: mlir-pass-development
description: Use for MLIR passes. Build, lit-test, check numerics.
version: 1.0.0
author: Hermes Agent
license: MIT
metadata:
  hermes:
    tags: [mlir, stablehlo, compiler, cpp, bazel, numerical-testing]
    related_skills: [test-driven-development, algorithm-port-audit, systematic-debugging]
---

# MLIR Pass Development

## When to Use

Adding or debugging C++ MLIR rewrite/lowering passes, especially StableHLO/CHLO-based passes in Enzyme-JAX. Also use when a feature branch is old enough that testing it on its original base would miss API drift in current `main`.

## Procedure

1. **Isolate the branch.** Fetch it and keep a pristine local copy. Merge it into a scratch integration branch based on current `main` and test that branch — build failures from API drift are part of the result. Commit fixes separately from the upstream branch; never push integration fixes without review.
2. **Build the smallest useful target first** (for Enzyme-JAX, `//:enzymexlamlir-opt`) before running tests. See `references/enzymejax-bazel.md` for the hermetic Bazel invocation and local Enzyme override.
3. **Write lit tests for structure and behavior.** Use one RUN line with FileCheck for the generated helper/call structure, and a separate numerical test that executes the lowered module. Do not make a test depend on `--enzyme-hlo-opt` constant-folding a private function containing a `stablehlo.while` — it generally will not.
4. **Validate numerics against a trusted reference** (SciPy, a paper, or a known-good implementation) across the parameter envelope: ordinary values, signed/non-integral parameters, zero, negative inputs, large order/argument where series and prefactors break, and every supported dtype. Mixed dtypes in one module must produce distinct helper symbols.
5. **Run the full lit suite and project test targets**, then report exact pass counts (e.g. `1764/1764`), not just "tests pass."
6. **Keep fixes minimal and local.** Prefer adapting the branch to current APIs over rewriting the algorithm; isolate any real algorithmic fix so it can be reviewed on its own.

## Pitfalls

- **`TypeRange`/`ValueRange` initialized from a braced list dangle.** `TypeRange types = {a, b};` points into a temporary initializer_list that dies at the end of the full expression; the corruption surfaces later as garbage block-argument types or a crash far from the cause. Store a `SmallVector<Type>`/`SmallVector<Value>` and pass that.
- **MLIR API drift:** `applyPatternsAndFoldGreedily` was removed; use `applyPatternsGreedily`. When a stale branch fails to compile, check the current MLIR headers before assuming the algorithm is wrong.
- **Generated helper symbols must include operand and result types.** A name keyed only by op silently reuses an f64 body for f32 (or another shape) and produces invalid IR. Mangle every operand/result type into the function name.
- **`stablehlo-translate --interpret` needs `--chlo-legalize-to-stablehlo` first** when the lowering emits CHLO ops such as `chlo.lgamma`; otherwise it fails with `Dialect 'chlo' not found for custom op`.
- **Use log-space prefactors for gamma/exponential terms.** `exp(lgamma(nu+1))` underflows to zero for large `|nu|` even when the final value is representable; combine exponents as `exp(nu*log(x/2) - lgamma(nu+1))`. Use the reflection formula for signed `Gamma` when the order is negative non-integral.
- **Size series iteration caps for the largest representable argument.** A cap that passes small-argument tests can be off by orders of magnitude at large argument.
- **Choose convergence epsilon by element type** (f64 ~1e-15, f32 ~1e-7, f16 ~1e-3, bf16 ~1e-2). A too-small epsilon makes low-precision types iterate to the cap.
- **Do not use optimizer constant propagation as numerical ground truth** for generated private functions with loops; execute the lowered module with the interpreter instead.

## References

- `references/enzymejax-bazel.md` — hermetic Bazel build/test commands, local Enzyme override, and lit target layout.
- `references/stablehlo-numerical-testing.md` — interpreter-based numerical lit-test recipe and FileCheck conventions.
- `templates/numerical-lit-test.mlir` — starter numerical lit test to copy and modify.