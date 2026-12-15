#!/bin/bash

# --local_ram_resources=16384

bazel build --config=public_cache --jobs=8 \
  --repo_env=CC=/usr/bin/clang --repo_env=CXX=/usr/bin/clang++ \
  --override_repository=enzyme=/shared/Code/Enzyme/enzyme \
  :wheel
