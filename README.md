[![turbo-stack CMake build](https://github.com/TURBO-ESM/turbo-stack/actions/workflows/turbo-cmake-container-tests.yaml/badge.svg)](https://github.com/TURBO-ESM/turbo-stack/actions/workflows/turbo-cmake-container-tests.yaml)
[![legacy mkmf build](https://github.com/TURBO-ESM/turbo-stack/actions/workflows/build-tests.yaml/badge.svg)](https://github.com/TURBO-ESM/turbo-stack/actions/workflows/build-tests.yaml)

# TURBO Stack

Welcome to the *TURBO Stack* repository, the central software hub for the TURBO project.
This repository brings together various components that make up the TURBO Stack, including:

 - [MOM6](https://github.com/TURBO-ESM/MOM6)
 - [TIM](https://github.com/TURBO-ESM/TIM) 
 - [FMS](https://github.com/TURBO-ESM/FMS)
 - [MARBL](https://github.com/marbl-ecosys/MARBL)
 - development and testing utilities
 - and future libraries and components that will be developed as part of the TURBO project.

> **There are two build systems.** This README documents the **CMake** build system, which is where new work should go. The original mkmf `build.sh` build still works and is still exercised in CI; it is documented in [`docs/legacy_build_system.md`](docs/legacy_build_system.md).

## Getting the code

Clone the repository along with all submodules:

```bash
git clone --recursive https://github.com/TURBO-ESM/turbo-stack.git
```

If you already cloned this repo but forgot the `--recursive` you can get the submodules at any time with:
```bash
git submodule update --init --recursive
```

## Quick start: build the MOM6 executable

One script takes you from a fresh clone to a MOM6 executable: it sets up the environment, builds the dependencies your environment did not supply, then configures and builds turbo-stack and MOM6 with CMake. Pick the one for your machine:

| Your machine | Command |
|---|---|
| Derecho (NCAR), Lmod modules | `scripts/build_on_derecho.sh` |
| Laptop / workstation, let Spack manage the toolchain | `scripts/build_with_spack_env.sh` |
| Laptop / workstation, toolchain already on `PATH` | `scripts/build_with_system_toolchain.sh` |
| Any x86-64 machine with AVX2 (Intel 2013+, AMD 2017+) and Docker or Podman, no toolchain at all | `scripts/build_with_container.sh` |

Each builds MOM6 against one [infrastructure backend](#choosing-an-infrastructure-backend), TIM is the default but you can change it by passing `--infra FMS2`. To build and test both backends in one go, see [Build and test both backends in one command](#build-and-test-both-backends-in-one-command). [`scripts/README.md`](scripts/README.md) explains how the build is put together, and its [Workflows](scripts/README.md#workflows) section is the full reference for these scripts.

### On Derecho

All the prerequisites are available on Derecho as Lmod modules, and `build_on_derecho.sh` loads them for you, so building the standalone MOM6 executable is:

```bash
cd turbo-stack/
qcmd -A <project_code> -- ./scripts/build_on_derecho.sh
```

`qcmd` puts the compile on a compute node — drop it if you are already inside an interactive job. The script runs `module purge` before loading its own modules, so any modules you loaded yourself are not used.

Once the build is complete, the executable is at `build/gnu-TIM/mom6_build/config_src/drivers/solo_driver/MOM6`. On Derecho each compiler and backend builds in its own directory, `build/<compiler>-<infra>/`: `--compiler intel` builds with Intel instead of the default GCC, and `--infra FMS2` with the FMS2 backend, so `--compiler intel --infra FMS2` lands in `build/intel-FMS2/`.

### On other machines

On a laptop or workstation, pick a script by where the toolchain — compilers, MPI, NetCDF and CMake — comes from:

```bash
scripts/build_with_spack_env.sh                # Spack supplies MPI, NetCDF and CMake
scripts/build_with_system_toolchain.sh         # you already have all of it on PATH
scripts/build_with_container.sh                # the CI container image supplies all of it
```

The Spack script needs only a compiler and a Spack clone; see [Getting layers 1 and 2 from Spack](scripts/README.md#getting-layers-1-and-2-from-spack). The system-toolchain script checks that `mpicc`, `mpifort` (or `mpif90`), `mpicxx` (or `mpic++`) and `cmake` are on `PATH`, and stops before building anything if one is missing; [Layer 1](scripts/README.md#layer-1--prerequisites-no-source-supplied-via-submodules) in the `scripts/` README lists what each prerequisite needs. The container script needs only Docker or Podman and a one-time login to the private image, and the image is x86-64 only; see [In a container](scripts/README.md#in-a-container-a-ready-made-environment).

On an Apple Silicon Mac, use the Spack script with Apple clang and Homebrew's gfortran, the setup CI tests on macOS 15 and 26; [Build on a Mac](scripts/README.md#build-on-a-mac-apple-silicon) has the steps.

### Build options

All four scripts take the same options and `-h` or `--help` on any of them prints them. Note `build_with_spack_env.sh` adds the option `--recreate-spack-env`, and `build_with_container.sh` adds `--image`, `--pull`, `--no-pull` and `--shell`. The output for `build_on_derecho.sh`:

```text
$ scripts/build_on_derecho.sh --help
Usage: ./scripts/build_on_derecho.sh [options]

`TURBO_STACK_ROOT` is self-located from this script (build the checkout you run
from). See scripts/README.md for the dependency layer model.  Derecho's Lmod
modules provide only Layer 1, so this builder builds Layer 2 (pFUnit/AMReX) and
Layer 3 (FMS/TIM) from the submodules, then builds turbo-stack (Layer 4).

Optional environment variables (hot-swap a dep's source; default = submodule):
  MOM6_ROOT / FMS_ROOT / TIM_ROOT / PROTOMOMXX_ROOT   out-of-tree source overrides

Options:
  --compiler gnu|intel    Compiler toolchain to load (default: gnu):
                          gnu = GCC + OpenMPI, intel = Intel oneAPI + Cray
                          MPICH.
  --debug                 Build with CMAKE_BUILD_TYPE=Debug (passed through)
  --from-scratch          Delete this build's dependencies and turbo-stack
                          build, then build everything again.  Your toolchain
                          is kept.
  --ninja                 Use Ninja generator (passed through)
  --infra FMS2|TIM        Infrastructure backend (default: TIM, passed
                          through to build_turbo_stack.sh).
  --tests                 Also build pFUnit + the unit-test suite and run
                          ctest (default: off -- a plain build produces just
                          the executable, and pFUnit is not built).
  --build_dir DIR         Build directory for turbo-stack itself (passed
                          through to build_turbo_stack.sh).  Also controls
                          where from-source dep cmake builds + installs
                          land: $DIR/deps/build/<name>/ and
                          $DIR/deps/install/.  Default:
                          $TURBO_STACK_ROOT/build/<compiler>-<infra>
                          (e.g. build/gnu-TIM), so each compiler and backend
                          keeps its own build.
  --parallel N, -j N      Parallel build jobs.  Exported as
                          CMAKE_BUILD_PARALLEL_LEVEL so every downstream
                          `cmake --build` invocation (deps + turbo-stack)
                          picks it up natively, without any flag plumbing.
                          When omitted, cmake's own defaults apply (1 for
                          Make, nproc for Ninja).
  -h, --help              Print this usage text and exit.

Examples:
  build_on_derecho.sh                               # TIM backend, build the executable
  build_on_derecho.sh --tests                       # also build + run the unit tests
  build_on_derecho.sh --infra FMS2                  # FMS2 backend instead of TIM
  build_on_derecho.sh --compiler intel              # Intel instead of GCC, in build/intel-TIM
  build_on_derecho.sh --debug --from-scratch        # Debug build from scratch (deps + turbo-stack)

The MOM6 executable lands at <build dir>/mom6_build/config_src/drivers/solo_driver/MOM6,
where examples/*/job-derecho.sh look for it.
```

If we add, remove, or change options we will try to keep the above list up to date. But each script's own `--help` is authoritative if this copy ever falls behind it.

### Choosing an infrastructure backend

MOM6 is built against one infrastructure backend, picked with `--infra`: `TIM`
(the default, backed by AMReX) or `FMS2`. See
[Layer 3 — Infrastructure backend](scripts/README.md#layer-3--infrastructure-backend)
in the `scripts/` README for how the choice works.

### Where the build lands

By default the build lands inside your checkout: turbo-stack's build tree, MOM6
executable included, in `build/default/`, and the dependencies it built in
`deps/default/`. `build_on_derecho.sh` instead keeps one directory per compiler
and backend, `build/<compiler>-<infra>/`, with its dependencies in that
directory's `deps/`. `--build_dir DIR` moves both — see
[Where the build lands](scripts/README.md#where-the-build-lands) in the
`scripts/` README.

### Running the unit tests

Add `--tests` to any of the build commands above to also build the
[pFUnit](https://github.com/Goddard-Fortran-Ecosystem/pFUnit) suite in
[`tests/`](tests/) and run it under `ctest`. See
[Running the unit tests](scripts/README.md#running-the-unit-tests) in the
`scripts/` README for what a run prints and how to re-run the suite, and
[`tests/README.md`](tests/README.md) for how to add a test.

### Running example experiments

[`examples/`](examples/) holds ready-to-run standalone MOM6 configurations
(`double_gyre`, `benchmark`, CESM grids, …). Run the executable from inside the
example directory so it picks up that experiment's `MOM_input`, `input.nml` and
`diag_table`. The path below is for `build_with_spack_env.sh`,
`build_with_system_toolchain.sh` or `build_with_container.sh`, which build at
`build/default/` unless told otherwise; on Derecho, use
`build/<compiler>-<infra>/` instead (`build/gnu-TIM/` for the quick-start
command above):

```bash
cd examples/double_gyre/
../../build/default/mom6_build/config_src/drivers/solo_driver/MOM6
```

For computationally more expensive examples, such as `benchmark`, run MOM6 in
parallel:

```bash
mpirun ../../build/default/mom6_build/config_src/drivers/solo_driver/MOM6
```

Example job submission scripts are provided in all of the example directories.
Make sure to adjust the project code. Each `job-derecho.sh` runs the
`build_on_derecho.sh` build named by the `COMPILER` and `INFRA` set at its top
(`intel` and `FMS2` by default, not the quick-start command's `gnu`/`TIM`), at
`build/<compiler>-<infra>/`. Build with `scripts/build_on_derecho.sh --compiler
intel --infra FMS2` to match the example scripts as shipped, or edit
`COMPILER`/`INFRA` at the top of the job script to match whatever you already
built.

Once the run is complete, the model output files will be in the example
directory. To *archive* them:

```bash
make archive
```

This will create a copy of the output files in the `archive/` directory, with a
timestamp indicating when the archive was created. To clean up an example
directory, i.e., to remove all untracked output files (except the archive):

```bash
make clean
```

## Build and test both backends in one command

There are high level drivers at the repo root that build **and** `ctest` both backends (TIM and FMS2), each in its own build directory, and print a per-backend matrix and PASS/FAIL verdict. Artifacts go under `$TURBO_BUILD_SYSTEM_TEST_DIR` (default `${TMPDIR:-/tmp}/turbo_build_system_test`, and a directory of its own for the container driver), so with the default they write nothing into your checkout. However a Derecho batch job's PBS log is written in the directory where you launched the job:

```bash
./test_turbo_stack_with_spack_env.sh            # Spack toolchain
./test_turbo_stack_with_system_toolchain.sh     # your own toolchain on PATH
./test_turbo_stack_on_derecho.sh                # Derecho (qsub or interactive)
./test_turbo_stack_with_container.sh            # the CI container image
```

`--only FMS2|TIM` narrows to one backend; `--from-scratch` wipes that artifact directory first. The matrix reports the commit and branch of turbo-stack, MOM6, TIM, FMS and protoMOMxx (plus the image, for the container driver), and whether each came from its pinned submodule or from an override, so a log says exactly what was tested. A build summary at the end of the run gives the PASS / FAIL verdict for each backend. 

See [Build and test both backends, one command](scripts/README.md#build-and-test-both-backends-one-command)
in the `scripts/` README for the full reference on each of these.

To build or test against your own MOM6, TIM or FMS tree instead of the pinned
submodule, see [Building against a development tree or a branch](scripts/README.md#building-against-a-development-tree-or-a-branch)
in the `scripts/` README.

### As a batch job on Derecho

```bash
qsub test_turbo_stack_on_derecho.sh
```

That driver is a true one liner: it carries its own PBS directives (turbo project code, one node, 128 cores, one hour run time, etc.), then for each backend in turn — TIM and FMS2 — runs [`build_on_derecho.sh`](#on-derecho) with the unit tests switched on: it loads some dependencies using Derecho's modules, builds the remaining dependencies from the pinned submodules, builds MOM6, and runs the pFUnit suite. Each backend gets its own build directory, and the run ends with a PASS / FAIL verdict for each.

It is deliberately self-contained: nothing from your login shell reaches the job, scripts run `module purge` before loading their own set of modules (so any modules you loaded yourself prior to launch will not be used), and no `#PBS -V` so environment variables don't make it into the job. The builds land outside your checkout; the one file PBS writes where you submitted from is the job log, `turbo-stack-on-derecho-test.o<jobid>`. A per-backend log sits alongside the builds.

To change the project code or walltime, or where the builds are written, see
[Submitting the Derecho driver as a batch job](scripts/README.md#submitting-the-derecho-driver-as-a-batch-job)
in the `scripts/` README.

## Continuous integration

CI covers both build systems in separate lanes:

| Lane | Workflows | Build system |
|---|---|---|
| CMake | `turbo-cmake-container-tests.yaml` (via the reusable `cmake-build.yaml`) | `scripts/build_with_spack_env.sh` in a prebuilt `turbo-ci` image |
| CMake on macOS | `turbo-cmake-macos-tests.yaml` | `./test_turbo_stack_with_spack_env.sh` on GitHub's Apple Silicon runners (macOS 15 and 26), with a Spack environment built on the runner and cached |
| legacy | `build-tests.yaml`, `build-tests-iturbo.yaml`, `unit-tests.yaml`, `matrix-compiler-smoketest.yaml`, `code-coverage-reports.yaml` | `./build.sh` in the NCAR CISL dev containers |

The CMake lane runs both MOM6 submodules -- `submodules/MOM6` (MOM6's
`dev/turbo-debug`) and `submodules/MOM6-classic` (`dev/turbo`) -- each
against both backends, plus two cells that build `dev/turbo` with LLVM. Both
are pinned commits, so CI builds only MOM6 commits this repo records; see
[`scripts/README.md`](scripts/README.md#the-two-mom6-submodules-devturbo-and-devturbo-debug). Refreshing the CI images
after a `spack/spack.yaml` change is a manual step — see
[`docker/README.md`](docker/README.md). When a script it uses changes,
`container-driver-scripts.yaml` also runs `./test_turbo_stack_with_container.sh`
on the runner host, since the CMake lane enters the image without the container
scripts.

## Going further

| Document | What it covers |
|---|---|
| [`scripts/README.md`](scripts/README.md) | **The full build-system reference** — how the build is put together, the dependency layers and what you supply for each, the two-stage pipeline, `build_dep`, building against a development tree, parallelism, every environment variable |
| [`docs/legacy_build_system.md`](docs/legacy_build_system.md) | The original mkmf `build.sh` build system |
| [`tests/README.md`](tests/README.md) | Writing and adding pFUnit unit tests |
| [`docker/README.md`](docker/README.md) | The CI container images, building in them locally, and the workflows that build and consume them |
| [`examples/README.md`](examples/README.md) | Running and archiving the example experiments |
| `docs/*.dot` | Sources for the build-system figures, which `scripts/README.md` uses. After editing one, re-render and commit the PNG: `dot -Tpng -o docs/<name>.png docs/<name>.dot`. Each figure's `*_prompt.md` records what it must show |
