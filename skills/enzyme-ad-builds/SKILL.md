---
name: enzyme-ad-builds
description: Use for Enzyme/Reactant C++ builds. Flags, presets, tests.
version: 1.0.0
author: Hermes Agent
license: MIT
metadata:
  hermes:
    tags: [enzyme, reactant, enzyme-jax, autodiff, cpp, clang, bazel, cmake]
    related_skills: [mlir-pass-development, test-driven-development, systematic-debugging]
---

# Enzyme/Reactant C++ builds

## When to Use

Building or testing a C++ target with EnzymeAD/Reactant, Enzyme-JAX, or plain Enzyme; wiring those compilers into CMake/Make; or verifying that a C++ -> MLIR -> native compile actually happened. Also use when a build must run without a GPU/XLA runtime.

Use this skill for C++ projects compiled by the EnzymeAD stack: Reactant/Enzyme-JAX (C++ -> MLIR -> native object) or plain Enzyme (clang plugin for `__enzyme_autodiff`). Always verify the compiler path actually ran and execute the result; a clean compile alone proves neither.

## 1. Locate the toolchain

Prefer existing sibling checkouts/builds over rebuilding. In the standard `Code/` layout:

| Component | Usual path |
|-----------|------------|
| Reactant driver | `Reactant/enzyme/bazel-bin/reactant-clang` |
| Reactant builtin headers | `Reactant/enzyme/bazel-bin/reactant-clang-resource` |
| Reactant plugin | `Reactant/enzyme/bazel-bin/libClangReactant-<major>.so` |
| Enzyme-JAX raising library | `Enzyme-JAX/bazel-bin/libRaise.so` |
| Plain Enzyme plugin | `Enzyme/enzyme/build/Enzyme/ClangEnzyme-<major>.so` |
| Matching host clang | `llvm-<version>/bin/clang++` |

Check `git status` before modifying a checkout; leave existing local overrides and Bazel output symlinks alone.

For Reactant, build only the needed targets from `Reactant/enzyme`:

```sh
bazel build -c opt //:reactant-clang //:reactant-clang-resource //:ClangReactantPlugin
```

`reactant-clang` statically links Reactant's pass and Enzyme-JAX's `RaiseLib`, so it needs neither `-fplugin` nor `-raising-plugin-path`.

## 2. Compile with Reactant

```sh
reactant-clang -O2 \
  -resource-dir=Reactant/enzyme/bazel-bin/reactant-clang-resource \
  -mllvm -reactant-backend=cpu \
  -c src/square.cpp -o square.o
```

- `-resource-dir` is required for any TU that includes standard headers; without it the driver cannot find `stddef.h`. Pass it at link time too.
- `-mllvm -reactant-backend=cpu` overrides the default `cuda` backend and emits a plain host object. Use `xla-cpu`/`xla-gpu` only when the Reactant runtime (`ReactantExtra`) is part of the plan; the driver prints `note: you need to add -lReactantExtra` for `xla` backends.
- Use `-O1` or higher; Reactant registers its pass in the optimizer pipeline.
- Expect stderr noise: `parse args action`, `registering reactant`, and `Linking two modules of different data layouts` are normal, not failures.
- To make the driver act as plain clang, use `DISABLE_REACTANT=1` (or `-mllvm -disable-reactant`). A bare `-disable-reactant` is reported as unused and the Reactant pass still runs.
- No `extern "C"` is needed for C++ callers. Enzyme's own `enzyme/utils` declares the intrinsic as `template<typename Return, typename... T> Return __enzyme_autodiff(T...);`; a direct call such as `__enzyme_autodiff<double>(reinterpret_cast<void *>(&square<double>), x)` works with both Reactant and plain Enzyme, and the differentiated function keeps C++ linkage.
- Enzyme's higher-level `<enzyme/enzyme>` convenience wrapper works with the plain Enzyme plugin but crashes the current Reactant build in `ReactantNewPM`; use the direct template intrinsic when the same source must build with both backends.

## 3. Verify the compiler path

- Run the binary and check a numeric result. In CTest use both a nonzero exit on mismatch and `PASS_REGULAR_EXPRESSION`.
- To inspect MLIR, set `EXPORT_REACTANT=1` on a `-c` compile. Reactant writes `<output>.mlir`; confirm the expected op (e.g. `arith.mulf` for `x * x`).
- Do not use `-reactant-export-mlir-only` in a clang compile: it returns MLIR text where the driver expects LLVM IR and exits 1.

### Whole-application caveat (KHARMA)

Reactant's clang frontend accepts large C++ codebases, but the MLIR round trip is
not transparent for every construct. A KHARMA probe using an existing
`compile_commands.json` compiled `geometry/sph2cart.cpp` and `flux/flux.cpp`
successfully, but `kharma/kharma.cpp` segfaulted in `ReactantNewPM`.

The `flux.cpp` object also failed to link: Reactant's round trip dropped the
`.init_array` COMDAT group membership that plain clang emits for an inline
static (`parthenon::Swarm::get_uid_`). The linker then reports
`relocation refers to a discarded section: .text.startup`. Compiling the same TU
with `DISABLE_REACTANT=1` preserves the group. Treat Reactant as a kernel/TU
tool until this is fixed, not a drop-in whole-KHARMA compiler. A mixed
GCC/Clang link also needs LLVM's `libomp` (`-lomp`), not GCC's `libgomp`, for
Reactant-compiled OpenMP code.

## 4. Compile with plain Enzyme

Use a clang whose major version matches the plugin:

```sh
llvm-22.1.8/bin/clang++ -O2 \
  -fplugin=Enzyme/enzyme/build/Enzyme/ClangEnzyme-22.so \
  src/square.cpp src/main.cpp -o square_example
```

- C++ does not get an implicit `__enzyme_autodiff` declaration from `enzyme/enzyme`; declare it in the TU:
  `extern "C" double __enzyme_autodiff(void *, ...);`
- The differentiated function must be defined in the same TU (or use LTO). Call `__enzyme_autodiff(reinterpret_cast<void *>(&f), x)`.
- Keep ordinary `x*x` code unconditional; gate the derivative source and its declaration behind a compile definition such as `EXAMPLE_WITH_ENZYME`.

## CMake pattern

- Select `CMAKE_CXX_COMPILER` before `project()`. Expose a backend cache string (`reactant`/`enzyme`) and set it in presets; let CMakeLists choose the compiler.
- Default toolchain paths relative to the project (`${CMAKE_CURRENT_SOURCE_DIR}/../Reactant/...`) and expose them as `CACHE FILEPATH`/`PATH` so other layouts can override them.
- Add `include(CTest)` and one test that runs the executable.
- Reactant's Bazel build does not install `ReactantConfig.cmake`; use direct compiler paths and flags unless Reactant was built and installed with CMake. Do not make `find_package(Reactant)` a prerequisite for a small example.

## Templates

- `templates/CMakeLists.txt` + `templates/CMakePresets.json` — backend-selecting CMake skeleton with CTest.
- `templates/main.cpp`, `templates/square.cpp`, `templates/square.hpp` — the trivial `x*x` operation, with an optional Enzyme derivative check.
