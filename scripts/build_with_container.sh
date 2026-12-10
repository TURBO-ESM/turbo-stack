#!/bin/bash
# Usage: ./scripts/build_with_container.sh [options]
#
# Build turbo-stack (+ the pFUnit unit tests, with --tests) for ONE infra backend
# in a container, so nothing but a container engine is needed on the host.
#
# The container member of the single-backend builder family; the siblings differ
# only in who supplies the toolchain and the upstream deps:
#
#   build_with_spack_env.sh               a Spack env you own
#   build_with_system_toolchain.sh        whatever is on your PATH
#   build_on_derecho.sh                   Derecho's Lmod modules
#   build_with_container.sh               the container image  (this file)
#
# Here the image does: ghcr.io/turbo-esm/turbo-stack/turbo-ci ships the compiler and
# the Layer 1 + Layer 2 deps (MPI, NetCDF, CMake, pFUnit, AMReX) prebuilt in a Spack
# env.  It mounts your checkout and runs build_with_spack_env.sh inside the
# image, which activates that env, builds the Layer-3 backend, then configures, builds
# and tests turbo-stack.  CI uses the same image and the same command, so a red box in
# cmake-build.yaml will often reproduce here -- a useful consequence, not a contract
# (CI checks its MOM6 branch out fresh; this builds the tree you hand it).  For both
# backends plus a verdict, use ./test_turbo_stack_with_container.sh.
#
# Swap a source the repo-wide way: export MOM6_ROOT, FMS_ROOT, TIM_ROOT or
# PROTOMOMXX_ROOT and that tree is mounted at its own path and built, on whatever
# branch it is checked out on.
# Everything else comes from the submodules, which the container does NOT fetch --
# initialize them first, as CI's checkout does.
#
# The container runs as YOU (--user), so what it writes to the bind mounts is already
# yours: no ownership repair, nothing undeletable after a killed run.  Skipped on a
# rootless engine, where container-root already maps to your uid.  A non-root uid
# cannot read the Spack package cache baked into the image's /root (mode 700), so a
# host dir is mounted as HOME to persist it -- without it Spack re-clones ~20k objects
# per run (TURBO_CI_HOME below).  Artifacts outlive the container: a later --shell
# re-enters the build tree, where `ctest --test-dir <dir>` re-runs the suite with no
# rebuild.  Pass the --build_dir the earlier run used; otherwise both take the default
# and only agree by accident.
#
# Each build dir also records the image that built it (deps/.turbo-ci-image).  When
# the image changes -- the default tag refreshes, --flavor names another, or --image
# names another -- the next run cleans first, as --from-scratch does: the old deps
# and CMake cache point at the old image's compiler and Spack stack.  A build dir is
# also keyed to its flavor by default (below), so routinely switching flavors does
# not force that rebuild on every run either.
#
# Options:
#   --infra FMS2|TIM    Infrastructure backend (default: TIM).  One per run.
#   --tests             Also build + run the pFUnit unit tests (default: off, as in
#                       every other builder).  CI always passes this.
#   --build_dir DIR     Build directory (default: $TURBO_STACK_ROOT/build/default for
#                       the default flavor, i.e. what CI uses; build/<flavor> for any
#                       other flavor, so switching flavors does not rebuild the last
#                       one's).  Deps land in $DIR/deps/.  A path outside the checkout
#                       is mounted in as well -- prefer one, so the container never
#                       writes into your clone.
#   --debug             Build with CMAKE_BUILD_TYPE=Debug (passed through)
#   --from-scratch      Delete the build's dependencies and turbo-stack build, then
#                       build everything again (passed through).  Implied when the
#                       image changed since the build dir was built (above).
#   --ninja             Use the Ninja generator (passed through)
#   --parallel N, -j N  Parallel build jobs, exported as CMAKE_BUILD_PARALLEL_LEVEL
#                       (CI sets 4).  Default: nproc.
#   --flavor NAME       turbo-ci image flavor (<compiler>-<mpi>, e.g. llvm-openmpi;
#                       default: gcc-openmpi) -- shorthand for
#                       --image ghcr.io/turbo-esm/turbo-stack/turbo-ci:NAME.  A flavor
#                       tag is MUTABLE and refreshed every run, like the default
#                       image; mutually exclusive with --image, which pins instead.
#   --image REF         Container image (default: the flavor tag above).
#                       `gcc-openmpi` is MUTABLE -- pin gcc-openmpi-<sha> to reproduce
#                       a specific CI run.  Naming an image also turns the default
#                       refresh off, so a pinned tag is used as-is.
#   --pull              Force a refresh even when an image was named.
#   --no-pull           Skip the refresh and use whatever is local.  The default image
#                       IS refreshed every run: `gcc-openmpi` is mutable, and a stale
#                       local copy silently builds against an out-of-date dependency
#                       stack.  A failed refresh warns and continues if the image is
#                       already present.
#   --shell             Start an interactive shell in the container, Spack env
#                       activated, instead of building.  Same mounts and environment.
#   --resolve-image     Do the preflight and image refresh a build would, print the
#                       image's ID and name on stdout, and exit without building.
#                       test_turbo_stack_with_container.sh uses it to run every
#                       backend on one image.
#   -h, --help          Print this usage text and exit.
#
# Configuration (env vars):
#   MOM6_ROOT / FMS_ROOT / TIM_ROOT / Build these trees instead of the submodules
#   PROTOMOMXX_ROOT
#   TURBO_CI_FLAVOR                   Default flavor (same as --flavor)
#   TURBO_CI_IMAGE                    Default image (same as --image; overrides the
#                                     built-in default; mutually exclusive with
#                                     TURBO_CI_FLAVOR / --flavor)
#   TURBO_CONTAINER_ENGINE            Container CLI (default: docker)
#   TURBO_CI_HOME                     Host dir mounted as the container's HOME, to
#                                     persist Spack's package cache across runs
#                                     (default: ${XDG_CACHE_HOME:-~/.cache}/turbo-ci-home)
#   CMAKE_BUILD_PARALLEL_LEVEL        Parallel jobs, when --parallel is not given
#
# Examples:
#   scripts/build_with_container.sh --infra TIM --tests             # pinned sources, TIM
#   MOM6_ROOT=~/projects/MOM6 \
#     scripts/build_with_container.sh --infra TIM --tests           # your MOM6, as checked out
#   scripts/build_with_container.sh --infra FMS2 --tests \
#       --build_dir /tmp/turbo-ci/fms2                          # keep the clone clean
#   scripts/build_with_container.sh --flavor llvm-openmpi --tests   # clang+flang, in build/llvm-openmpi
#   scripts/build_with_container.sh --shell                         # poke around inside

set -eo pipefail

# Source the shared library (defines the builder arg parser + helpers; no side
# effects).  This script lives in scripts/, so the library is the sibling lib/.
# shellcheck source=/dev/null
source "$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/lib/common.sh"

# Must match `container.image` in .github/workflows/cmake-build.yaml at its
# default `flavor` input (gcc-openmpi).
_default_flavor="gcc-openmpi"

# --- container-only options ----------------------------------------------------
# Pre-strip them before the common parser sees them (the shared
# turbo_parse_builder_args rejects unknown flags, by design -- same idiom as
# --recreate-spack-env in build_with_spack_env.sh).
_image="${TURBO_CI_IMAGE:-}"
_flavor="${TURBO_CI_FLAVOR:-}"
_engine="${TURBO_CONTAINER_ENGINE:-docker}"
# Refresh the default image by default: `gcc-openmpi` is a mutable tag, so a
# local copy goes stale silently and builds against an out-of-date dependency
# stack (this cost a round of confusion when a cached image predated a spack.yaml
# spec).  An image named explicitly is left alone -- naming one is how you ask
# for a specific thing, including an older one.  A flavor is left mutable, same as
# the default: it is still a bare <compiler>-<mpi> tag, just not THE default one.
# `_pull` unset means "not asked for either way", resolved after parsing.
_pull=""
[[ -n "${TURBO_CI_IMAGE:-}" ]] && _pull=false
_shell=false
_resolve=false
_args=()
while [[ $# -gt 0 ]]; do
    case "$1" in
        --image)         _turbo_opt_needs_value "$1" "$#" || exit 1; _image="$2"
                         [[ -z "$_pull" ]] && _pull=false; shift 2 ;;
        --flavor)        _turbo_opt_needs_value "$1" "$#" || exit 1; _flavor="$2"; shift 2 ;;
        --pull)          _pull=true; shift ;;
        --no-pull)       _pull=false; shift ;;
        --shell)         _shell=true; shift ;;
        --resolve-image) _resolve=true; shift ;;
        *)               _args+=("$1"); shift ;;
    esac
done
: "${_pull:=true}"   # no --pull/--no-pull and no named image: refresh

# --flavor is shorthand for --image ghcr.io/turbo-esm/turbo-stack/turbo-ci:<flavor>;
# combined with --image they could name two different images, so refuse rather than
# pick one silently.
if [[ -n "$_image" && -n "$_flavor" ]]; then
    echo "Error: --image and --flavor (or \$TURBO_CI_IMAGE / \$TURBO_CI_FLAVOR) are mutually exclusive." >&2
    exit 1
fi
_flavor="${_flavor:-$_default_flavor}"
[[ -n "$_image" ]] || _image="ghcr.io/turbo-esm/turbo-stack/turbo-ci:$_flavor"

# --resolve-image answers in one line on stdout, for the caller to capture, while
# everything else this run prints (the pull's progress included) still reaches the
# terminal.  So stdout goes to stderr from here on, and fd 3 keeps the original.
[[ "$_resolve" == true ]] && exec 3>&1 1>&2

# Everything else is the standard builder vocabulary (--infra/--tests/--build_dir/
# --debug/--from-scratch/--ninja/--parallel/--help), validated once, in one place, and
# forwarded verbatim to the builder inside the container.
turbo_parse_builder_args "${_args[@]}"
turbo_resolve_stack_root

# One build directory per flavor, so switching flavors does not force the
# from-scratch rebuild the stale-image check below would otherwise trigger on
# every run.  The default flavor keeps the plain build/default layout untouched
# (an explicit --build_dir always wins, same as every other builder) -- that is
# what CI and existing local trees already use.  Skipped for --resolve-image: that
# call never builds anything, so this would just mkdir a throwaway directory in the
# checkout (failing outright on a read-only one) for a path the caller discards --
# the real backend runs get their own --build_dir separately.
if [[ "$_resolve" != true && -z "$TURBO_B_BUILD_DIR" && "$_flavor" != "$_default_flavor" ]]; then
    TURBO_B_BUILD_DIR="$TURBO_STACK_ROOT/build/$_flavor"
fi

command -v "$_engine" >/dev/null 2>&1 || {
    echo "Error: container engine '$_engine' is not on PATH." >&2
    echo "       Install docker, or point \$TURBO_CONTAINER_ENGINE at another CLI." >&2
    exit 1
}

# --- image ---------------------------------------------------------------------
# The image is private (TURBO-ESM policy), so a pull needs a one-time login; see
# docker/README.md.  A locally built tag works too, via --image.  Called late, so a
# missing submodule fails before a multi-GB pull rather than after it.
_ensure_image() {
    local have=false
    "$_engine" image inspect "$_image" >/dev/null 2>&1 && have=true
    [[ "$_pull" == true || "$have" == false ]] || return 0
    echo "[ci-container] pulling $_image"
    # The image is published for linux/amd64 only.  Without --platform an Arm host
    # (an Apple Silicon Mac) asks for an arm64 manifest, finds none, and fails
    # before emulation is ever tried.  Drop this once an arm64 image exists.
    "$_engine" pull --platform linux/amd64 "$_image" && return 0
    if [[ "$have" == true ]]; then
        echo "[ci-container] pull failed; continuing with the local copy of $_image" >&2
        return 0
    fi
    echo "Error: could not pull '$_image' and it is not present locally." >&2
    echo "       The package is private -- log in once with a token carrying" >&2
    echo "       read:packages, or build the image yourself (docker/README.md):" >&2
    echo "         echo \"\$GHCR_TOKEN\" | $_engine login ghcr.io -u <github-user> --password-stdin" >&2
    return 1
}

# --- mounts --------------------------------------------------------------------
# Mount the checkout at its OWN path: TURBO_STACK_ROOT then self-locates to the
# same value inside the container as out, so log lines, CMakeCache.txt entries and
# ctest paths are valid on both sides.
_mounts=(-v "$TURBO_STACK_ROOT:$TURBO_STACK_ROOT")
_notes=()

# In a git WORKTREE, .git is a file pointing at <main repo>/.git/worktrees/<name>,
# outside the checkout -- and the submodule gitdirs live under it too.  Without that
# directory every `git` call inside the container dies with "fatal: not a git
# repository", and build_dep cannot read the source SHA for its rebuild sentinel.
# Read-only: the build only reads SHAs.  A normal clone adds no mount at all.
_mount_git_dir() {   # <checkout>
    local git_dir
    git_dir=$(git -C "$1" rev-parse --git-common-dir 2>/dev/null) || return 0
    [[ "$git_dir" == /* && "$git_dir" != "$1"/* ]] || return 0
    git_dir=$(cd -P -- "$git_dir" && pwd)
    # Skip a git dir already covered by the checkout mount (a submodule's
    # .git/modules/..., say): a second read-only bind would shadow a writable one.
    [[ "$git_dir" != "$TURBO_STACK_ROOT" && "$git_dir" != "$TURBO_STACK_ROOT"/* ]] || return 0
    _mounts+=(-v "$git_dir:$git_dir:ro")
    _notes+=("$(printf '%-10s = %s' "git dir" "$git_dir") (read-only; $1 is a worktree)")
}
_mount_git_dir "$TURBO_STACK_ROOT"

# --- source overrides: build YOUR trees, not the pinned submodules -------------
# <NAME>_ROOT is the repo-wide way to swap a component's source: build_dep resolves
# it and the submodule guards stand down.  All that is needed here is visibility --
# mount the tree at its own path (read-write: git may refresh its index) and forward
# the variable, so the value means the same inside the container as out.
#
# PFUNIT_ROOT / AMREX_ROOT are NOT forwarded: the image supplies pFUnit and AMReX
# from its Spack env, so an override would silently have no effect.
_env=()
for _var in MOM6_ROOT FMS_ROOT TIM_ROOT PROTOMOMXX_ROOT; do
    _dir="${!_var}"
    [[ -n "$_dir" ]] || continue
    [[ -d "$_dir" ]] || {
        echo "Error: \$$_var is set to '$_dir', which is not a directory." >&2
        exit 1
    }
    _dir=$(cd -P -- "$_dir" && pwd)
    export "$_var=$_dir"
    _env+=(-e "$_var=$_dir")
    # The SOURCE bind is only needed for a tree outside the checkout; its git dir is
    # a separate question -- a worktree placed INSIDE the checkout still keeps .git
    # elsewhere, and build_dep reads the SHA with git.  So probe every override.
    if [[ "$_dir" != "$TURBO_STACK_ROOT" && "$_dir" != "$TURBO_STACK_ROOT"/* ]]; then
        _mounts+=(-v "$_dir:$_dir")
    fi
    _mount_git_dir "$_dir"
    _notes+=("$(printf '%-10s = %s (%s)' "${_var%_ROOT}" "$_dir" \
        "$(git -C "$_dir" rev-parse --abbrev-ref HEAD 2>/dev/null || echo 'not a git tree')")")
done

# MOM6 is the one source consumed as source rather than built as a dep, and its
# top-level CMakeLists hard-fails without its pkg/ submodules; catch it here rather
# than 20 minutes into a container build.  It probes the same two files MOM6 does,
# so it fails exactly when MOM6 would -- a tree exported without .git metadata
# passes.  CI gets them via submodules:recursive.
_check_mom6_tree() {   # <mom6 tree>
    [[ -f "$1/CMakeLists.txt" ]] || {
        echo "Error: '$1' has no CMakeLists.txt -- that is not a MOM6 checkout" >&2
        echo "       with the CMake build system (not every MOM6 branch has it)." >&2
        exit 1
    }
    local _f
    for _f in pkg/CVMix-src/src/shared/cvmix_kinds_and_types.F90 \
              pkg/GSW-Fortran/modules/gsw_mod_kinds.f90; do
        [[ -e "$1/$_f" ]] || {
            echo "Error: $1 is missing $_f -- MOM6's pkg/CVMix-src and" >&2
            echo "       pkg/GSW-Fortran submodules are not initialized:" >&2
            echo "       git -C \"$1\" submodule update --init --recursive" >&2
            exit 1
        }
    done
}
if [[ -n "$MOM6_ROOT" ]]; then
    _check_mom6_tree "$MOM6_ROOT"
fi

# --- build dir, and the artifacts handed back afterwards -----------------------
_build_dir=""
if [[ -n "$TURBO_B_BUILD_DIR" ]]; then
    mkdir -p "$TURBO_B_BUILD_DIR"
    # Normalize: the mount needs an absolute path, and forwarding the same absolute
    # path keeps host and container in agreement.
    _build_dir=$(cd -P -- "$TURBO_B_BUILD_DIR" && pwd)
    if [[ "$_build_dir" != "$TURBO_STACK_ROOT" && "$_build_dir" != "$TURBO_STACK_ROOT"/* ]]; then
        _mounts+=(-v "$_build_dir:$_build_dir")
    fi
    _artifacts=("$_build_dir")
else
    # CI's layout: both land inside the checkout (see build_turbo_stack.sh and
    # turbo_run_backend_builder for the defaults).
    _artifacts=("$TURBO_STACK_ROOT/build" "$TURBO_STACK_ROOT/deps")
fi

# --- run as you, not as root -------------------------------------------------
# Rootful engines default to uid 0, so bind-mounted artifacts come back root-owned
# and undeletable.  Running as the invoking uid avoids that at the source.
#
# EXCEPT on a rootless engine, where container-root is ALREADY your uid: --user there
# maps you to a subuid (1000 -> 100999, per /etc/subuid) that owns nothing, and the
# first write to a bind mount fails with "Permission denied".  So probe, and skip it.
# This is about the rootless MODE, not the CLI -- rootless docker maps uids the same
# way rootless podman does.
#
# Measured on rootless podman 4.9.3: predicate true, --infra TIM --tests exit 0,
# ctest 40/40, all 4068 artifacts owned by the invoking user; and the counterfactual,
# --user on podman, fails `touch` on the mounted build dir immediately.
_engine_is_rootless() {
    local info
    info=$("$_engine" info 2>/dev/null) || return 1
    # The engines disagree on spelling: podman says "rootless: true", docker prints a
    # BARE "rootless" line under Security Options, and `docker info --format` says
    # "name=rootless".  Only podman's is verified on real hardware.
    grep -qiE '^[[:space:]]*rootless[[:space:]]*$|rootless"?[: ]+true|name=rootless' <<<"$info"
}

_user=()
if _engine_is_rootless; then
    echo "[ci-container] rootless $_engine -- running as container root, which maps to your uid"
else
    _user=(--user "$(id -u):$(id -g)")
fi

# A non-root uid cannot read the Spack package cache baked into the image's /root
# (mode 700), so Spack re-clones its package repo (~20k objects) on every run.
# Mount a persistent host dir as HOME: the first run populates it (~100 MB), later
# runs start instantly.  HOME is set EXPLICITLY rather than left to a passwd lookup,
# so the uid need not exist in the image's /etc/passwd -- usually it does not.
_home_env=()
if [[ ${#_user[@]} -gt 0 ]]; then
    _ci_home="${TURBO_CI_HOME:-${XDG_CACHE_HOME:-$HOME/.cache}/turbo-ci-home}"
    mkdir -p "$_ci_home"
    _ci_home=$(cd -P -- "$_ci_home" && pwd)
    _mounts+=(-v "$_ci_home:$_ci_home")
    _home_env=(-e "HOME=$_ci_home")
    _notes+=("$(printf '%-10s = %s' "home" "$_ci_home") (Spack package cache, persists between runs)")
fi

# --- preflight: the submodules the container consumes but cannot fetch ---------
# Spack supplies Layers 1 + 2, so this is the same guard set as
# build_with_spack_env.sh: MOM6 + MARBL, plus the selected backend.  Each
# guard stands down for a component whose <NAME>_ROOT is set above.
turbo_guard_builder_submodules 3
# The pinned submodule needs the same check: the guard above proves only that
# submodules/MOM6 exists, and `submodule update --init` without --recursive leaves
# pkg/* empty -- otherwise found a multi-GB pull and a dep build later.  After the
# guard, so an uninitialized submodules/MOM6 reports itself.
if [[ -z "$MOM6_ROOT" ]]; then
    _check_mom6_tree "$TURBO_STACK_ROOT/submodules/MOM6"
fi
_ensure_image || exit 1
_engine_id=$("$_engine" image inspect --format '{{.Id}}' "$_image" 2>/dev/null) || _engine_id=""

# --resolve-image stops here, after the preflight and refresh a build gets, with what
# a build would launch: "<image ID> <image>".  The driver passes that ID to every
# backend's run (as TURBO_CI_IMAGE, so none refreshes), and all of them build in one
# image even if the tag moves in between.
if [[ "$_resolve" == true ]]; then
    [[ -n "$_engine_id" ]] || { echo "Error: cannot read the ID of image '$_image'." >&2; exit 1; }
    printf '%s %s\n' "$_engine_id" "$_image" >&3
    exit 0
fi

# --- artifacts left by a different image ---------------------------------------
# build_dep reuses an installed dep when its source, CMake args and install prefix
# match -- it does not see the compiler or the Spack stack that built it -- and the
# turbo-stack build's CMakeCache.txt pins the image's Spack paths.  So once the
# image changes (the default tag refreshes, or --image names another), the next run
# would reuse the old image's artifacts: at best a confusing failure, at worst a
# build that quietly mixes two toolchains.  Each
# build dir records the image that built it; when that differs, or a dir with
# artifacts has no record (built outside the container, or before this check),
# clean first, exactly as --from-scratch does.
#
# The two locations mirror turbo_run_backend_builder (deps) and build_turbo_stack.sh
# (the CMake build dir).  The record lives under deps/, so every entry point's
# --from-scratch, which removes that dir, removes the record with it.
if [[ -n "$_build_dir" ]]; then
    _deps_root="$_build_dir/deps";               _cmake_dir="$_build_dir"
else
    _deps_root="$TURBO_STACK_ROOT/deps/default"; _cmake_dir="$TURBO_STACK_ROOT/build/default"
fi
_record="$_deps_root/.turbo-ci-image"
_image_id="${_engine_id#sha256:}"   # docker prints the prefix, podman does not
_built_by="" _built_by_ref=""
if [[ -f "$_record" ]]; then
    read -r _built_by _built_by_ref <"$_record" || true
fi
_stale=false
if [[ -n "$_image_id" && "$_built_by" != "$_image_id" ]] &&
   [[ -d "$_deps_root" || -f "$_cmake_dir/CMakeCache.txt" ]]; then
    _stale=true
    if [[ -n "$_built_by" ]]; then
        _stale_why="was built with another image ($_built_by_ref, ${_built_by:0:12})"
    else
        _stale_why="has no record of the image that built it"
    fi
    if [[ "$_shell" == true ]]; then
        echo "[ci-container] warning: the build in $_cmake_dir $_stale_why;" >&2
        echo "[ci-container]          pass --from-scratch to the builder before reusing it." >&2
    elif [[ "$TURBO_B_CLEAN" != true ]]; then
        echo "[ci-container] the build in $_cmake_dir $_stale_why;"
        echo "[ci-container] rebuilding from scratch, as --from-scratch would"
        TURBO_B_CLEAN=true
    fi
fi

# --- environment ---------------------------------------------------------------
# The two settings cmake-build.yaml puts on the job; everything else the build needs
# (SPACK_ROOT, OMPI_ALLOW_RUN_AS_ROOT{,_CONFIRM}) is baked into the image.
# CMAKE_BUILD_PARALLEL_LEVEL is read natively by every `cmake --build` in the
# pipeline (deps + turbo-stack), so no per-call flag plumbing is needed.
_jobs="${TURBO_B_PARALLEL:-${CMAKE_BUILD_PARALLEL_LEVEL:-}}"
[[ -n "$_jobs" ]] || _jobs="$(command -v nproc >/dev/null 2>&1 && nproc || echo 4)"
_env+=(-e "CMAKE_BUILD_PARALLEL_LEVEL=$_jobs")
# The pFUnit suites run `mpirun -np 4` (@test(npes=[1,2,4])); OpenMPI 5's PRRTE
# refuses to launch that on a host with fewer slots.  Harmless on a big machine.
_env+=(-e "PRTE_MCA_rmaps_default_mapping_policy=${PRTE_MCA_rmaps_default_mapping_policy:-:oversubscribe}")

# tty: interactive for --shell; otherwise only when stdout is a terminal, since the
# end-to-end driver pipes this script through tee (turbo_run_flavor).
_tty=()
if [[ "$_shell" == true ]]; then
    if [[ ! -t 0 || ! -t 1 ]]; then
        echo "Error: --shell needs a terminal, but stdin/stdout is not one." >&2
        echo "       Run it directly, without a pipe or redirection." >&2
        exit 1
    fi
    _tty=(-i -t)
elif [[ -t 1 ]]; then
    _tty=(-t)
fi

# --- the build command, inside the container -----------------------------------
# Applies the same environment fixes cmake-build.yaml's `run:` steps apply, in the
# same order, then hands off to the builder -- which owns Spack activation, the dep
# build and the turbo-stack build.
_build_args=()
[[ "$TURBO_B_DEBUG" == true ]] && _build_args+=(--debug)
[[ "$TURBO_B_CLEAN" == true ]] && _build_args+=(--from-scratch)
[[ "$TURBO_B_NINJA" == true ]] && _build_args+=(--ninja)
_build_args+=(--infra "$TURBO_B_INFRA")
[[ "$TURBO_B_TESTS" == true ]] && _build_args+=(--tests)
[[ -n "$_build_dir" ]] && _build_args+=(--build_dir "$_build_dir")

if [[ "$_shell" == true ]]; then
    # Not `bash -l`: a login shell re-reads /etc/profile and would undo the
    # activation we just did.  The hint is the build this run's flags describe
    # (--build_dir included), so following it rebuilds the tree being debugged.
    _hint=$(printf '%q ' scripts/build_with_spack_env.sh "${_build_args[@]}")
    _hint=${_hint% }
    _final="spack env activate turbo_stack
echo '[ci-container] Spack env turbo_stack is active.  Build with:'
printf '    %s\n' $(printf '%q' "$_hint")
exec bash"
else
    _final=$(printf '%q ' scripts/build_with_spack_env.sh "${_build_args[@]}")
    # Then record the image beside what it built (see "artifacts left by a
    # different image").  After the builder, not before: its --from-scratch would remove an
    # earlier record.  Inside the container: a run that never reached the builder
    # (an engine error, the env check below) must not vouch for artifacts it never
    # touched.  And when this run replaces another image's artifacts, only on
    # success: --from-scratch resets them in steps (the deps first, the CMake cache when
    # Stage 2 configures, the objects at --clean-first), and only a finished build
    # proves every step ran.  Until then each run cleans again.  Any other run
    # started from this image's artifacts alone, so a failure is recorded too and
    # a retry stays incremental.
    if [[ -n "$_image_id" ]]; then
        _when="[[ -d $(printf '%q' "$_deps_root") ]]"
        [[ "$_stale" == true ]] && _when+=" && [[ \$_rc -eq 0 ]]"
        _final="_rc=0
$_final|| _rc=\$?
if $_when; then
    printf '%s\n' $(printf '%q' "$_image_id $_image") >$(printf '%q' "$_record") || true
fi
exit \$_rc"
    fi
fi

_cmd=$(cat <<EOF
set -eo pipefail

mkdir -p "\$HOME"

# Assert the prebaked env, as the workflow's first step does.  Without it,
# spack_env.sh's default --create-if-missing applies and a wrong or
# stale image would not error -- it would silently start a ~1 h from-source
# dependency build.  Fail in seconds instead.
. "\$SPACK_ROOT/share/spack/setup-env.sh"
spack env list | grep -qw turbo_stack || {
    echo "Error: image '$_image' has no prebaked 'turbo_stack' Spack env." >&2
    echo "       Refusing: the build would start the whole dependency stack from" >&2
    echo "       source (~1 h).  Use the CI image, or rebuild it -- docker/README.md." >&2
    exit 1
}

# A checkout owned by another uid: git refuses without this (the workflow has the
# same step).  Set in the environment, not with git config --global, which would
# write the shared TURBO_CI_HOME's .gitconfig on every run -- a line per run, and
# a lock file that two concurrent runs can collide on.
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=safe.directory GIT_CONFIG_VALUE_0='*'

# The image bakes spack.yaml at image-build time and the producer workflow is
# manual, so the env can lag this checkout's spec -- more easily here than in CI,
# since refreshing the image locally is a ~1 h build.  Warn, never fail: the
# decoupling is deliberate and the CMake lane does not need every spec present.
if ! diff -q /opt/turbo-spack/spack.yaml spack/spack.yaml >/dev/null 2>&1; then
    echo "[ci-container] warning: the image's baked spack.yaml differs from this checkout"
    echo "[ci-container]          -- it may predate a spec you added.  Refresh it with"
    echo "[ci-container]          'gh workflow run build-turbo-ci-container.yaml'."
    diff -u /opt/turbo-spack/spack.yaml spack/spack.yaml || true
fi

$_final
EOF
)

echo "[ci-container] engine    = $_engine"
echo "[ci-container] image     = $_image${_image_id:+ (${_image_id:0:12})}"
echo "[ci-container] checkout  = $TURBO_STACK_ROOT (same path inside the container)"
for _n in "${_notes[@]}"; do echo "[ci-container] $_n"; done
echo "[ci-container] jobs      = $_jobs"
echo "[ci-container] artifacts = ${_artifacts[*]}"

# Launch the image by the ID inspected above, not by its tag: another run can
# refresh the tag in between, and this one would then build with an image other
# than the one the clean decision and the record name.
"$_engine" run --rm --init "${_user[@]}" "${_tty[@]}" "${_mounts[@]}" \
    "${_env[@]}" "${_home_env[@]}" -w "$TURBO_STACK_ROOT" "${_engine_id:-$_image}" \
    bash -c "$_cmd"
