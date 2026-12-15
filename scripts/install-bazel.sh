#!/bin/bash

ARCH="amd64"
BAZEL_URL="https://github.com/bazelbuild/bazelisk/releases/download/v1.31.0/bazelisk-linux-${ARCH}"
BUILDIFIER_URL"https://github.com/bazel-contrib/buildtools/releases/download/v10.3.0/buildifier-linux-${ARCH}"

cd bin
wget $BAZEL_URL
mv bazelisk-linux-${ARCH} bazel
chmod +x bazel
wget $BUILDIFIER_URL
mv buildifier-linux-${ARCH} buildifier
chmod +x buildifier
