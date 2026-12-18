# `scripts/`

Build orchestration for turbo-stack, and the reference for its CMake build: how
the build is put together, what you have to supply for it, and what each script
does. The quick start is in the
[top-level README](../README.md#quick-start-build-the-mom6-executable).

## How the build is put together

turbo-stack holds unit tests for the infrastructure backends, TIM and FMS2. They are **linked** against MOM6: every test links `TURBO::infra_r8` (the backend itself) plus the MOM6 library under test — usually `MOM6::infra`, which is MOM6's own wrapper over the backend, sometimes `MOM6::framework`. So MOM6's libraries have to be built, but the MOM6 executable is not involved in running the pFUnit tests. An overview of how things are put together is shown in the figure below. Ovals represent executables, boxes are libraries we link against, the diamond represents a switch keyed on the option that selects a backend, and the colored boxes in the background show which repository the source code comes from.

> Note MARBL is a little bit of an outlier here: we make it a library we can link against in CMake, but we do that from inside the turbo-stack repository. We will probably move the CMake build into MARBL later, so that it can be a normal "External" in the box at the bottom.

[![cmake dependency dag](../docs/cmake_dependency_dag.png)](../docs/cmake_dependency_dag.png)

Building and running the pFUnit tests in [`tests/`](../tests/) is this
repository's main job, alongside producing a standalone MOM6 executable. The
real work gets done in [`build_turbo_stack.sh`](build_turbo_stack.sh), but a
number of things (compilers, tools, libraries...) have to be set up before that
script can run. The dependency layers below classify them, and the
[pipeline](#pipeline-environment-setup--build-turbo-stack) is how a machine sets
them up.

## Dependency contract (layers)

turbo-stack classifies every dependency by **its build policy**, shown below
(`docs/dependency_layers_prompt.md` says how to regenerate the figure). The
diagram is incomplete but shows the major pieces; you will also need bash, git,
and the common unix / linux command line tools our scripts call.

[![turbo-stack dependency layers](../docs/dependency_layers.png)](../docs/dependency_layers.png)

| Layer | Policy | Members |
|------|--------|---------|
| **1 — External, not a submodule** | turbo-stack *never* gets or builds these; you supply them prebuilt (modules / spack / OS packages / hand-compiled) | compilers, MPI, NetCDF, CMake ≥ 3.24, make/ninja, HDF5 |
| **2 — External, a submodule** | turbo-stack *can* build these from their submodule (`build_dep` → `find_package`) OR you supply a prebuilt install on `CMAKE_PREFIX_PATH` | AMReX, pFUnit |
| **3 — Internal (we develop), a submodule** | turbo-stack *can* build these from their submodule (or a `*_ROOT` source override) OR you supply a prebuilt install | FMS, TIM, protoMOMxx |
| **4 — Always built inline** | turbo-stack *always* builds these (`add_subdirectory`); only the SOURCE can be swapped | turbo-stack, MOM6, MARBL |

Older issues and PRs call these *tiers*, numbered 1, 1.5, 2 and 3: Tier 1.5 is now
Layer 2, Tier 2 is Layer 3, and Tier 3 is Layer 4.

Layers 2 and 3 share the same build policy (build-from-submodule or supply-prebuilt);
they differ by *source*. Which option is taken is fixed per builder, not chosen
by you: every one-command builder builds its Layer 3 backend (and, for TIM, the
protoMOMxx bridge) from source, and
Layer 2 is taken prebuilt from the Spack env by the Spack flavor and built from
source by the other two. A prebuilt install of your own is used only in the
[explicit flow](#explicit-iterative-any-flavor).

"Our code" is not a layer: the repos we co-develop —
**FMS, TIM, protoMOMxx** (Layer 3) and **MOM6** (Layer 4) — are the ones the drivers treat as
first-class hot-swaps, reporting each as `(override)` or `(submodule)` in the
testing matrix. Every `build_dep` dep in fact honors a `*_ROOT` source override
— AMReX/pFUnit (Layer 2) via `AMREX_ROOT` / `PFUNIT_ROOT` — it just goes
unreported in the matrix, and it applies only where a builder builds them, which
the Spack flavor never does. MARBL is pinned-submodule-only -- it currently rides along in Layer 4 as a MOM6
dependency; pushing it down into Layer 2 as an external library is a possible
future move.

## Pipeline (environment setup → build turbo-stack)

The dependency layers above are a *classification*; the pipeline is what a machine
actually runs. It has **two stages**, shown below; `docs/build_test_orchestration.png`
shows the same two stages as the scripts drive them:

[![two stage pipeline](../docs/two_stage_pipeline.png)](../docs/two_stage_pipeline.png)

1. **Stage 1 — environment setup** *(machine-specific)* — make Layers 1, 2 and 3
   available before turbo-stack is built:
   - source a `setup_environment/<flavor>.sh` recipe to put the toolchain
     (Layer 1: compiler / MPI / NetCDF / CMake) on `PATH`. **These recipes build
     nothing** — they only prepare the shell.
   - obtain the upstream submodule deps the toolchain didn't already provide —
     AMReX/pFUnit (Layer 2) and FMS/TIM, plus protoMOMxx for TIM (Layer 3) — via the `turbo_build_*`
     wrappers in `lib/common.sh` (the canonical per-dep cmake flags live there,
     once). *Which* deps need building is the machine-specific part: e.g. spack
     supplies pFUnit/AMReX prebuilt so you build only FMS/TIM, while
     Derecho's modules provide neither so you build all four.
2. **Stage 2 — build turbo-stack** *(same across machines)* — `build_turbo_stack.sh` runs cmake
   configure + build (and `ctest` when `--tests` is given; unit tests are opt-in),
   compiling Layer 4 (turbo-stack, MOM6, MARBL) against the prepared environment.

Only Stage 1 differs between machines; Stage 2 is always the same. The
single-backend builders (`build_*`) run both stages; the end-to-end test drivers
run a builder once per backend via the shared core in `lib/common.sh`.

## What you supply, layer by layer

Everything in layers 1, 2 and 3 has to be in place before Stage 2
(`build_turbo_stack.sh`) runs, and Stage 2 builds layer 4. The sections below
cover what you have to supply for each layer, and how.

### Layer 1 — Prerequisites (no source supplied via submodules)

turbo-stack does not supply the source code of these as submodules and will not build them for you. You are expected to supply them in the environment. You can build them from source but these are typically available via a package manager, e.g. Lmod modules on HPC systems, Spack, Homebrew on macOS, apt-get on Debian, etc. None of these scripts take `cmake -D…` configure options on their command line, so each requirement below is picked up from the environment instead:

| Requirement | Sufficient to set | Notes |
|---|---|---|
| Fortran compiler | `FC`, else CMake tries to find it by searching `PATH` | GNU, Intel / IntelLLVM, NVHPC / PGI, or Flang / LLVMFlang. Any other compiler ID is a hard configure error — `cmake/TurboCompilerFlags.cmake` carries no flag set for it |
| C and C++ compilers | `CC` and `CXX`, else CMake tries to find them by searching `PATH` | the top-level project enables `C CXX`, so both C and C++ compilers are needed |
| MPI | `mpicc`, `mpifort` (or `mpif90`) and `mpicxx` (or `mpic++`) on `PATH` | the Fortran and C wrappers; the TIM/AMReX path uses the C++ one too. `MPI_HOME` is enough for CMake itself — so for a direct `build_turbo_stack.sh` run — but `build_with_system_toolchain.sh` checks for the wrappers on `PATH` and stops without them |
| NetCDF | `nc-config` / `nf-config` on `PATH`, or `NetCDF_ROOT`, or the install prefix on `CMAKE_PREFIX_PATH` | need the C and Fortran libraries |
| CMake | on `PATH` | ≥ 3.24 — turbo-stack, MOM6, TIM and pFUnit each require it |
| `make` or `ninja` | on `PATH` | Unix Makefiles by default, running the build scripts with `--ninja` picks Ninja instead |

Compiler flags are the same story: CMake seeds them from `FFLAGS` / `CFLAGS` /
`CXXFLAGS` natively and appends the project's own, so there is no script flag for
them. Like the compilers, they are read only on a build directory's first
configure — see [Environment](#environment).

> You do not have to assemble layer 1 by hand. A [Spack environment](#getting-layers-1-and-2-from-spack)
> supplies it, and so does the `turbo-ci` container image used by CI, which ships layers 1 and 2
> prebuilt. [`build_with_container.sh`](#in-a-container-a-ready-made-environment) builds inside that
> image, so all you need on your machine is a container engine.

### Layer 2 — Prerequisites, but we supply the source via a submodule

AMReX and pFUnit are external libraries. The source code is provided via submodules, and which build script you run decides where they come from: the Spack flavor takes both prebuilt from its Spack environment, and the from-source builders always build them from the submodule (or from an `AMREX_ROOT` / `PFUNIT_ROOT` source tree). None of the one-command builders will pick up an install of your own. To use one, take the [explicit flow](#explicit-iterative-any-flavor): source a toolchain recipe, skip `turbo_build_amrex` / `turbo_build_pfunit`, prepend your install prefix to `CMAKE_PREFIX_PATH`, then run `build_turbo_stack.sh`. pFUnit needs one extra step: it installs into a versioned `PFUNIT-X.Y/` subdirectory that `find_package` will not find by default, so point `PFUNIT_DIR` at `<prefix>/PFUNIT-X.Y/cmake`.

#### Getting layers 1 and 2 from Spack

[`spack/spack.yaml`](../spack/spack.yaml) supplies CMake, `make`/`ninja`, MPI,
NetCDF, ParallelIO, pFUnit and AMReX — everything in layer 1 except a base
compiler, plus both of layer 2. So all you need is a compiler and `SPACK_ROOT`
pointing at a [Spack](https://github.com/spack/spack) clone. If you already
source Spack's `share/spack/setup-env.sh` (from your shell profile, say), it
exports `SPACK_ROOT` for you and there is nothing to set. Otherwise export it by
hand — the build script sources `setup-env.sh` itself, so you do not have to:

```bash
export SPACK_ROOT=/path/to/where/you/pulled/spack
```

The `turbo_stack` environment is created on first use by
[`build_with_spack_env.sh`](build_with_spack_env.sh).

### Layer 3 — Infrastructure backend
FMS and TIM are the two backends MOM6's infrastructure layer sits on, and the two
we co-develop: TIM is TURBO's own AMReX-based layer, while FMS is GFDL's Flexible
Modeling System tracked in a [TURBO-ESM fork](https://github.com/TURBO-ESM/FMS).
MOM6 is built against exactly one of them, chosen with `--infra`:

- **`TIM`** — Turbo Infrastructure for MOM, backed by AMReX. **The default.**
- **`FMS2`** — the traditional Flexible Modeling System; the reference backend.

The two are mutually exclusive, and the choice decides which dependency gets
built: `--infra TIM` builds TIM and then protoMOMxx (see
[The MOM6 ↔ protoMOMxx AMReX bridge](#the-mom6--protomomxx-amrex-bridge)),
`--infra FMS2` builds FMS. Switching backends
in an existing build directory is safe — the flag is always passed to CMake
explicitly, so a previous choice never sticks in the cache.

turbo-stack supplies both as submodules, and every one-command builder builds
the one `--infra` selects — from the submodule, or from an `FMS_ROOT` /
`TIM_ROOT` (and `PROTOMOMXX_ROOT`) source tree. A prebuilt install of your own is
used only in the explicit flow, the same way as for layer 2: skip
`turbo_build_fms`, or `turbo_build_tim` and `turbo_build_protomomxx`, and put
the install prefix on `CMAKE_PREFIX_PATH`.

> [!WARNING]
> `FMS_ROOT`, `TIM_ROOT`, `PROTOMOMXX_ROOT`, `AMREX_ROOT` and `PFUNIT_ROOT` are **not** install
> prefixes — each names a *source tree* for turbo-stack to build. See
> [Building against a development tree or a branch](#building-against-a-development-tree-or-a-branch).

### Layer 4 — What turbo-stack always builds

turbo-stack, MOM6 and MARBL are compiled inline on every build, pulled in with
`add_subdirectory` from the top-level [`CMakeLists.txt`](../CMakeLists.txt). This is
the layer Stage 2 exists to build. Unlike layers 2 and 3 there is no
bring-your-own-install option — nothing goes looking for a prebuilt MOM6 or
MARBL, so here only the *source* can be swapped.

- **MOM6** is read from `MOM6_ROOT`, the one source override the build cannot do
  without: CMake hard-errors when it is unset, so the build scripts default it to
  `submodules/MOM6` (MOM6's `dev/turbo-debug`) for you. Point it at
  `submodules/MOM6-classic` to build `dev/turbo`, or anywhere else to
  build a fork or another branch.
- **MARBL** comes from `submodules/MARBL` only — it has no `*_ROOT` override.
- **turbo-stack** itself is whichever checkout you ran the scripts from, which is
  also where the pFUnit suite in [`tests/`](../tests/) lives. The suite is opt-in, so
  it is only configured when you pass `--tests`.

---

## Layout
Roughly in order from lowest level to highest level.
```
scripts/
  README.md                                   #  this file

  # Utilities sourced by other scripts:
  lib/
    common.sh                                 #   SHARED CORE — root resolution, arg parsing, turbo_build_*, builder core (turbo_run_backend_builder), matrix/verdict
    build_dep.sh                              #   build_dep() — build one cmake dep (+ rebuild sentinel)

  # STAGE 1 environment setup only - one file per flavor (sourced)
  setup_environment/
    spack_env.sh                              #   spack environment activation
    system_toolchain.sh                       #   generic — toolchain already on PATH (no spack/modules)
    derecho_cpu_gcc_openmpi.sh                #   Derecho via Lmod modules: --compiler gnu (default)
    derecho_cpu_intel_craympich.sh            #   Derecho via Lmod modules: --compiler intel

  # STAGE 2 — build turbo-stack: cmake configure + build (+ ctest with --tests)
  build_turbo_stack.sh

  # Orchestrators - Do stage 1 and 2 for a single backend (TIM or FMS2)
  build_with_spack_env.sh                     # ORCHESTRATOR — stage 1 via spack
  build_with_system_toolchain.sh              # ORCHESTRATOR — stage 1 via bring your own toolchain
  build_on_derecho.sh                         # ORCHESTRATOR — stage 1 via Derecho's Lmod modules
  build_with_container.sh                     # WRAPPER — stage 1 via the CI container image: runs build_with_spack_env.sh inside it

# (repo top level) — high level end-to-end drivers, wraps orchestrators automate building and testing BOTH backends:
test_turbo_stack_with_spack_env.sh            # Spack toolchain
test_turbo_stack_with_system_toolchain.sh     # your own toolchain on PATH
test_turbo_stack_on_derecho.sh                # Derecho (qsub or interactive)
test_turbo_stack_with_container.sh            # in a container (the image CI uses)
```

---

## Build and test both backends, one command

```bash
./test_turbo_stack_with_spack_env.sh           # Spack toolchain
./test_turbo_stack_with_system_toolchain.sh    # your own toolchain on PATH
./test_turbo_stack_on_derecho.sh               # Derecho (qsub or interactive)
./test_turbo_stack_with_container.sh           # in the CI container image (no toolchain needed)
```

Each runs the real single-backend builder once per backend, each in its own
process and its own build directory, and builds + `ctest`s turbo-stack for both
FMS2 and TIM. `-h` / `--help` lists their options; the common ones are
`--only FMS2|TIM` to build one backend instead of both, `--from-scratch` to rebuild
from scratch, and `--parallel N`. All four honor the
`MOM6_ROOT` / `FMS_ROOT` / `TIM_ROOT` / `PROTOMOMXX_ROOT` source overrides described below
(the container driver mounts each tree into the container); `AMREX_ROOT` /
`PFUNIT_ROOT` only the two from-source ones, since `test_turbo_stack_with_spack_env.sh`
and `test_turbo_stack_with_container.sh` take AMReX and pFUnit prebuilt from a
Spack environment.

Two different things get printed, and they are easy to conflate:

- a **testing matrix** at the start (`turbo_print_matrix`) — the commit and branch
  of turbo-stack, MOM6, TIM, FMS and protoMOMxx, each marked `(override)` or `(submodule)`.
  AMReX and pFUnit are *not* in it, even where `AMREX_ROOT` and `PFUNIT_ROOT`
  apply; `build_dep` announces those as it resolves them instead. The container
  driver adds the image, which both of its backends build in.
- a **build summary** at the end (`turbo_verdict`) — `PASS` / `FAIL` / `SKIPPED`
  per backend.

Only these drivers print either one; the single-backend builders print neither.

Artifacts land under `$TURBO_BUILD_SYSTEM_TEST_DIR` (default
`${TMPDIR:-/tmp}/turbo_build_system_test`), one directory per backend, so the two
executables end up at:

```
$TURBO_BUILD_SYSTEM_TEST_DIR/turbo-stack-with-{TIM,FMS2}/mom6_build/config_src/drivers/solo_driver/MOM6
```

`--from-scratch` removes that whole directory first. With the default location, no
build artifact is written into `$TURBO_STACK_ROOT` — only a Derecho batch job's
PBS log, when you submit from there (see below).

The container driver defaults `$TURBO_BUILD_SYSTEM_TEST_DIR` elsewhere, to
`${TMPDIR:-/tmp}/turbo_ci_container_test/<checkout>-<hash>`, keyed on the
checkout's full path. A CMake build directory remembers the compiler and the
source tree it was configured with, so container and host builds, and builds of
different checkouts, each get their own.

### Submitting the Derecho driver as a batch job

`test_turbo_stack_on_derecho.sh` carries its own PBS directives — project code,
`-q main`, one node with 128 cores, one hour — so `qsub
test_turbo_stack_on_derecho.sh` is the whole command. A `qsub` option on the
command line overrides the matching directive, which is how to supply your own
project code or walltime — e.g. another project code for 30 minutes:

```bash
qsub -A <project_code> -l walltime=00:30:00 test_turbo_stack_on_derecho.sh
```

It deliberately omits `#PBS -V`, so the job inherits nothing from the submitting
shell and therefore tests exactly what the repo pins. That also means an exported
`TURBO_BUILD_SYSTEM_TEST_DIR` will **not** reach it — pass it with `-v`. Worth
doing for anything you want to keep: the default sits under `$TMPDIR`, which
inside a job is not the scratch filesystem and need not outlive the job, and
unlike the job scripts in `examples/` this driver does not repoint `TMPDIR` at
scratch:

```bash
qsub -v TURBO_BUILD_SYSTEM_TEST_DIR=/glade/derecho/scratch/$USER/turbo-test \
     test_turbo_stack_on_derecho.sh
```

PBS writes the job log to `turbo-stack-on-derecho-test.o<jobid>` in the directory
you submitted from; each backend also gets its own log under
`$TURBO_BUILD_SYSTEM_TEST_DIR/logs/`.

## Workflows
Scripts that run through Stage 1 and Stage 2 for a single backend.

### One-command (spack flavor)

```bash
scripts/build_with_spack_env.sh                          # configure + build (default backend: TIM)
scripts/build_with_spack_env.sh --tests                  # also build + run the pFUnit unit tests
scripts/build_with_spack_env.sh --debug                  # incremental Debug build
scripts/build_with_spack_env.sh --from-scratch           # rebuild from scratch (deps + turbo-stack)
scripts/build_with_spack_env.sh --infra FMS2             # FMS2 backend instead of the default TIM
```

`build_with_spack_env.sh` runs all stages. It builds the selected backend via `turbo_build_fms`, or `turbo_build_tim` then `turbo_build_protomomxx`, after sourcing `setup_environment/spack_env.sh` — spack provides pFUnit/AMReX but not FMS, TIM or protoMOMxx.

### One-command (from source — bring your own toolchain)

```bash
scripts/build_with_system_toolchain.sh                       # configure + build (default backend: TIM)
scripts/build_with_system_toolchain.sh --tests               # also build + run the pFUnit unit tests
scripts/build_with_system_toolchain.sh --infra FMS2          # FMS2 backend instead of the default TIM
scripts/build_with_system_toolchain.sh --from-scratch        # rebuild from scratch (deps + turbo-stack)
```

The closest replacement for the old `build.sh` on a laptop / workstation: you
bring your own toolchain (compilers, MPI, NetCDF, CMake already on `PATH` —
system packages, Homebrew, an OS module system, or an already-activated
Spack/Conda env), and turbo-stack builds **all** of its upstream submodule deps
from source — pFUnit + AMReX (Layer 2) and FMS/TIM, plus protoMOMxx for TIM
(Layer 3) — then builds
turbo-stack itself (Layer 4). Nothing is fetched; everything comes from
`submodules/`. It sources `setup_environment/system_toolchain.sh` (which
only *verifies* the toolchain is present — it builds nothing), then the
`turbo_build_*` wrappers. Same shape as `build_on_derecho.sh`, minus the Lmod
step. Prefer Spack to manage the whole toolchain? Use
`build_with_spack_env.sh` instead.

### Build on Derecho yourself:
All prerequisites to build turbo-stack are already available on Derecho as Lmod modules, and `build_on_derecho.sh` loads them for you, so getting from a fresh clone to a built MOM6 executable is:

```bash
qcmd -A <project_code> -- ./scripts/build_on_derecho.sh --tests
```

`qcmd` puts the compile on a compute node — drop it if you are already inside an interactive job. `--tests` is optional, it builds and runs the pFUnit test suite. The default location the MOM6 executable ends up at:

```
build/gnu-TIM/mom6_build/config_src/drivers/solo_driver/MOM6
```

The `build_on_derecho.sh` script contains a number of useful options; see them all with `-h` or `--help`. Some commonly used ones are `--compiler intel` to build with Intel (defaults to GCC), `--infra FMS2` for the FMS2 backend (defaults to TIM), and `--from-scratch` to rebuild everything from scratch. Each compiler and backend builds in its own directory, `build/<compiler>-<infra>/` (`build/intel-FMS2/` for `--compiler intel --infra FMS2`), so building one doesn't overwrite another. That is the build each example's `job-derecho.sh` runs, picked by the `COMPILER` and `INFRA` set at its top.

Each compiler has its own Stage-1 recipe: `setup_environment/derecho_cpu_gcc_openmpi.sh`
(GCC + OpenMPI) and `derecho_cpu_intel_craympich.sh` (Intel oneAPI + Cray MPICH). Each
purges the loaded modules before loading its own, so any modules you loaded yourself
beforehand are discarded.

### Build on a Mac (Apple Silicon)

The Spack flavor works on Apple Silicon Macs, and CI builds and unit-tests both
backends this way on macOS 15 and 26
([`turbo-cmake-macos-tests.yaml`](../.github/workflows/turbo-cmake-macos-tests.yaml)).
Spack builds layers 1 and 2 with Apple clang for C and C++ and Homebrew's
gfortran for Fortran, so turbo-stack is built with those three compilers too:

```bash
brew install gcc                  # gfortran; Apple clang comes with the Xcode Command Line Tools
git clone --depth=1 -b v1.2.2 https://github.com/spack/spack.git ~/spack   # the Spack version CI uses
export SPACK_ROOT=~/spack
export FC=gfortran CC=clang CXX=clang++
./test_turbo_stack_with_spack_env.sh -j "$(sysctl -n hw.ncpu)"   # both backends + unit tests
```

The first run creates the `turbo_stack` Spack environment, building its packages
from source, which took about an hour and a half on CI's 3-core runners. Later
runs reuse it. To build a single backend instead, run
`scripts/build_with_spack_env.sh` in the same shell (see
[One-command (spack flavor)](#one-command-spack-flavor)). Spack builds MPI,
NetCDF, CMake and the rest itself, and the scripts need only macOS's own bash 3.2.

- **C++ has to be Apple clang**, not Homebrew's `g++-NN`. AMReX is built with Apple
  clang and links against its libc++, while g++ uses libstdc++, and the TIM backend
  does not link with the two mixed. Leave `TURBO_SPACK_COMPILER` unset for the same
  reason: it would make Spack build C, C++ and Fortran with a single compiler.
- **Fortran has to be the gfortran the environment was built with.** If Homebrew
  upgrades gcc to a new major version, the new gfortran may not read the module
  files the old one wrote, so rebuild everything: remove the environment with
  `"$SPACK_ROOT/bin/spack" env rm -y turbo_stack`, then run the next build with
  `--from-scratch`. Without `--from-scratch`, the scripts reuse the backend and turbo-stack
  builds the old gfortran made, since they don't check the compiler version.
- **Set `FC`, `CC` and `CXX` before the first build.** CMake reads them only on a
  build directory's first configure, so changing them later needs `--from-scratch`; see
  [Environment](#environment).

### In a container (a ready-made environment)

The `turbo-ci` image that CI uses ships the compiler and the Layer 1 + Layer 2
dependencies (MPI, NetCDF, CMake, pFUnit, AMReX) already installed in a Spack env,
so there is no toolchain to set up. `build_with_container.sh` runs
`build_with_spack_env.sh` inside it, which builds the Layer-3 backend and then
turbo-stack, against the sources you point it at:

```bash
scripts/build_with_container.sh --infra TIM --tests                     # pinned sources
MOM6_ROOT=~/projects/MOM6 \
    scripts/build_with_container.sh --infra TIM --tests                 # your MOM6, as checked out
scripts/build_with_container.sh --shell                                 # interactive shell, Spack env active
```

For both backends plus a verdict, use `./test_turbo_stack_with_container.sh`; see
[Build and test both backends, one command](#build-and-test-both-backends-one-command).

On the host you need a container engine (Docker, or Podman through
`TURBO_CONTAINER_ENGINE`) and read access to the image. The image is private, so a
pull needs a one-time `docker login ghcr.io`, as
[`docker/README.md`](../docker/README.md#pulling-it-locally) shows. It is built
for x86-64 (`linux/amd64`) only, so on an Arm machine such as an Apple Silicon Mac
it can only run under emulation; on a Mac, [build with Spack](#build-on-a-mac-apple-silicon)
instead. It also needs AVX2 (`x86_64_v3`: Intel Haswell
2013+, AMD Zen 2017+); on an older CPU its prebuilt tools can die with an illegal
instruction, and [`docker/README.md`](../docker/README.md#why-the-image-pins-a-spack-target)
shows how to build an image for a lower baseline. It has not been tried on a host with SELinux
enforcing (Fedora, RHEL). There the bind mounts keep their host labels and the
container is denied access to them, and the script does not relabel your trees.
With Podman, turning label separation off for your own containers gets past this:
`label = false` under `[containers]` in `~/.config/containers/containers.conf`.

Sources are swapped [the usual way](#building-against-a-development-tree-or-a-branch):
export `MOM6_ROOT`, `FMS_ROOT`, `TIM_ROOT` or `PROTOMOMXX_ROOT` and that tree is
mounted at its own path, forwarded into the container, and built; **whatever branch it is checked out
on is what gets built**, so to test several branches, switch branches there and run
again. A MOM6 tree's nested submodules (`pkg/CVMix-src`, `pkg/GSW-Fortran`) must be
initialized — MOM6's CMakeLists hard-fails without them, and the script checks up
front rather than 20 minutes in. `PFUNIT_ROOT` / `AMREX_ROOT` are not forwarded:
the image supplies pFUnit and AMReX from its Spack env, so an override there would
have no effect.

This is the container member of the builder/tester families — the same axis as
the Spack, bring-your-own-toolchain and Derecho scripts, differing only in who
supplies the toolchain and the upstream deps. Here the image does, which is why
nothing but a container engine is needed on the host.

The image is also the one CI uses and the commands match, so a failure in
`.github/workflows/cmake-build.yaml` will often reproduce here — useful, but not
a guarantee. The known divergence: CI checks a MOM6 branch out fresh beside the
workspace, where this builds the tree you hand it.

It runs the other way too: `.github/workflows/container-driver-scripts.yaml` runs
`./test_turbo_stack_with_container.sh` on the runner host — the only lane that
executes these scripts, since the CMake lane's `container:` job bypasses the wrapper.

`build_with_container.sh` takes the usual builder flags and forwards them to
`build_with_spack_env.sh` *inside* the container, adding what the workflow
adds (`CMAKE_BUILD_PARALLEL_LEVEL`, the PRRTE oversubscribe policy,
`safe.directory '*'` — set through the environment, so nothing is written to
`HOME` — and the workflow's two guardrails —
assert the prebaked `turbo_stack` env, warn when the image's baked `spack.yaml` lags
the checkout) plus any `<NAME>_ROOT` you set. It mounts your checkout at its own
path, so `TURBO_STACK_ROOT` resolves identically inside and out; no host
`SPACK_ROOT` is needed or forwarded. Submodules are not fetched — initialize them
first, as CI's checkout does. The container runs as **you**, not as root (CI's job
container does run as root; the build needs no privilege either way), so the
artifacts it writes are yours as they are written — nothing to chown back, and
nothing undeletable left behind by a run you killed. On a rootless engine `--user`
is skipped, since container-root is already mapped to your uid there. One
consequence of the non-root uid: Spack cannot read the package cache baked into the
image's `/root`, so a small host directory is mounted as `HOME` to hold it
(`TURBO_CI_HOME`, default `${XDG_CACHE_HOME:-~/.cache}/turbo-ci-home`); the first
run fills it, later runs start instantly. Without `--build_dir` the artifacts land
where the other builders put them, inside the checkout (see
[Where the build lands](#where-the-build-lands)). Each build dir records the image
that built it. The next run cleans it first when the image has changed (the
default tag refreshed, or `--image` names another) or when it holds artifacts with
no record (a host builder's, say), since `build_dep` would otherwise reuse deps
built with a different compiler. See `--help` and
[`docker/README.md`](../docker/README.md).

### Explicit, iterative (any flavor)

Environment setup is a two-part phase: source the toolchain once per shell, then
explicitly build the upstream deps you need; after that run
`build_turbo_stack.sh` as often as you like:

```bash
source scripts/lib/common.sh                                   # turbo_build_* wrappers + helpers
source scripts/setup_environment/spack_env.sh                  # env setup: toolchain (spack); builds NOTHING
deps="$TURBO_STACK_ROOT/deps/default"
turbo_build_fms "$deps/build" "$deps/install"                  # env setup: build FMS (Layer 3); spack supplies pFUnit/AMReX (Layer 2)
scripts/build_turbo_stack.sh --infra FMS2                      # build turbo-stack (Layer 4; add --tests to build + run ctest)
# TIM backend instead (protoMOMxx after TIM, into the same prefix):
turbo_build_tim "$deps/build" "$deps/install"
turbo_build_protomomxx "$deps/build" "$deps/install"
scripts/build_turbo_stack.sh --infra TIM
```

On a modules machine, swap the toolchain step for
`source scripts/setup_environment/derecho_cpu_gcc_openmpi.sh`; on any
machine whose toolchain is already on `PATH`, swap it for
`source scripts/setup_environment/system_toolchain.sh`. In both cases the
toolchain provides no upstream deps, so also build the Layer-2 deps yourself
(`turbo_build_pfunit`, `turbo_build_amrex`) alongside FMS/TIM/protoMOMxx.

---

## The `build_dep` function

`scripts/lib/build_dep.sh` defines a function — sourced once, called per dep:

```bash
build_dep <name>
    --build-dir DIR
    --install-prefix DIR
    [--rebuild]
    [--parallel N | -j N]
    -- [cmake args...]
```

Cmake args go after `--` (mirrors `cmake --build dir -- ...` and `build_turbo_stack.sh`'s own pass-through).

**Source resolution** (first match wins):

1. `$<NAME>_ROOT` env var — set externally (export it to point at a local clone, e.g. a fork or PR branch you cloned yourself).
2. **Submodule fallback** — per-name table inside `build_dep.sh`:

   | `<name>` | submodule path |
   |---|---|
   | `fms`    | `$TURBO_STACK_ROOT/submodules/infra/FMS2` |
   | `pfunit` | `$TURBO_STACK_ROOT/submodules/pFUnit` |
   | `amrex`  | `$TURBO_STACK_ROOT/submodules/amrex` |
   | `tim`    | `$TURBO_STACK_ROOT/submodules/infra/TIM` |
   | `protomomxx` | `$TURBO_STACK_ROOT/submodules/protoMOMxx` |

**Sentinel**: `<build-dir>/.installed` is a small KV file recording the source SHA, source path, install prefix, and a sha256 of the (sorted) cmake args. Skip-on-rerun fires only when all four match. Flipping a cmake flag (e.g. `-DAMReX_GPU_BACKEND=CUDA`) triggers a rebuild.

**Side effects on success**: prepends `$install_prefix` to `CMAKE_PREFIX_PATH` with a dedup guard, so the install it just made is found ahead of any other already on the path. For `name=pfunit`, also exports `PFUNIT_DIR` pointing at the versioned cmake-dir glob.

---

## Building against a development tree or a branch

To build a co-developed component from somewhere other than its pinned
submodule, export its `*_ROOT` before building. No flag, no cloning by the build
scripts — and it works the same for the high-level testers and the
single-backend build scripts:

```bash
export MOM6_ROOT=/path/to/your/MOM6
export TIM_ROOT=/path/to/your/TIM
export FMS_ROOT=/path/to/your/FMS
export PROTOMOMXX_ROOT=/path/to/your/protoMOMxx

# the high-level tester: builds and ctests both backends
./test_turbo_stack_with_spack_env.sh

# or a single-backend build script, picking up the same overrides
scripts/build_with_spack_env.sh --infra TIM
```

`MOM6_ROOT`, `FMS_ROOT`, `TIM_ROOT` and `PROTOMOMXX_ROOT` are the co-developed
ones, and they work with every build script and tester (the container scripts mount
each tree into the container), and with the explicit flow's `turbo_build_*` wrappers
(`PROTOMOMXX_ROOT` only for the TIM backend). A bare `build_turbo_stack.sh` reads
only `MOM6_ROOT`: it builds no backend, so it finds FMS, or TIM and protoMOMxx,
installed on `CMAKE_PREFIX_PATH`. `AMREX_ROOT`
and `PFUNIT_ROOT` work the same way, but only where the builder actually builds
layer 2 from submodule — the from-source builders
(`build_with_system_toolchain.sh`, `build_on_derecho.sh`, and their
testers). The Spack flavor shown above, which the container scripts also run,
takes AMReX and pFUnit prebuilt from a Spack environment and never consults those
two variables; to build against your
own there, use the explicit flow described under
[layer 2](#layer-2--prerequisites-but-we-supply-the-source-via-a-submodule).

What gets *reported* differs between the two entry points:

- the **testers** print the testing matrix, naming turbo-stack, MOM6, TIM and
  FMS and marking each `(override)` or `(submodule)`, so the log says exactly
  what was built. AMReX and pFUnit are not in that matrix.
- the **build scripts** do not print the matrix, but [`build_dep`](#the-build_dep-function) announces each
  dependency as it resolves it, e.g.
  `[build_dep] fms: source = /path/to/your/FMS (from $FMS_ROOT)`. MOM6 is
  resolved by CMake rather than `build_dep`, and is only mentioned when you have
  *not* overridden it (`[common] MOM6_ROOT unset -> defaulting to submodule:`).

### The two MOM6 submodules: `dev/turbo` and `dev/turbo-debug`

TURBO works on two MOM6 branches, and turbo-stack carries both as submodules,
each pinned to a commit like every other dependency:

| Submodule | Tracks (`branch =` in `.gitmodules`) | Used |
|---|---|---|
| `submodules/MOM6` | `dev/turbo-debug` | by default, when `MOM6_ROOT` is unset |
| `submodules/MOM6-classic` | `dev/turbo` | when `MOM6_ROOT` points at it |

To build `dev/turbo`, point `MOM6_ROOT` at its submodule; no flag needed:

```bash
MOM6_ROOT=$PWD/submodules/MOM6-classic ./test_turbo_stack_with_spack_env.sh
MOM6_ROOT=$PWD/submodules/MOM6-classic scripts/build_with_container.sh --infra TIM --tests
MOM6_ROOT=$PWD/submodules/MOM6-classic ./build.sh --infra TIM ...   # the legacy lane too
```

Both trees come with `git submodule update --init --recursive`, which also
initializes each one's own submodules (`pkg/CVMix-src`, `pkg/GSW-Fortran`) --
MOM6's top-level `CMakeLists.txt` hard-fails without them.

**Why two pinned submodules rather than a branch fetched at CI time.** Both
branches have to build against the *same* FMS, TIM and protoMOMxx pins. When CI
fetched the tip of `dev/turbo-debug`, what it built drifted away from what
turbo-stack recorded as supported: a push to MOM6 could redden a turbo-stack PR
that had nothing to do with it, and nothing in the repo said which MOM6 commit a
green run had used. With both pinned, every MOM6 commit CI builds is one this
repo records, and moving it is a reviewable commit whose PR runs the whole
matrix.

**Moving both to their branch tips.** Since each submodule names its branch,
one command does both; then commit the two pointers together:

```bash
git submodule update --remote --recursive submodules/MOM6 submodules/MOM6-classic
git add submodules/MOM6 submodules/MOM6-classic
```

**Building something else.** For a fork, or a branch with no submodule, point
`MOM6_ROOT` at your own clone:

```bash
git clone --depth 1 --recurse-submodules --shallow-submodules \
    -b <branch> https://github.com/TURBO-ESM/MOM6 /tmp/mom6-branch
MOM6_ROOT=/tmp/mom6-branch ./test_turbo_stack_with_spack_env.sh
```

`--shallow-submodules` is what carries `--depth 1` down into MOM6's own
submodules; with `--recurse-submodules` alone they are cloned at full depth.

CI uses the submodules, never a fetched branch: `cmake-build.yaml` takes a
`mom6_submodule` input and points `MOM6_ROOT` at it, so the build scripts see
nothing unusual. The job summary records the submodule path and its SHA.

---

## Where the build lands

With no `--build_dir`, a single-backend builder puts everything inside the
checkout you ran it from:

| Path | Contents |
|---|---|
| `build/default/` | turbo-stack's CMake build tree |
| `build/default/mom6_build/config_src/drivers/solo_driver/MOM6` | the standalone MOM6 executable |
| `deps/default/build/`, `deps/default/install/` | the dependencies built from `submodules/` |

`build_on_derecho.sh` is the exception: it keeps one build per compiler and
backend, in `build/<compiler>-<infra>/` (`build/gnu-TIM/` by default), with the
dependencies in that directory's `deps/{build,install}/`.

Passing `--build_dir DIR` moves both, the same way for all four builders: the
build tree to `DIR` and the dependencies to `DIR/deps/{build,install}/`. Both
locations are outside `bin/`, so a CMake build and a legacy mkmf build can
coexist.

The executable's path mirrors MOM6's own source layout, because MOM6 is added
with `add_subdirectory(... mom6_build)` and sets no `RUNTIME_OUTPUT_DIRECTORY`.

The end-to-end test drivers build each backend independently under
`$TURBO_BUILD_SYSTEM_TEST_DIR/turbo-stack-with-<backend>/` (deps in its `deps/` subdir).

An out-of-tree MOM6 source (`MOM6_ROOT`) is a build *input*, not a build
artifact, so it does not land here at all — see above.

In the explicit flow you pass the `build` and `install` roots straight to the
`turbo_build_*` wrappers, so any layout is possible.

## Running the unit tests

The [pFUnit](https://github.com/Goddard-Fortran-Ecosystem/pFUnit) suite in [`tests/`](../tests/) is **opt-in**. Add `--tests` to any of the single-backend builders to build the suite as well and run it under `ctest` once the build finishes:

```bash
qcmd -A <project_code> -- ./scripts/build_on_derecho.sh --tests
```

The run ends with `ctest`'s report — here from a CI run with the TIM backend, trimmed:

```text
Test project /path/to/turbo-stack/build/default
      Start  1: test_broadcast_int1D
 1/40 Test  #1: test_broadcast_int1D ...................   Passed    0.10 sec
      Start  2: test_broadcast_int320D
 2/40 Test  #2: test_broadcast_int320D .................   Passed    0.09 sec
...
      Start 40: test_create_mom_domain
40/40 Test #40: test_create_mom_domain .................   Passed    0.10 sec

100% tests passed, 0 tests failed out of 40

Total Test time (real) =   3.80 sec
```

The tests are MPI-aware — each declares the PE counts it runs on, e.g. `@test(npes=[4])`. They cover MOM6's infrastructure interface layer against whichever backend you built, not MOM6's ocean code itself. To re-run them without rebuilding, point `ctest` at the build tree (your `--build_dir`, if you gave one):

```bash
ctest --test-dir build/default
```

See [`tests/README.md`](../tests/README.md) for how to add one.

The end-to-end test drivers always pass `--tests` to the builder they run.

---

## The MOM6 ↔ protoMOMxx AMReX bridge

The C++ side of the AMReX kernels MOM6 calls from the `#ifdef _TIM` branches in
`src/core/MOM_continuity_PPM.F90` lives in protoMOMxx, under `src/mom_kernels/`. It
builds as two targets: `protoMOMxx::mom_kernels` (the kernels, AMReX only) and
`protoMOMxx::mom_bridge` (the `extern "C"` `turbotmp_*_bridge` functions, which link
`mom_kernels` and `TIM::tim`). These used to be TIM's `mom/cpp`, built behind a
TIM CMake option that `turbo_build_tim` always turned on. TIM no longer has that
code or that option.

For the TIM backend, Stage 1 runs `turbo_build_protomomxx` right after
`turbo_build_tim`, into the same install prefix. It configures protoMOMxx with
`-DPROTOMOM_KERNELS_ONLY=ON -DPROTOMOM_INSTALL=ON`, so it builds only the two
targets, uses the TIM just installed (through `find_package(TIM)`), and installs
`lib/cmake/protoMOMxx`. `build_dep` already puts that prefix on
`CMAKE_PREFIX_PATH`, so Stage 2 needs nothing extra. FMS2 builds never build
protoMOMxx.

Whether the `#ifdef _TIM` branches are *compiled and linked* is decided entirely in
MOM6, by two gates that between them need no flag from turbo-stack and no CI
plumbing:

| Gate | Mechanism | Effect |
|---|---|---|
| **Branch** | the CMake block exists only on `dev/turbo-debug` | the `dev/turbo` cells have no such block; nothing to switch off |
| **Backend** | `if(MOM6_INFRA STREQUAL "TIM")` in `src/CMakeLists.txt`, which runs `find_package(protoMOMxx REQUIRED COMPONENTS MOM_BRIDGE)` | FMS2 stays compiled out — it cannot provide `turbotmp_*_bridge` |

So the six CI cells resolve themselves:

| MOM6 source | backend | `_TIM` | links `protoMOMxx::mom_bridge` |
|---|---|---|---|
| `submodules/MOM6-classic` (`dev/turbo`), gcc and LLVM | FMS2 | no | no |
| `submodules/MOM6-classic` (`dev/turbo`), gcc and LLVM | TIM | no | no |
| `submodules/MOM6` (`dev/turbo-debug`) | FMS2 | no | no |
| `submodules/MOM6` (`dev/turbo-debug`) | TIM | **yes** | **yes** |

**Why protoMOMxx is built for every TIM build.** Because Stage 1 cannot know whether
the bridge is needed. Only the MOM6 source knows whether it carries the
`#ifdef _TIM` call sites, and Stage 1 never sees that source — `MOM6_ROOT` is
Stage 2's input. The three ways to find out are all worse than not asking:

| | |
|---|---|
| ask the caller | puts a per-lane conditional back into the CI workflow |
| grep the MOM6 source for `_TIM` | couples a dep builder to MOM6's internals |
| read the branch name | does not work — CI builds a detached ref, and detached HEAD is a submodule's normal state |

It also keeps `turbo_build_protomomxx` the same shape as its siblings: every
`turbo_build_*` wrapper takes a build dir and an install prefix and nothing else.
A condition here would make it the only builder that knows MOM6 exists, inverting
the layer contract above. Its cmake args are fixed, so a shared `--build_dir` never
rebuilds it just because the MOM6 source changed.

The cost, in the TIM cells that do not use it, is one protoMOMxx configure and five
C++ translation units (the two kernels, the two bridges and `turbotmp_helper`), and
**nothing on their link lines**: the bridge is a separate archive that only MOM6
pulls in. Worth revisiting if the kernels grow substantially, since that cost scales
with the number of kernels; the link-side cost does not.

**This buys compile + link coverage, not kernel correctness.** The guards wrap one
arm of a runtime dispatch (`ZONAL_EDGE_THICKNESS_MODE` and five siblings, each
defaulting to `TIMH_runFORTRAN`), so defining `_TIM` compiles that arm in without
executing it.

Exactly what it catches, on every build:

- the C++ kernel and bridge sources **compile**, as protoMOMxx installs them. Before
  the bridge was built for MOM6 they reached nothing a library build produced —
  TIM's `mom/cpp` was wired only into `test_mom` — so they could rot unnoticed.
- a missing or renamed export becomes a **link error**.

What it does **not** catch: signature or struct-layout drift. MOM6 declares the
bridge as `bind(C)` interface blocks, so the Fortran compiler checks each call site
against MOM6's *own* declaration, and the linker then matches `turbotmp_*_bridge`
by symbol name alone — `extern "C"` encodes no signature. The C-interop types
(`RealArray_C`, `IntArray_C`, `LogicalArray_C`, `Box_C`) are defined twice in TIM,
by the Fortran module `tim/fortran/turbotmp_bridge_c_types.F90` and the C header
`tim/cpp/turbotmp_bridge_c_types.h`. These are hand-maintained with no
`static_assert` or generated header between them, so a divergence in arity, type or
layout links cleanly and misbehaves at runtime. Closing that needs a real
cross-check (offset assertions, or generating the Fortran interfaces from the C
header) and is follow-on work.

**The legacy lane.** `build.sh` compiles the same `src/mom_kernels` (including
`turbotmp/`) into `libTIM.a`, for the TIM backend only, in the same `list_paths`
call as the TIM tree. It compiles none of protoMOMxx's driver, tests or
`extern/TIM`.

**Ordering.** MOM6 hard-errors at configure when `MOM6_INFRA=TIM` and
`protoMOMxx::mom_bridge` is absent. MOM6's switch to protoMOMxx and turbo-stack's
switch (protoMOMxx submodule, TIM bump, `turbo_build_protomomxx`) only work
together: with either one alone, the `dev/turbo-debug` × TIM cell fails to
configure. So they merge as a pair. Validate the pair first, merge the MOM6 side,
then merge turbo-stack straight away.

---

## Parallel build jobs

`--parallel N` / `-j N` on the orchestrators exports `CMAKE_BUILD_PARALLEL_LEVEL=N`. Every downstream `cmake --build` invocation (deps + turbo-stack) picks it up natively without any flag plumbing. You can also set `CMAKE_BUILD_PARALLEL_LEVEL` in your shell profile / qsub directive / CI config to skip the CLI flag entirely:

```bash
export CMAKE_BUILD_PARALLEL_LEVEL=32
scripts/build_with_spack_env.sh                       # no --parallel needed
```

When neither is set, cmake's own defaults apply: 1 for Make, nproc for Ninja.

`build_dep.sh` and `build_turbo_stack.sh` also accept their own `--parallel N` flag as a per-call override.

---

## Environment

None of the entry-point scripts take `cmake -D…` configure options on their
command line, so whatever their own flags (`--infra`, `--debug`, `--tests`, …) do
not select comes from the environment. The
two `--` pass-throughs above are not exceptions to that: `build_dep`'s carries
each dependency's canonical flags down from the `turbo_build_*` wrappers, and
`build_turbo_stack.sh`'s goes to `cmake --build`, not to configure.

### Toolchain selection — read by CMake itself

| Variable | Effect |
|---|---|
| `FC`, `CC`, `CXX` | the Fortran / C / C++ compiler. Unset, CMake searches `PATH`. |
| `FFLAGS`, `CFLAGS`, `CXXFLAGS` | seed `CMAKE_<LANG>_FLAGS`; the project appends its own flags on top. |
| `MPI_HOME` | hint for `find_package(MPI)` when the compiler wrappers are not on `PATH` — enough for a direct `build_turbo_stack.sh` run, but not for `build_with_system_toolchain.sh`, whose toolchain check requires the wrappers on `PATH`. |
| `NetCDF_ROOT` | hint for `FindNetCDF` when `nc-config` / `nf-config` are not on `PATH`. |
| `CMAKE_PREFIX_PATH` | where prebuilt dependencies are found. `build_dep` prepends each install prefix it creates. |
| `PFUNIT_DIR` | pFUnit's cmake dir. `build_dep` exports it because pFUnit installs into a versioned `PFUNIT-X.Y/` subdirectory that `find_package` will not walk into. |

> [!IMPORTANT]
> `FC`, `CC`, `CXX` and the `*FLAGS` are read **only on the first configure** of a
> build directory — CMake caches them. To change a compiler or a flag in a build
> directory you have already configured, rebuild with `--from-scratch`, which passes
> `cmake --fresh`.

The Fortran compiler must be one CMake identifies as GNU, Intel/IntelLLVM,
NVHPC/PGI or Flang/LLVMFlang: `cmake/TurboCompilerFlags.cmake` carries a flag set
per family and `FATAL_ERROR`s on anything else.

### turbo-stack's own

- `TURBO_STACK_ROOT` — normally **not set**; every entry point self-locates its
  own checkout (via `lib/common.sh`), so you build the checkout you run from.
  turbo-stack is a top-level orchestrator, so there is no "root override" — to
  build a different copy, run *its* scripts. If an exported `TURBO_STACK_ROOT`
  disagrees with the script's own location the script hard-errors (unset it)
  rather than silently using the other copy (the multi-checkout footgun).
- `SPACK_ROOT` — required for the spack flavor. But sourcing the shell startup script that spack provides for you should set this already.

Optional, for testing against local dev trees (see
[Building against a development tree or a branch](#building-against-a-development-tree-or-a-branch)):

- `MOM6_ROOT`, `FMS_ROOT`, `TIM_ROOT`, `PROTOMOMXX_ROOT` — hot-swap a co-developed repo's source
  (default: the pinned submodule). The container scripts mount each one that is set.
- `AMREX_ROOT`, `PFUNIT_ROOT` — the same, for the from-source builders only.
- `CMAKE_BUILD_PARALLEL_LEVEL` — default parallelism for every `cmake --build` in the pipeline (see "Parallel build jobs").

For the container scripts (see
[In a container](#in-a-container-a-ready-made-environment)):

- `TURBO_CI_IMAGE` — the image to run (default: the tag CI consumes). Naming one
  also turns off the refresh the default image gets on every run.
- `TURBO_CONTAINER_ENGINE` — the container CLI (default: `docker`).
- `TURBO_CI_HOME` — host directory mounted as the container's `HOME`, which keeps
  Spack's package cache between runs (default:
  `${XDG_CACHE_HOME:-~/.cache}/turbo-ci-home`).
