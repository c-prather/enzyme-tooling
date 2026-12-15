# Enzyme-JAX Bazel build and test recipe

Paths assume `~/Code/Enzyme-JAX` and a local Enzyme checkout at `~/Code/Enzyme`.

## Build the opt tool

```sh
cd ~/Code/Enzyme-JAX
/home/legion/.local/bin/bazel build \
  --config=public_cache --jobs=16 --local_ram_resources=28672 \
  --repo_env=CC=/usr/bin/clang --repo_env=CXX=/usr/bin/clang++ \
  --override_repository=enzyme=/home/legion/Code/Enzyme/enzyme \
  //:enzymexlamlir-opt
```

- `--override_repository=enzyme=...` builds against the local Enzyme checkout instead of the fetched repo.
- `--repo_env=CC/CXX` selects clang for the hermetic build.
- Redirect long build output to a log and grep for `error:` on failure.

## Test

```sh
# One lit test
/home/legion/.local/bin/bazel test [same flags] //test/lit_tests:lower_bessel.mlir.test

# Full lit suite
/home/legion/.local/bin/bazel test [same flags] //test/lit_tests:all

# Python/FFI tests
/home/legion/.local/bin/bazel test [same flags] //test:test //test:testffi
```

`test/lit_tests/BUILD` globs `**/*.mlir`, so each new `.mlir` file automatically becomes a `:<filename>.mlir.test` target. Prefer targeted tests while iterating, then run `//test/lit_tests:all` before reporting results.