Cora's personal documentation for Enzyme tooling.

Written by a human^TM

Statements I'm unsure of get (?), but statements without that may also be wrong.

## Structure and purpose

[`Enzyme`](https://github.com/EnzymeAD/Enzyme) performs autodifferentiation (AD) on LLVM's intermediate representation (IR) or on the Multi-Level Intermediate Representation (MLIR).  This allows differentiating anything LLVM can compile, like C++, Julia, Fortran, etc.

Differentiating the IR also allows the AD pass to use optimized code (and then re-optimizing the results), rather than trying to guess about optimizations statically or require language-level hooks.  However, it requires guessing at things like loop structures and types.  Generally this is pretty easy, but there are limitations around runtime-defined code of course (no `dlopen()`).

Paper [here](https://arxiv.org/pdf/2010.01709)

[`Enzyme-JAX`](https://github.com/EnzymeAD/Enzyme-JAX) (misnomer; not just JAX bindings but general raising & lowering of MLIR from LLVM IR or frontends) broadens the available optimizations by operating on many different levels ("dialects") of MLIR. Several different high-level constructs (e.g., MPI) are represented in an extended version of "Stable HLO" or "CHLO," the highest level used.  The power of the multi-level representation is being able to DAG/optimize everything it can represent, then lower the whole result back to machine code for some platform.  Optimizations like auto-parallelization and automatic memory distribution (or at least, scheduling of said) become much more possible than the old failed source-to-source or run-time solutions.

The historical naming of Enzyme-JAX comes from a dependency on JAX's XLA compiler, which is LLVM-based (?) and good at generating backend code for GPU, CPU, TPU, etc. under a unified framework.  Otherwise you're stuck using LLVM's native support for emitting PTX, which sucks (?).  There are also JAX bindings still in there somewhere (the idea of which is "let's use some arbitrary program, optimized and AD'd, as part of the cost function in JAX-based training).

## Build

Enzyme-JAX uses Bazel to build, but you want specifically [Bazelisk](https://github.com/bazelbuild/bazelisk), which is a wrapper to auto-download and use the correct version of Bazel.  You will also need [Buildifier](https://github.com/bazel-contrib/buildtools).  The file `install-bazel.sh` in the repo puts binaries for linux-amd64 in `~/bin/`.

The minimal build target is the optimization pass binary, `enzymexlamlir-opt`.  In Bazel's notation, `//:enzymexlamlir-opt`.

The testing target `//tests/...` runs all tests, which include GPU-based runs -- `//test/lit_tests/...` runs just the main tests, which use [`lit`](https://llvm.org/docs/CommandGuide/lit.html) and [`FileCheck'](https://llvm.org/docs/CommandGuide/FileCheck.html) to e.g. generate a lowered snippet of MLIR from a higher-level one, and check the result against a pattern.

