#!/usr/bin/env bash
# Build or test Enzyme-JAX on node-local storage.  Add Slurm directives above,
# if desired.
#
# Usage:
#   ./build_local.sh                         # bazel build :wheel
#   ./build_local.sh //:enzymexlamlir-opt    # bazel build an arbitrary target
#   ./build_local.sh test //test/lit_tests/...
#   ./build_local.sh build //foo //bar       # multiple targets
#
# Useful environment overrides:
#   SOURCE_DIR, ENZYME_SOURCE_DIR, LOCAL_ROOT, OUTPUT_DIR, BUILD_ARCHIVE
#   BAZEL_COMMAND=build|test|run|coverage (default: build)
#   REUSE_LOCAL_CACHE=1  Reuse an existing node-local Bazel output base without
#                        wiping it or restoring BUILD_ARCHIVE first.
#   SKIP_ARCHIVE=1       Do not write BUILD_ARCHIVE after the Bazel command.
#   BAZEL_DEBUG=1        Add --sandbox_debug (very verbose).
set -euo pipefail

usage() {
    sed -n '2,20p' "${BASH_SOURCE[0]}" | sed -e 's/^# \{0,1\}//'
}

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
    usage
    exit 0
fi

# ---- User configuration -----------------------------------------------------
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
SOURCE_DIR="${SOURCE_DIR:-${SCRIPT_DIR}}"
ENZYME_SOURCE_DIR="${ENZYME_SOURCE_DIR:-$(dirname -- "${SCRIPT_DIR}")/Enzyme/enzyme}"
LOCAL_ROOT="${LOCAL_ROOT:-/dev/shm/enzyme-jax-${USER:-$(id -u)}}"
OUTPUT_DIR="${OUTPUT_DIR:-${SCRIPT_DIR}/local-build-output}"
if [[ -z "${BUILD_ARCHIVE:-}" ]]; then
    BUILD_ARCHIVE="${SCRIPT_DIR}/enzyme-jax-bazel-build.tar.xz"
    # Worktrees share the parent checkout's cache until they have their own.
    if [[ ! -f "${BUILD_ARCHIVE}" && -f "${SCRIPT_DIR}/../Enzyme-JAX/enzyme-jax-bazel-build.tar.xz" ]]; then
        BUILD_ARCHIVE="${SCRIPT_DIR}/../Enzyme-JAX/enzyme-jax-bazel-build.tar.xz"
    fi
fi

# TODO default to Slurm env/properties?
NPROC=$(nproc)
XZ_THREADS="${XZ_THREADS:-16}"       # Threads for both xz compression/decompression.
BAZEL_JOBS="${BAZEL_JOBS:-${NPROC}}"
BAZEL_MEMORY_MB="${BAZEL_MEMORY_MB:-512000}"
BAZELISK="${BAZELISK:-bazelisk}"
REUSE_LOCAL_CACHE="${REUSE_LOCAL_CACHE:-0}"
SKIP_ARCHIVE="${SKIP_ARCHIVE:-0}"
BAZEL_DEBUG="${BAZEL_DEBUG:-0}"

# Keep the same local paths between jobs: Bazel records paths in its output base.
LOCAL_SOURCE="${LOCAL_ROOT}/src/Enzyme-JAX"
LOCAL_ENZYME="${LOCAL_ROOT}/src/enzyme"
LOCAL_BAZEL_ROOT="${LOCAL_ROOT}/bazel"
LOCAL_BAZELISK_HOME="${LOCAL_ROOT}/bazelisk"
LOCAL_TOOLCHAIN="${LOCAL_ROOT}/toolchain"
LOCAL_CACHE_ARCHIVE="${LOCAL_ROOT}/build-cache.tar.xz"
LOCAL_WHEEL_DIR="${LOCAL_ROOT}/wheel"
# -----------------------------------------------------------------------------

log() { printf '\n==> %s\n' "$*" >&2; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

BAZEL_COMMAND="${BAZEL_COMMAND:-build}"
if [[ $# -gt 0 ]]; then
    case "$1" in
        build|test|run|coverage)
            BAZEL_COMMAND="$1"
            shift
            ;;
    esac
fi
TARGETS=("$@")
if ((${#TARGETS[@]} == 0)); then
    case "${BAZEL_COMMAND}" in
        build) TARGETS=(:wheel) ;;
        test)  TARGETS=(//...) ;;
        *)     die "A target is required for bazel ${BAZEL_COMMAND}" ;;
    esac
fi
case "${BAZEL_COMMAND}" in
    build|test|run|coverage) ;;
    *) die "Unsupported BAZEL_COMMAND: ${BAZEL_COMMAND}" ;;
esac

[[ -d "${SOURCE_DIR}" ]] || die "SOURCE_DIR does not exist: ${SOURCE_DIR}"
[[ -f "${SOURCE_DIR}/WORKSPACE" ]] || die "No WORKSPACE in ${SOURCE_DIR}"
command -v "${BAZELISK}" >/dev/null 2>&1 || die "bazelisk not found: ${BAZELISK}"
command -v rsync >/dev/null 2>&1 || die "rsync is required"
for n in XZ_THREADS BAZEL_JOBS BAZEL_MEMORY_MB; do
    [[ "${!n}" =~ ^[1-9][0-9]*$ ]] || die "${n} must be a positive integer"
done
for n in REUSE_LOCAL_CACHE SKIP_ARCHIVE BAZEL_DEBUG; do
    [[ "${!n}" == "0" || "${!n}" == "1" ]] || die "${n} must be 0 or 1"
done

mkdir -p -- "${LOCAL_ROOT}" "${OUTPUT_DIR}" "$(dirname -- "${BUILD_ARCHIVE}")"

# Prevent two jobs on this node from sharing the same Bazel output base.  Keep
# the lock outside LOCAL_ROOT: the directory may be wiped just below, and
# unlinking a held lock file would let a second job create an independent lock.
exec 9>"${LOCAL_ROOT}.lock"
flock -x 9

if [[ "${REUSE_LOCAL_CACHE}" == "1" && -d "${LOCAL_BAZEL_ROOT}" ]]; then
    log "Reusing node-local Bazel state in ${LOCAL_ROOT}"
else
    rm -rf "${LOCAL_ROOT}"
fi
mkdir -p -- "${LOCAL_SOURCE}" "${LOCAL_ENZYME}" "${LOCAL_TOOLCHAIN}"

log "Copying source to ${LOCAL_SOURCE}"
rsync -a --delete \
    --exclude='/.git/' \
    --exclude='/bazel*' \
    --exclude='/local-build-output/' \
    --exclude='/enzyme-jax-bazel-build.tar.xz' \
    --exclude='/build_local*.sh' \
    --exclude='/re_exec.sh' \
    "${SOURCE_DIR}/" "${LOCAL_SOURCE}/"

# Bazel 7.7.0's unix_cc_configure finds the linker by parsing the last line of
# `clang -v` stderr.  Clang 22 + GCC 15's crt objects make gold print
#   /usr/bin/ld.gold: warning: ...
# after the linker command, so Bazel records the linker as "/usr/bin/ld.gold:"
# (with the trailing colon) and every link fails with
#   clang-22: error: invalid linker name in argument '-fuse-ld=/usr/bin/ld.gold:'
# The flag is in the toolchain's link_flags, so --linkopt cannot override it,
# and for large links it lives in a @response file the compiler reads itself.
# Wrap clang and repair the flag both in argv and in response files.
cat >"${LOCAL_TOOLCHAIN}/clang" <<'WRAPPER'
#!/usr/bin/env bash
args=()
for arg in "$@"; do
    case "$arg" in
        -fuse-ld=/usr/bin/ld.gold:|-fuse-ld=/usr/bin/ld.gold)
            args+=("-fuse-ld=gold")
            ;;
        @*)
            f="${arg#@}"
            if [[ -f "$f" ]]; then
                tmp="$(mktemp "${TMPDIR:-/tmp}/clang-args.XXXXXX")" || exit 1
                sed -e 's|^-fuse-ld=/usr/bin/ld\.gold:$|-fuse-ld=gold|' \
                    -e 's|^-fuse-ld=/usr/bin/ld\.gold$|-fuse-ld=gold|' \
                    "$f" >"$tmp" || exit 1
                args+=("@$tmp")
            else
                args+=("$arg")
            fi
            ;;
        *)
            args+=("$arg")
            ;;
    esac
done
exec /usr/bin/clang-22 "${args[@]}"
WRAPPER
cat >"${LOCAL_TOOLCHAIN}/clang++" <<'WRAPPER'
#!/usr/bin/env bash
args=()
for arg in "$@"; do
    case "$arg" in
        -fuse-ld=/usr/bin/ld.gold:|-fuse-ld=/usr/bin/ld.gold)
            args+=("-fuse-ld=gold")
            ;;
        @*)
            f="${arg#@}"
            if [[ -f "$f" ]]; then
                tmp="$(mktemp "${TMPDIR:-/tmp}/clang-args.XXXXXX")" || exit 1
                sed -e 's|^-fuse-ld=/usr/bin/ld\.gold:$|-fuse-ld=gold|' \
                    -e 's|^-fuse-ld=/usr/bin/ld\.gold$|-fuse-ld=gold|' \
                    "$f" >"$tmp" || exit 1
                args+=("@$tmp")
            else
                args+=("$arg")
            fi
            ;;
        *)
            args+=("$arg")
            ;;
    esac
done
exec /usr/bin/clang++ "${args[@]}"
WRAPPER
chmod +x "${LOCAL_TOOLCHAIN}/clang" "${LOCAL_TOOLCHAIN}/clang++"

# Bazel args.  Clang is required: the system GCC 8.5 has no -std=c++20, and
# XLA passes clang-only sanitizer flags that GCC rejects.  Do not put two
# linker options in one --linkopt: Bazel passes the value as a single argv
# entry, which clang reads as one (invalid) linker name.
BAZEL_ARGS=(
    --config=public_cache
    --repo_env=HERMETIC_PYTHON_VERSION=3.12
    --repo_env=CC="${LOCAL_TOOLCHAIN}/clang"
    --repo_env=CXX="${LOCAL_TOOLCHAIN}/clang++"
    --linkopt=-fuse-ld=gold
)
if [[ -d "${ENZYME_SOURCE_DIR}" ]]; then
    # The cluster checkout can contain large untracked files unrelated to the
    # Enzyme build.  Copy tracked files when possible so those never end up in
    # the Bazel repository (or dominate the staging time).
    if git -C "${ENZYME_SOURCE_DIR}" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
        (cd -- "${ENZYME_SOURCE_DIR}" && git ls-files -z) \
            | rsync -a --delete --from0 --files-from=- \
                "${ENZYME_SOURCE_DIR}/" "${LOCAL_ENZYME}/"
    else
        rsync -a --delete \
            --exclude='/.git/' \
            --exclude='/build/' \
            --exclude='/bazel*' \
            "${ENZYME_SOURCE_DIR}/" "${LOCAL_ENZYME}/"
    fi
    BAZEL_ARGS+=(--override_repository=enzyme="${LOCAL_ENZYME}")
fi

# The archive contains Bazel's output user root (action/output caches) and
# Bazelisk's downloaded Bazel releases.  Restore it before invoking Bazel unless
# an existing node-local output base is being reused.
if [[ "${REUSE_LOCAL_CACHE}" == "1" && -d "${LOCAL_BAZEL_ROOT}" ]]; then
    :
elif [[ -f "${BUILD_ARCHIVE}" ]]; then
    log "Restoring build cache from ${BUILD_ARCHIVE}"
    cp -- "${BUILD_ARCHIVE}" "${LOCAL_CACHE_ARCHIVE}"
    xz -T"${XZ_THREADS}" -dc "${LOCAL_CACHE_ARCHIVE}" \
        | tar -xf - -C "${LOCAL_ROOT}"
else
    log "No existing build archive; starting with an empty Bazel cache"
fi
mkdir -p -- "${LOCAL_BAZEL_ROOT}" "${LOCAL_BAZELISK_HOME}" "${LOCAL_WHEEL_DIR}"

export BAZELISK_HOME="${LOCAL_BAZELISK_HOME}"
bazel() {
    "${BAZELISK}" --output_user_root="${LOCAL_BAZEL_ROOT}" "$@"
}

cd -- "${LOCAL_SOURCE}"
log "Running bazel ${BAZEL_COMMAND} ${TARGETS[*]} with ${BAZEL_JOBS} jobs in ${PWD}"

COMMAND_ARGS=(
    "${BAZEL_ARGS[@]}"
    --jobs="${BAZEL_JOBS}"
    --local_resources=cpu="${BAZEL_JOBS}"
    --local_resources=memory="${BAZEL_MEMORY_MB}"
    --verbose_failures
)
if [[ "${BAZEL_DEBUG}" == "1" ]]; then
    COMMAND_ARGS+=(--sandbox_debug)
fi
if [[ "${BAZEL_COMMAND}" == "test" ]]; then
    COMMAND_ARGS+=(--test_output=errors)
fi

set +e
bazel "${BAZEL_COMMAND}" "${COMMAND_ARGS[@]}" "${TARGETS[@]}"
status=$?
set -e

# Flush Bazel's state before archiving, then write the archive atomically.
(
    cd -- "${LOCAL_SOURCE}"
    bazel shutdown
) || true

if [[ "${SKIP_ARCHIVE}" == "1" ]]; then
    log "Skipping build cache archive"
elif [[ -f "${BUILD_ARCHIVE}" || "${status}" == "0" ]]; then
    log "Creating build cache archive"
    # The sandbox's inaccessibleHelper{Dir,File} are mode 000 and only exist to
    # test sandboxing; excluding the whole per-output-base sandbox dir avoids
    # spurious tar failures (and keeps the archive smaller).
    tar -C "${LOCAL_ROOT}" \
        --exclude='bazel/*/sandbox' \
        --exclude='*/inaccessibleHelper*' \
        -cf - bazel bazelisk \
        | xz -T"${XZ_THREADS}" -z >"${LOCAL_CACHE_ARCHIVE}.new"
    mv -f -- "${LOCAL_CACHE_ARCHIVE}.new" "${LOCAL_CACHE_ARCHIVE}"
    cp --remove-destination -- "${LOCAL_CACHE_ARCHIVE}" "${BUILD_ARCHIVE}"
    printf 'Build archive: %s\n' "${BUILD_ARCHIVE}"
fi

# A wheel is only an expected output for the wheel target; arbitrary Bazel
# targets (including lit tests) need not produce one.
want_wheel=0
for target in "${TARGETS[@]}"; do
    case "${target}" in
        :wheel|//:wheel) want_wheel=1 ;;
    esac
done
if [[ "${want_wheel}" == "1" ]]; then
    shopt -s nullglob
    wheels=("${LOCAL_SOURCE}"/bazel-bin/enzyme_ad-*.whl)
    shopt -u nullglob
    if ((${#wheels[@]} == 0)); then
        printf 'ERROR: Build completed but no wheel was found\n' >&2
        ((status == 0)) && status=1
    else
        # Wheels are copied out of Bazel read-only; replace any previous artifact
        # rather than failing to open it for writing.
        cp --remove-destination -- "${wheels[@]}" "${OUTPUT_DIR}/"
        printf 'Wheel(s):\n'
        printf '  %s\n' "${OUTPUT_DIR}/"*.whl
    fi
fi

log "bazel ${BAZEL_COMMAND} exited with status ${status}"
exit "${status}"