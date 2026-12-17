#!/usr/bin/env bash
# Build Enzyme-JAX on node-local storage.  Add Slurm directives above, if desired.
set -euo pipefail

# ---- User configuration -----------------------------------------------------
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
SOURCE_DIR="${SOURCE_DIR:-${SCRIPT_DIR}}"
ENZYME_SOURCE_DIR="${ENZYME_SOURCE_DIR:-$(dirname -- "${SCRIPT_DIR}")/Enzyme/enzyme}"
LOCAL_ROOT="${LOCAL_ROOT:-/dev/shm/enzyme-jax-${USER:-$(id -u)}-fast}"
OUTPUT_DIR="${OUTPUT_DIR:-${SCRIPT_DIR}/local-build-output}"
BUILD_ARCHIVE="${BUILD_ARCHIVE:-${SCRIPT_DIR}/enzyme-jax-bazel-build.tar.xz}"

# Staging/build controls (this is the experimental fast variant).
MODE="${MODE:-auto}"                  # auto | new | recompile
CLEAN="${CLEAN:-0}"                   # 1: move old LOCAL_ROOT aside, delete async
CLEAN_BLOCKING="${CLEAN_BLOCKING:-0}" # 1: wait for the async delete (benchmarking)
SKIP_BUILD="${SKIP_BUILD:-0}"         # 1: stage only, do not invoke Bazel
RESTORE="${RESTORE:-auto}"            # auto: restore only for a new root; 0/1 to force
ENZYME_TRACKED_ONLY="${ENZYME_TRACKED_ONLY:-1}"  # avoid untracked junk in enzyme/
RESTORE_EXCLUDE_EXECROOT="${RESTORE_EXCLUDE_EXECROOT:-1}"  # skip workspace outputs
SKIP_ARCHIVE="${SKIP_ARCHIVE:-0}"     # 1: skip archive creation (testing)

# TODO default to Slurm env/properties?
NPROC=$(nproc)
XZ_THREADS="${XZ_THREADS:-16}"       # Threads for xz compression.
XZ_DECOMPRESS_THREADS="${XZ_DECOMPRESS_THREADS:-0}"  # 0 = all cores; much faster here.
BAZEL_JOBS="${BAZEL_JOBS:-${NPROC}}"
BAZEL_MEMORY_MB="${BAZEL_MEMORY_MB:-512000}"
BAZELISK="${BAZELISK:-bazelisk}"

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
remove_tree() {
    # rm -rf is pathologically slow on this tmpfs for the Bazel output base
    # (hundreds of thousands of files); find -delete is ~50x faster.
    local p
    for p in "$@"; do
        [[ -e "$p" || -L "$p" ]] || continue
        find "$p" -depth -delete
    done
}

[[ -d "${SOURCE_DIR}" ]] || die "SOURCE_DIR does not exist: ${SOURCE_DIR}"
[[ -f "${SOURCE_DIR}/WORKSPACE" ]] || die "No WORKSPACE in ${SOURCE_DIR}"
command -v "${BAZELISK}" >/dev/null 2>&1 || die "bazelisk not found: ${BAZELISK}"
command -v rsync >/dev/null 2>&1 || die "rsync is required"
# TODO check BAZEL_MEMORY_MB if reintroduced
for n in XZ_THREADS BAZEL_JOBS BAZEL_MEMORY_MB; do
    [[ "${!n}" =~ ^[1-9][0-9]*$ ]] || die "${n} must be a positive integer"
done

mkdir -p -- "${LOCAL_ROOT}" "${OUTPUT_DIR}" "$(dirname -- "${BUILD_ARCHIVE}")"

# Prevent two jobs on this node from sharing the same Bazel output base.  Keep
# the lock outside LOCAL_ROOT: the directory may be moved/deleted below, and
# unlinking a held lock file would let a second job create an independent lock.
exec 9>"${LOCAL_ROOT}.lock"
flock -x 9

if [[ "${CLEAN}" == 1 && -d "${LOCAL_ROOT}" ]]; then
    trash="${LOCAL_ROOT}.trash.$(date +%s).$$"
    log "Moving old ${LOCAL_ROOT} aside to ${trash}"
    mv -- "${LOCAL_ROOT}" "${trash}"
    mkdir -p -- "${LOCAL_ROOT}"
    if [[ "${CLEAN_BLOCKING}" == 1 ]]; then
        log "Deleting ${trash}"
        remove_tree "${trash}"
    else
        log "Deleting ${trash} in background"
        nohup bash -c 'find "$1" -depth -delete' _ "${trash}" >/dev/null 2>&1 &
    fi
fi

if [[ "${MODE}" == auto ]]; then
    if [[ -f "${LOCAL_SOURCE}/WORKSPACE" && -d "${LOCAL_BAZEL_ROOT}" ]]; then
        MODE=recompile
    else
        MODE=new
    fi
fi
log "Staging mode: ${MODE}"
mkdir -p -- "${LOCAL_SOURCE}" "${LOCAL_ENZYME}" "${LOCAL_TOOLCHAIN}" \
    "${LOCAL_BAZEL_ROOT}" "${LOCAL_BAZELISK_HOME}" "${LOCAL_WHEEL_DIR}"

# Copy only files git would ship, avoiding untracked junk in the source dirs.
# Enzyme-JAX: include untracked-but-not-ignored files (build_local*.sh etc).
# Enzyme: tracked files only (its enzyme/ dir has accumulated home-dir junk).
stage_source_full() {
    remove_tree "${LOCAL_SOURCE}" "${LOCAL_ENZYME}"
    mkdir -p -- "${LOCAL_SOURCE}" "${LOCAL_ENZYME}"
    git -C "${SOURCE_DIR}" ls-files -co --exclude-standard -z \
        | tar -C "${SOURCE_DIR}" --null \
            --exclude='local-build-output' \
            --exclude='enzyme-jax-bazel-build.tar.xz' \
            --files-from=- -cf - \
        | tar -C "${LOCAL_SOURCE}" -xf -
    if [[ -d "${ENZYME_SOURCE_DIR}" ]]; then
        if [[ "${ENZYME_TRACKED_ONLY}" == 1 ]]; then
            git -C "${ENZYME_SOURCE_DIR}" ls-files -z \
                | tar -C "${ENZYME_SOURCE_DIR}" --null --files-from=- -cf - \
                | tar -C "${LOCAL_ENZYME}" -xf -
        else
            tar -C "${ENZYME_SOURCE_DIR}" \
                --exclude=.git --exclude=build --exclude=Code --exclude=.cache \
                --exclude='*.log' --exclude=bin --exclude=Analysis \
                -cf - . | tar -C "${LOCAL_ENZYME}" -xf -
        fi
    fi
}

stage_source_sync() {
    # Recompile path: only stat/copy files that changed (mtime-only).
    git -C "${SOURCE_DIR}" ls-files -co --exclude-standard -z \
        | rsync -a --delete --whole-file --ignore-size --from0 \
            --exclude='local-build-output/' \
            --exclude='enzyme-jax-bazel-build.tar.xz' \
            --files-from=- "${SOURCE_DIR}/" "${LOCAL_SOURCE}/"
    if [[ -d "${ENZYME_SOURCE_DIR}" ]]; then
        if [[ "${ENZYME_TRACKED_ONLY}" == 1 ]]; then
            git -C "${ENZYME_SOURCE_DIR}" ls-files -z \
                | rsync -a --delete --whole-file --ignore-size --from0 \
                    --files-from=- "${ENZYME_SOURCE_DIR}/" "${LOCAL_ENZYME}/"
        else
            rsync -a --delete --whole-file --ignore-size \
                --exclude=.git --exclude=build --exclude=Code --exclude=.cache \
                --exclude='*.log' --exclude=bin --exclude=Analysis \
                "${ENZYME_SOURCE_DIR}/" "${LOCAL_ENZYME}/"
        fi
    fi
}

# Restore the Bazel output base/cache.  Stream straight from NFS to tmpfs; the
# old script first copied the 1.7 GB archive into tmpfs, which is wasted I/O.
# Run this in parallel with source staging.
restore_pid=
if [[ "${RESTORE}" != 0 && ( "${MODE}" == new || "${RESTORE}" == 1 ) ]]; then
    if [[ -f "${BUILD_ARCHIVE}" ]]; then
        log "Restoring build cache from ${BUILD_ARCHIVE}"
        tar_args=(--warning=no-timestamp)
        if [[ "${RESTORE_EXCLUDE_EXECROOT}" == 1 ]]; then
            # The output base is shared across workspaces; execroot holds
            # workspace-specific outputs (often ~1M files) and is not useful
            # in a fresh job.  Keep external repos, action cache, install.
            tar_args+=(--exclude='bazel/*/execroot' --exclude='bazel/*/execroot/*')
        fi
        ( xz -T"${XZ_DECOMPRESS_THREADS}" -dc "${BUILD_ARCHIVE}" \
            | tar "${tar_args[@]}" -C "${LOCAL_ROOT}" -xf - ) &
        restore_pid=$!
    else
        log "No existing build archive; starting with an empty Bazel cache"
    fi
fi

if [[ "${MODE}" == new ]]; then
    stage_source_full
else
    stage_source_sync
fi

if [[ -n "${restore_pid}" ]]; then
    wait "${restore_pid}" || die "Failed to restore build cache"
fi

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
    BAZEL_ARGS+=(--override_repository=enzyme="${LOCAL_ENZYME}")
fi

mkdir -p -- "${LOCAL_BAZEL_ROOT}" "${LOCAL_BAZELISK_HOME}" "${LOCAL_WHEEL_DIR}"
export BAZELISK_HOME="${LOCAL_BAZELISK_HOME}"
bazel() {
    "${BAZELISK}" --output_user_root="${LOCAL_BAZEL_ROOT}" "$@"
}

if [[ "${SKIP_BUILD}" == 1 ]]; then
    log "Staging complete (SKIP_BUILD=1); not invoking Bazel"
    exit 0
fi

cd -- "${LOCAL_SOURCE}"
log "Building with ${BAZEL_JOBS} jobs in ${PWD}"

bazel build \
    "${BAZEL_ARGS[@]}" \
    --jobs="${BAZEL_JOBS}" \
    --local_resources=cpu="${BAZEL_JOBS}" \
    --local_resources=memory="${BAZEL_MEMORY_MB}" \
    --sandbox_debug --verbose_failures \
    :wheel

# //:enzymexlamlir-opt
# Locate the wheel through Bazel's convenience symlink.
shopt -s nullglob
wheels=("${LOCAL_SOURCE}"/bazel-bin/enzyme_ad-*.whl)
shopt -u nullglob
((${#wheels[@]} > 0)) || die "Build completed but no wheel was found"
cp -- "${wheels[@]}" "${LOCAL_WHEEL_DIR}/"

# Flush Bazel's state before archiving, then write the archive atomically.
(
    cd -- "${LOCAL_SOURCE}"
    bazel shutdown
)
if [[ "${SKIP_ARCHIVE}" != 1 ]]; then
    log "Creating build cache archive"
    # The sandbox's inaccessibleHelper{Dir,File} are mode 000 and only exist to
    # test sandboxing; excluding the whole per-output-base sandbox dir avoids
    # spurious tar failures (and keeps the archive smaller).  execroot holds
    # workspace-specific outputs (often ~1M files), so leave it out too.
    tar -C "${LOCAL_ROOT}" \
        --warning=no-timestamp \
        --exclude='bazel/*/sandbox' \
        --exclude='*/inaccessibleHelper*' \
        --exclude='bazel/*/execroot' \
        --exclude='bazel/*/execroot/*' \
        -cf - bazel bazelisk \
        | xz -T"${XZ_THREADS}" -z >"${LOCAL_CACHE_ARCHIVE}.new"
    mv -f -- "${LOCAL_CACHE_ARCHIVE}.new" "${LOCAL_CACHE_ARCHIVE}"
else
    log "Skipping build cache archive (SKIP_ARCHIVE=1)"
fi

log "Copying artifacts to ${OUTPUT_DIR}"
# Wheels are copied out of Bazel read-only; replace any previous artifact
# rather than failing to open it for writing.
cp --remove-destination -- "${LOCAL_WHEEL_DIR}/"*.whl "${OUTPUT_DIR}/"
if [[ "${SKIP_ARCHIVE}" != 1 ]]; then
    cp --remove-destination -- "${LOCAL_CACHE_ARCHIVE}" "${BUILD_ARCHIVE}"
fi
printf 'Wheel(s):\n'
printf '  %s\n' "${OUTPUT_DIR}/"*.whl
if [[ "${SKIP_ARCHIVE}" != 1 ]]; then
    printf 'Build archive: %s\n' "${BUILD_ARCHIVE}"
fi
