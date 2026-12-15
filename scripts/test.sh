#!/bin/bash

bazel test //test/... --config=public_cache --jobs=16 \
  --repo_env=CC=/usr/bin/clang --repo_env=CXX=/usr/bin/clang++ \
  --override_repository=enzyme=/shared/Code/Enzyme/enzyme \
  :wheel
