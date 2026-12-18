# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

**TURBO Stack** is the central software hub for the TURBO project. It integrates MOM6, FMS , MARBL, and TIM (new AMReX-based infrastructure backend) into a unified build environment.

## Build Commands

Scripts self-locate `TURBO_STACK_ROOT` from their own location — you build the checkout you run from (`SPACK_ROOT` is needed for the spack flavor). To build against a local dev tree of a co-developed dependency, set its submodule override (`MOM6_ROOT` / `FMS_ROOT` / `TIM_ROOT` / `PROTOMOMXX_ROOT`). See [`scripts/README.md`](../scripts/README.md) for the full reference, including the **dependency layer contract** (`docs/dependency_layers.png`).

### Two-stage pipeline

```
Stage 1 — environment setup (machine-specific):  toolchain [Layer 1]  +  turbo_build_* deps [AMReX/pFUnit = Layer 2, FMS/TIM/protoMOMxx = Layer 3]
Stage 2 — build turbo-stack (uniform):           build_turbo_stack.sh  →  Layer 4 (turbo-stack, MOM6, MARBL)
```

The dependency *layers* (1 / 2 / 3 / 4) are a classification; the pipeline is what a machine actually runs (contrast `docs/dependency_layers.png` with `docs/build_test_orchestration.png`). Only Stage 1 differs between machines — the toolchain provider, and which upstream deps come prebuilt vs are built from the submodule (e.g. spack supplies AMReX/pFUnit, Derecho builds them). Stage 2 is always the same. The `setup_environment/` recipes are **toolchain-only** — they build no dependencies; the upstream deps are built explicitly via `turbo_build_*`. The single-backend builders run both stages; the end-to-end test drivers run a builder once per backend over the shared core in `scripts/lib/common.sh`.

### Test both backends (end-to-end)

```bash
./test_turbo_stack_with_spack_env.sh                             # spack; builds + ctests FMS2 and TIM
./test_turbo_stack_with_spack_env.sh --only TIM --from-scratch   # one backend, from scratch
```

Mirrors `test_turbo_stack_on_derecho.sh` (the Derecho driver); each runs the real single-backend builder once per backend and prints a per-backend matrix/verdict. `test_turbo_stack_with_system_toolchain.sh` is the same for a bring-your-own toolchain already on `PATH` (no spack).

### Build and test in a container (a ready-made environment)

```bash
scripts/build_with_container.sh --infra TIM --tests                        # pinned sources, one backend
MOM6_ROOT=~/MOM6 scripts/build_with_container.sh --infra TIM --tests       # your MOM6, as checked out
./test_turbo_stack_with_container.sh                                  # both backends, matrix + verdict
scripts/build_with_container.sh --shell                                    # interactive shell, Spack env active
```

No host toolchain needed: the image ships the compiler plus Layers 1 + 2 (MPI, NetCDF, CMake, pFUnit, AMReX) prebuilt in a Spack env, so the container builds only Layer 3 (the selected backend, from its submodule) and Layer 4. Export `MOM6_ROOT`, `FMS_ROOT`, `TIM_ROOT` or `PROTOMOMXX_ROOT` and that tree is mounted at its own path and forwarded; **the branch it is checked out on is what gets built** — switch branches there and re-run to test another. A MOM6 tree's nested submodules (`pkg/CVMix-src`, `pkg/GSW-Fortran`) must be initialized. `PFUNIT_ROOT`/`AMREX_ROOT` are not forwarded: the image supplies pFUnit and AMReX from its Spack env, so an override would have no effect.

It runs `build_with_spack_env.sh --infra X --tests` inside `ghcr.io/turbo-esm/turbo-stack/turbo-ci:gcc-openmpi`, with the CMake lane's environment and guardrails. [`scripts/README.md`](../scripts/README.md#in-a-container-a-ready-made-environment) explains how (the mounts, running as you, the `HOME` cache), and `--help` lists the options: the builder flags plus `--image`, `--pull`, `--no-pull` and `--shell`, with the engine from `$TURBO_CONTAINER_ENGINE` (default docker). What trips people up, and what not to undo:

- **It builds the checkout you run it from.** No host `SPACK_ROOT` is used. An exported `TURBO_STACK_ROOT` that names a *different* checkout is a hard error, the first thing you hit from a second worktree (`unset TURBO_STACK_ROOT`). Submodules are not fetched.
- **The driver builds somewhere else.** `build_with_container.sh` alone builds in `$TURBO_STACK_ROOT/build/default`. The driver passes `--build_dir`, under `$TMPDIR/turbo_ci_container_test/<checkout>-<hash>`, so a bare `--shell` does *not* re-enter a driver build.
- **The default image is refreshed on every run**, since `gcc-openmpi` is a mutable tag; naming one (`--image`, `TURBO_CI_IMAGE`) turns that off. Pulls pass `--platform linux/amd64`, the only platform the image is built for. The driver resolves the image once (`--resolve-image`) and hands every backend its ID, so a tag pushed mid-run cannot split them; its matrix names the image.
- **Each build dir records the image that built it** (`deps/.turbo-ci-image`). A different image, or artifacts with no record, makes the next run clean first. The record is written inside the container after the builder, and only on success when the run replaces another image's artifacts; the container is launched by the inspected ID, not the tag. The comments in `build_with_container.sh` say why each rule is needed — read them before simplifying.
- **`safe.directory` is set through `GIT_CONFIG_*` env vars**, not `git config --global`, which would write the shared `HOME`'s `.gitconfig` on every run.
- **Ctrl-C may not stop the container.** bash holds the signal until `docker run` returns, and the build inside can outlive it (`docker ps`, `docker rm -f`).

### Build with a Spack env (one command)

```bash
scripts/build_with_spack_env.sh                                     # build (default backend infra TIM, Release)
scripts/build_with_spack_env.sh --debug                             # Debug build
scripts/build_with_spack_env.sh --from-scratch                      # rebuild from scratch (deps + turbo-stack)
scripts/build_with_spack_env.sh --tests                             # also build + run the pFUnit unit tests
scripts/build_with_spack_env.sh --infra FMS2                        # FMS2 backend instead of the default TIM
scripts/build_with_spack_env.sh --recreate-spack-env --from-scratch # nuke + recreate the spack env, then rebuild from scratch
```

`build_with_spack_env.sh` options: `--debug`, `--from-scratch`, `--ninja`, `--build_dir DIR`, `--infra FMS2|TIM`, `--tests`, `--parallel N`, `--recreate-spack-env`.

### Build with your own toolchain (from source, one command)

The closest replacement for the old `build.sh` on a laptop/workstation: bring your own toolchain (compilers, MPI, NetCDF, CMake already on `PATH` — system packages, Homebrew, an OS module system, or an already-activated Spack/Conda env) and turbo-stack builds **all** upstream submodule deps from source (pFUnit/AMReX + FMS/TIM, plus protoMOMxx for TIM), then builds turbo-stack. No spack, no modules; nothing is fetched — everything comes from `submodules/`.

```bash
scripts/build_with_system_toolchain.sh                          # build (default backend infra TIM, Release)
scripts/build_with_system_toolchain.sh --tests                  # also build + run the pFUnit unit tests
scripts/build_with_system_toolchain.sh --infra FMS2             # FMS2 backend instead of the default TIM
scripts/build_with_system_toolchain.sh --from-scratch           # rebuild from scratch (deps + turbo-stack)
```

`build_with_system_toolchain.sh` options: `--debug`, `--from-scratch`, `--ninja`, `--build_dir DIR`, `--infra FMS2|TIM`, `--tests`, `--parallel N`. It sources `setup_environment/system_toolchain.sh` (verifies the toolchain is on `PATH`; builds nothing) — the same shape as `build_on_derecho.sh` minus the Lmod step.

### Explicit, iterative (any flavor; faster iteration)

```bash
source scripts/lib/common.sh                                 # turbo_build_* + helpers
source scripts/setup_environment/spack_env.sh                # Stage 1: toolchain (spack); builds nothing → Layer 1
deps="$TURBO_STACK_ROOT/deps/default"
turbo_build_fms "$deps/build" "$deps/install"                # Stage 1: build FMS (Layer 3); spack supplies pFUnit/AMReX (Layer 2)
scripts/build_turbo_stack.sh --infra FMS2                    # Stage 2: build turbo-stack (Layer 4); use --infra TIM after turbo_build_tim + turbo_build_protomomxx,
                                                             # add --tests to also build + run ctest
```

The `setup_environment/` recipes only set up the toolchain — build the upstream deps (Layer 2 + Layer 3) explicitly via the `turbo_build_*` wrappers (canonical flags live in `scripts/lib/common.sh`).

### Script structure

| Script | Role | How invoked |
|---|---|---|
| `scripts/lib/common.sh` | Shared core — root resolution, arg parsing, `turbo_build_*` (Layer 2 + Layer 3 dep-build flags), the single-backend builder core (`turbo_run_backend_builder`), matrix/verdict | sourced |
| `test_turbo_stack_with_spack_env.sh`, `test_turbo_stack_with_system_toolchain.sh`, `test_turbo_stack_on_derecho.sh`, `test_turbo_stack_with_container.sh` (repo root) | End-to-end drivers — run a single-backend builder per backend (shared core) | exec'd |
| `scripts/build_with_spack_env.sh`, `build_with_system_toolchain.sh`, `build_on_derecho.sh` | Single-backend orchestrators (Spack env / your own toolchain / Derecho modules) | exec'd |
| `scripts/build_with_container.sh` | Wrapper — runs `build_with_spack_env.sh` inside the CI container (single backend); speaks the same builder flags | exec'd |
| `scripts/setup_environment/<flavor>.sh` | Stage 1 (env setup) — toolchain ONLY (no dep builds) | sourced |
| `scripts/lib/build_dep.sh` | Library — defines `build_dep <name> ... -- [cmake args]` | sourced |
| `scripts/build_turbo_stack.sh` | Stage 2 — cmake configure + build + ctest. No spack or infra knowledge. | exec'd |

`build_turbo_stack.sh` options: `--debug`, `--from-scratch`, `--ninja`, `--build_dir DIR`, `--infra FMS2|TIM`, `--tests`, `--parallel N`.

Unit tests are **opt-in**: pass `--tests` to any orchestrator (or `build_turbo_stack.sh`) to build pFUnit + the suite and run `ctest`; a plain build produces just the executable. The end-to-end `test_turbo_stack_*.sh` drivers always force them on.

### Where dep builds + installs land

The orchestrators derive deps location from `--build_dir`: `<build_dir>/deps/{build,install}/`. With no `--build_dir`, deps land at `$TURBO_STACK_ROOT/deps/default/`, except that `build_on_derecho.sh` defaults `--build_dir` to `build/<compiler>-<infra>/` (one build per `--compiler` and backend; the `examples/*/job-derecho.sh` scripts run from there); the end-to-end test drivers build each backend under `$TURBO_BUILD_SYSTEM_TEST_DIR/turbo-stack-with-<backend>/` (deps in its `deps/` subdir). In the explicit flow you pass the build/install roots straight to the `turbo_build_*` wrappers.

### Parallel build jobs

`--parallel N` on the orchestrators exports `CMAKE_BUILD_PARALLEL_LEVEL=N` once; every downstream `cmake --build` (deps + turbo-stack) reads it natively. You can also set `CMAKE_BUILD_PARALLEL_LEVEL` in your shell profile to skip the CLI flag. When neither is set, cmake's own default applies (Make=1, Ninja=nproc).

### Source-tree overrides

`build_dep` resolves each dep's source via (first match wins): `$<NAME>_ROOT` env var, or the corresponding submodule. So overriding any single dep with a local dev tree is:

```bash
export MOM6_ROOT=$HOME/projects/MOM6
export FMS_ROOT=$HOME/projects/FMS
./test_turbo_stack_with_spack_env.sh    # matrix shows each component as (override) vs (submodule)
```

### The two MOM6 submodules (`dev/turbo` and `dev/turbo-debug`)

Both MOM6 branches TURBO uses are submodules, each pinned to a commit and naming
its branch in `.gitmodules`:

| Submodule | Branch | Selected by |
|---|---|---|
| `submodules/MOM6` | `dev/turbo-debug` | default (`MOM6_ROOT` unset) |
| `submodules/MOM6-classic` | `dev/turbo` | `MOM6_ROOT=$PWD/submodules/MOM6-classic` |

```bash
MOM6_ROOT=$PWD/submodules/MOM6-classic ./test_turbo_stack_with_spack_env.sh
git submodule update --remote --recursive submodules/MOM6 submodules/MOM6-classic   # move both to their tips, then commit both pointers
```

**Don't reintroduce a CI checkout of a MOM6 branch tip.** That is what this
replaced: CI built whatever `dev/turbo-debug` was at run time, so it drifted from
the FMS/TIM/protoMOMxx pins turbo-stack records and pushes to MOM6 reddened
unrelated PRs. Now every MOM6 commit CI builds is pinned here, and moving one is a
reviewable commit. The build scripts still only know `MOM6_ROOT`; `cmake-build.yaml`
takes a `mom6_submodule` input and sets it, and the legacy `build.sh` honors
`MOM6_ROOT` too (`build-tests.yaml`, `unit-tests.yaml`, `matrix-compiler-smoketest.yaml` and `code-coverage-reports.yaml` use that to build `dev/turbo` from `submodules/MOM6-classic`; `build-tests-iturbo.yaml` builds the default `submodules/MOM6`). For a fork or a branch with
no submodule, point `MOM6_ROOT` at your own clone (MOM6's nested submodules must be
initialized).

### The MOM6 ↔ protoMOMxx AMReX bridge

The C++ side of the AMReX kernels MOM6 calls from its `#ifdef _TIM` branches lives
in protoMOMxx (`submodules/protoMOMxx/src/mom_kernels`), not in TIM. For every TIM
build, `turbo_build_protomomxx` runs right after `turbo_build_tim` and installs
`protoMOMxx::mom_bridge` (which links `protoMOMxx::mom_kernels`) into the same
prefix, built against that TIM. FMS2 builds never build it. There is no
`-DTIM_ENABLE_MOM_BRIDGE` flag any more: TIM no longer contains the kernels.

Whether MOM6 compiles and links the bridge is decided in MOM6, not here: the CMake
block lives only on `dev/turbo-debug`. Inside `if(MOM6_INFRA STREQUAL "TIM")`, its
`src/CMakeLists.txt` runs `find_package(protoMOMxx REQUIRED COMPONENTS MOM_BRIDGE)`,
which finds the install through `CMAKE_PREFIX_PATH`. **Do not add a flag or a CI
conditional for this.** Stage 1 cannot know whether the bridge is needed — only
the MOM6 source knows whether it carries the `#ifdef _TIM` call sites, and Stage 1
never sees that source. Asking the caller reintroduces a per-lane CI conditional;
reading the branch name does not work, since CI builds a detached ref. It costs one
small C++ build where it is unused, and nothing on those link lines.

The legacy mkmf lane (`build.sh`) compiles the same `src/mom_kernels` into
`libTIM.a`, for the TIM backend only.

MOM6 hard-errors at configure if `MOM6_INFRA=TIM` and `protoMOMxx::mom_bridge` is
missing. MOM6's switch to protoMOMxx and turbo-stack's switch (protoMOMxx
submodule, TIM bump, `turbo_build_protomomxx`) only work together, so they merge
as a pair. See [`scripts/README.md`](../scripts/README.md).

### Spack environment

Defined in `spack/spack.yaml`. Default env name: `turbo_stack`. Provides cmake, gmake, ninja, MPI (OpenMPI), NetCDF, pFUnit, AMReX. FMS, TIM and protoMOMxx are intentionally not in spack: `build_with_spack_env.sh` builds the selected backend via `turbo_build_fms`, or `turbo_build_tim` then `turbo_build_protomomxx` (in `scripts/lib/common.sh`), from the local source tree (`$FMS_ROOT`/`$TIM_ROOT`/`$PROTOMOMXX_ROOT` or the submodule fallback). Turbo-stack tracks features ahead of the released FMS package, so linking against spack's FMS would risk quietly using a stale version.

**AMReX mini-app tests** are built with CMake separately (see `src/amrex_mini_app/CMakeLists.txt`). They use GoogleTest (C++) and require HDF5.

## Architecture

### Component Relationships

```
Single-backend builders — thin wrappers.  Each defines turbo_flavor_setup_toolchain
and calls turbo_run_backend_builder (lib/common.sh), differing only in the toolchain
recipe and the lowest dependency LAYER it must build from submodule (the first the
toolchain does NOT provide prebuilt — see docs/dependency_layers.png):

  build_with_spack_env.sh                toolchain = spack env     (provides Layers 1 + 2) → build from Layer 3
  build_with_system_toolchain.sh         toolchain = your PATH     (provides Layer 1)      → build from Layer 2
  build_on_derecho.sh                    toolchain = Lmod modules  (provides Layer 1)      → build from Layer 2
      │
      └─→ turbo_run_backend_builder (lib/common.sh) — the shared Stage-1+Stage-2 body:
            ├─→ turbo_flavor_setup_toolchain          Stage 1: source the toolchain recipe (builds nothing)
            ├─→ turbo_build_{pfunit,amrex,fms,tim,protomomxx}  Stage 1: build the submodule dep layers not provided
            └─→ build_turbo_stack.sh                  Stage 2: configure + build + ctest (exec'd)
                  ├─→ cmake configure (Unix Makefiles by default; --ninja for Ninja)
                  ├─→ cmake build
                  └─→ ctest

CMakeLists.txt (repo root)
  ├─→ TURBO::infra_r8  (interface lib wrapping the backend: FMS::fms_r8 or TIM::tim_r8)
  ├─→ marbl_build/  (MARBL::marbl, from submodules/MARBL)
  ├─→ mom6_build/  (MOM6 libraries, consumed from $MOM6_ROOT)
  │     ├─→ MOM6::ocean                 (top-level ocean model)
  │     ├─→ MOM6::framework, MOM6::infra
  │     └─→ MOM6::CVMix, MOM6::GSW      (pkg/ subdir)
  └─→ tests/  (pFUnit unit tests, 40 tests, MPI-aware)

src/amrex_mini_app/ (C++ / CMake — separate build)
  └─→ AMReX tripolar grid development sandbox
```

### Key Directories

| Path | Purpose |
|------|---------|
| `submodules/` | All external dependencies (MOM6 = `dev/turbo-debug`, MOM6-classic = `dev/turbo`, FMS, MARBL, amrex, TIM, protoMOMxx, pFUnit, CESM_share) |
| `build-utils/makefile-templates/` | Legacy compiler × machine makefile fragments (mkmf era — being retired) |
| `build-utils/mkmf/` | Legacy GFDL makefile generator (being retired in favour of CMake) |
| `tests/` | Fortran unit tests (pFUnit, MPI-aware via `@test(npes=[1,2,4])`) |
| `src/amrex_mini_app/` | C++ development sandbox for AMReX-based tripolar grid |
| `examples/` | Reference simulation configurations (double_gyre, benchmark, cesm grids) |
| `dev-utils/gcovlens/` | Code coverage aggregation tooling |

### Infrastructure Backends

- **TIM** — TURBO Infrastructure for MOM; backed by AMReX. The **default** backend (orchestrators use it when `--infra` is unset).
- **FMS2** — traditional Flexible Modeling System; the reference backend, selected with `--infra FMS2`.

### Language Split

- **Fortran** — MOM6, FMS, MARBL, unit tests under `tests/`
- **C++20** — AMReX mini-app (`src/amrex_mini_app/`), GoogleTest-based tests there
- **Bash** — build orchestration under `scripts/` (see [`scripts/README.md`](../scripts/README.md))

## CI/CD

GitHub Actions workflows (`.github/workflows/`) cover the two build systems in
separate lanes:

| Lane | Build system | Container |
|---|---|---|
| `build-tests*.yaml`, `unit-tests.yaml`, `matrix-compiler-smoketest.yaml`, `code-coverage-reports.yaml` | legacy mkmf `./build.sh` | `ncarcisl/cisldev-x86_64-almalinux9-[compiler]-[mpi]`, activated via `/container/config_env.sh` |
| `turbo-cmake-container-tests.yaml` | **CMake** (`scripts/build_with_spack_env.sh`, spack flavor) | `ghcr.io/turbo-esm/turbo-stack/turbo-ci:<compiler>-<mpi>` (`gcc-openmpi`, and `llvm-openmpi` for the LLVM group; `cmake-build.yaml`'s `flavor` input picks it), built by `build-turbo-ci-container.yaml` from `docker/Dockerfile.turbo-ci` |
| `container-driver-scripts.yaml` | **CMake, via the host-side wrapper** (`./test_turbo_stack_with_container.sh`) | the same `gcc-openmpi` image, but pulled and entered by `scripts/build_with_container.sh` on the runner host rather than by `container:` |
| `turbo-cmake-macos-tests.yaml` | **CMake** (`./test_turbo_stack_with_spack_env.sh`, spack flavor, both backends in one job) | none: GitHub-hosted `macos-15` and `macos-26` runners (Apple Silicon M1, 3 cores); the Spack env is built on the runner and cached |

The legacy lane runs a matrix of compilers (oneapi, gcc14, nvhpc, clang) and MPI
libraries (MPICH, OpenMPI) across `ubuntu-latest` and the custom
`gha-runner-turbo` runner. The CMake lane runs on `ubuntu-latest` only, over 6
cells arranged as **three groups of two**: `turbo-cmake-container-tests.yaml`
calls the reusable `cmake-build.yaml` once per MOM6 source and compiler, and each
call fans out over the infra backends (TIM, FMS2).

| Group | MOM6 source | Character |
|---|---|---|
| `MOM6 dev/turbo` | `submodules/MOM6-classic`, via `MOM6_ROOT` | pinned gate (gcc) |
| `MOM6 dev/turbo-debug` | `submodules/MOM6` | pinned gate (gcc) |
| `MOM6 dev/turbo, LLVM` | `submodules/MOM6-classic`, in the `llvm-openmpi` image | pinned gate (LLVM: clang + flang) |

Separate jobs rather than matrix axes because they mean different things: a red
box then names which MOM6 source or compiler broke, and any group can be given a
different trigger or failure policy without touching the others. The
`dev/turbo-debug` group exists because TURBO development happens on that branch,
so the pFUnit suite has to run against it too — possible at all only because
MOM6's CMake build system now lives on both branches, the same CMakeLists tree
having been ported to `dev/turbo-debug`.

`container-driver-scripts.yaml` asks a different question: it is the only lane that
executes `scripts/build_with_container.sh`. The six cells above declare `container:`
on the job, so the wrapper never runs — its mounts, rootless/`--user` decision, `HOME`
cache and preflight guards would be covered by nothing. Runs the driver with no flags
(FMS2 then TIM, pinned), path-filtered so it does not add ~20 min to every PR.

The `turbo-ci` image bakes the repo's `spack/spack.yaml` environment
(`turbo_stack`) so CI does not rebuild dependencies each run. There is one image
per `<compiler>-<mpi>` flavor, all from the same Dockerfile, and each builds its
Spack stack with that compiler and sets `FC`/`CC`/`CXX` to it. The images are
**private**, and a `spack.yaml` change does not reach CI until the producer
workflow is re-run manually (`gh workflow run build-turbo-ci-container.yaml`) —
see [`docker/README.md`](../docker/README.md).

That same image is what `build_with_container.sh` / `test_turbo_stack_with_container.sh`
build in, so much of this lane can be exercised without pushing a branch: `scripts/build_with_container.sh --infra TIM
--tests` (one backend), `./test_turbo_stack_with_container.sh` (both), `--shell`
to debug inside it, and `MOM6_ROOT`/`FMS_ROOT`/`TIM_ROOT`/`PROTOMOMXX_ROOT` to build trees of your
own instead of the pinned commits. Reproducing CI is a consequence of sharing the image, not the
purpose of those scripts, and not a guarantee: CI checks its MOM6 branch out fresh
beside the workspace, where the local runner builds the tree you point it at. See "Build and test in a container" above.

`turbo-cmake-macos-tests.yaml` runs the pinned MOM6 against both backends on Apple
Silicon, one job per hosted macOS version (`macos-15`, `macos-26`: the free M1
runners, not the paid M2 `-xlarge` ones), on every PR. It runs the scripts as a Mac
user would: `spack/create_spack_environment.sh` builds the env with Spack `v1.2.2`
(the image's version) and Spack's macOS defaults, Apple clang for C/C++ and
Homebrew's gfortran for Fortran; then `./test_turbo_stack_with_spack_env.sh` builds and
ctests both backends with `FC=gfortran CC=clang CXX=clang++`. Those have to match
the env's compilers: AMReX links C++ against Apple clang's libc++, which Homebrew
g++'s libstdc++ can't mix with, so `TURBO_SPACK_COMPILER` (one compiler for all
three languages) stays unset. The env is cached with `actions/cache`, keyed on the
macOS major version, the clang and gfortran versions, the Spack version and a hash
of `spack.yaml` + `create_spack_environment.sh`: a cold job takes ~2 h, a cached
one ~30 min. Unlike the image, the lane follows a `spack.yaml` change by itself:
the key changes, the env is recreated from the checkout, and Spack reuses what is
installed and builds the rest. Caches saved by runs on `main` are what PRs restore.

Branches that trigger CI: `main` for the CMake lane; `main` plus the legacy
`ci-tests` / `container-ci` branches for the mkmf lane. Any workflow can also be
run against an arbitrary branch with `gh workflow run <file> --ref <branch>`.

Clang-format (Google style, C++20, 120-char limit) is enforced on PRs and auto-applied on pushes to `main`.

## Code Style

C++ files must pass `clang-format` (config in `.clang-format`): Google style base, C++20, 120-char line limit, Allman braces.

## Verification discipline for mechanical multi-site edits

A Fortran identifier (a dummy argument, a derived-type field, a struct
being restructured) is often encoded in more than one place that doesn't
look alike textually — a subroutine's header argument list vs. its
separate declaration line, several near-identical mirrored subroutines
(zonal/meridional pairs), or several call sites with slightly different
surrounding comments. A targeted edit or find/replace reporting success
only means the specific text it matched changed, not that every
occurrence of the identifier did. After any rename or multi-site
mechanical edit, before considering it done: grep the full scope of the
change (the whole subroutine, or the whole file) for the old identifier,
zero tolerance for hits outside comments — don't rely on re-reading only
the lines you intended to touch. Same discipline applies to inserting a
new executable statement into an existing subroutine: re-scan the rest of
that subroutine's declaration section first, since Fortran requires every
declaration before every executable statement and a misplaced insertion
produces a cascade of unrelated-looking parse errors below it rather than
an error at the actual mistake. Applies to any Fortran editing in this
repo or its submodules, not only MOM6's array-container conversion skill
family (`submodules/MOM6/.claude/skills/array_container_lessons/SKILL.md`
§11 has the fuller writeup and worked examples).
