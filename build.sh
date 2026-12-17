#!/bin/bash -e

# Save various paths to use as shortcuts
ROOTDIR=$(pwd -P)
MKMF_ROOT=${ROOTDIR}/build-utils/mkmf
TEMPLATE_DIR=${ROOTDIR}/build-utils/makefile-templates
# MOM6 source: $MOM6_ROOT if set (as in the CMake scripts), else the dev/turbo-debug
# submodule. submodules/MOM6-classic holds dev/turbo:
#   MOM6_ROOT=$PWD/submodules/MOM6-classic ./build.sh ...
# Made absolute here: the build cds into $BLD_PATH subdirectories before mkmf
# expands MOM_ROOT, so a relative MOM6_ROOT would no longer resolve.
if [[ -n "${MOM6_ROOT:-}" ]]; then
  MOM_ROOT=$(cd "${MOM6_ROOT}" && pwd -P) || { echo "MOM6_ROOT='${MOM6_ROOT}' is not a directory" >&2; exit 1; }
else
  MOM_ROOT=${ROOTDIR}/submodules/MOM6
fi
AMREX_ROOT=${ROOTDIR}/submodules/amrex
INFRA_ROOT=${ROOTDIR}/submodules/infra/TIM
PROTOMOM_KERNELS_ROOT=${ROOTDIR}/submodules/protoMOMxx/src/mom_kernels
PFUNIT_ROOT=${ROOTDIR}/submodules/pFUnit
UNIT_TEST_UTIL_DIR=${ROOTDIR}/build-utils/unit-test-utils
UNIT_TEST_ROOT=${ROOTDIR}/tests-legacy

# Default values for CLI arguments
COMPILER="intel"
MACHINE="ncar"
INFRA="TIM"
MEMORY_MODE="dynamic_symmetric"
OFFLOAD=0 # False
DEBUG=0 # False
CODECOV=0 # False
OVERRIDE=0 # False
UNIT_TESTS_ONLY=0 # False
CMAKE_BUILD_TYPE="Release"

# Find valid values for INFRA
for dir in `ls -d ${ROOTDIR}/submodules/infra/*`; do
  if [ ! -z "${VALID_INFRA}" ]; then
    VALID_INFRA="${VALID_INFRA}, `(basename ${dir})`"
  else
    VALID_INFRA=`(basename ${dir})`
  fi
done

# Parse command line arguments
while [[ "$#" -gt 0 ]]; do
    case $1 in
        --help)
            echo "Usage: $0 [--compiler <compiler>] [--machine <machine>] [--memory-mode <memory_mode>] [--infra <infra>] [--codecov] [--offload] [--debug] [--override]"
            echo "Build script for MOM6 with FMS2 or TIM infrastructure"
            echo "Can run infrastructure layer unit tests instead of building the full MOM6 executable"
            echo "  --compiler <compiler>        Compiler to use (default: intel)"
            echo "  --machine <machine>          Machine type (default: ncar)"
            echo "  --memory-mode <memory_mode>  Memory mode (default: dynamic_symmetric)"
            echo "  --infra <infra>              Subdirectory of config_src/infra/ to build"
            echo "                               (valid values [${VALID_INFRA}]; default: TIM)"
            echo "  --codecov                    Enable code coverage (default: disabled)"
            echo "  --debug                      Enable debug mode (default: disabled)"
            echo "  --override                   If a build already exists, clear it and rebuild (default: false)"
            echo "  --unit-tests-only            Build infrastructure unit tests rather than MOM6 executable (default: false)"
            echo "  --offload                    Enable GPU offload instead of host only CPU mode (default: false)"
            echo "  --amrex <path_to_amrex>      Specifies the path to search for a pre-installed build of amrex"
            echo "  --pfunit <path_to_pfunit>    Specified the path to search for a pre-installed build of pfunit"
            echo "  --jobs <num_jobs>            Sets the number of jobs to use for make/cmake calls."
            echo "Examples:"
            echo "  $0 --compiler nvhpc --machine ncar"
            echo "  $0 --memory-mode dynamic_nonsymmetric"
            echo "  $0 --compiler gnu --codecov"
            exit 0 ;;
        --compiler)
            COMPILER="$2"
            shift ;;
        --machine)
            MACHINE="$2"
            shift ;;
        --memory-mode)
            MEMORY_MODE="$2"
            shift ;;
        --codecov)
            CODECOV=1 ;;
        --offload)
            OFFLOAD=1 ;;
        --debug)
            DEBUG=1
            CMAKE_BUILD_TYPE="Debug" ;;
        --override)
            OVERRIDE=1 ;;
        --infra)
            INFRA="$2"
            INFRA_ROOT=${ROOTDIR}/submodules/infra/${INFRA}
            if [[ ! -d "${INFRA_ROOT}" ]]; then
              echo "--infra option ${INFRA} not valid.  Valid options are [${VALID_INFRA}]."
              exit 1
            fi
            shift ;;
        --jobs)
            JOBS="$2"
            if [[ ! "${JOBS}" =~ ^[0-9]+$ ]]; then
                echo "--jobs option ${JOBS} not a valid positive integer."
                exit 1
            fi
            if [[ ! "${JOBS}" -gt 0 ]]; then
                echo "--jobs option ${JOBS} not greater than 0."
                exit 1
            fi
            shift ;;
        --amrex)
            AMREX_INSTALL_PATH="$2"
            if [ ! -d "${AMREX_INSTALL_PATH}" ]; then
              echo "--amrex path ${AMREX_INSTALL_PATH} not valid"
              exit 1
            fi
            if [[ ! -d "${AMREX_INSTALL_PATH}/include" && ! -d "${AMREX_INSTALL_PATH}/lib" ]]; then
              echo "${AMREX_INSTALL_PATH} is valid but not built/installed (include and lib directories missing."
              echo "Please follow the AMReX instructions and re-run the TURBO build."
              exit 1
            fi
            shift ;;
        --pfunit)
            PFUNIT_INSTALL_PATH="$2"
            if [ ! -d "${PFUNIT_INSTALL_PATH}" ]; then
              echo "--pfunit path ${PFUNIT_INSTALL_PATH} not valid"
              exit 1
            fi
            if [[ ! -d "${PFUNIT_INSTALL_PATH}/include" && ! -d "${PFUNIT_INSTALL_PATH}/lib" ]]; then
              echo "${PFUNIT_INSTALL_PATH} is valid but not built/installed (include and lib directories missing."
              echo "Please follow the pFUnit instructions and re-run the TURBO build."
              exit 1
            fi
            shift ;;
        --unit-tests-only)
            UNIT_TESTS_ONLY=1 ;;
        *)
            echo "Unknown parameter passed: $1"
            echo "Usage: $0 [--compiler <compiler>] [--machine <machine>] [--memory-mode <memory_mode>] [--codecov]  [--offload] [--debug] [--override] [--pfunit <path_to_pfunit>] [--amrex <path_to_amrex>] [--unit-tests-only]"
            exit 1 ;;
    esac
    shift
done

echo "Starting build at $(date)"
echo "Compiler: $COMPILER"
echo "Machine: $MACHINE"
echo "Memory mode: $MEMORY_MODE"
echo "Code coverage enabled?: $CODECOV"
echo "Offloading: $OFFLOAD"
echo "Debug mode: $DEBUG"
echo "Override existing build?: $OVERRIDE"
LIBINFRA=libinfra-${INFRA}.a
echo "Infrastructure library: $LIBINFRA"

TEMPLATE=${TEMPLATE_DIR}/${MACHINE}-${COMPILER}.mk

# Throw error if template does not exist:
if [ ! -f $TEMPLATE ]; then
  echo "ERROR: Template file $TEMPLATE does not exist."
    echo "Templates are based on the machine and compiler arguments: machine-compiler.mk. Available templates are:"
    ls ${TEMPLATE_DIR}/*.mk
    echo "Exiting."
  exit 1
fi

# Throw error if memory mode is not in [dynamic_symmetric, dynamic_nonsymmetric]
if [[ "$MEMORY_MODE" != "dynamic_symmetric" && "$MEMORY_MODE" != "dynamic_nonsymmetric" ]]; then
  echo "ERROR: Invalid memory mode '$MEMORY_MODE'. Valid options are 'dynamic_symmetric' or 'dynamic_nonsymmetric'."
  exit 1
fi

# Throw error if code coverage is enabled but compiler is not gnu or gcc
# This check can be relaxed if and when CODECOV is taken into account in other makefile templates.
# See ncar-gnu.mk as an example.
if [[ $CODECOV -eq 1 && ( "$COMPILER" != "gnu" && "$COMPILER" != "gcc" ) ]]; then
  echo "ERROR: Code coverage can only be enabled with the GNU/GCC compiler."
  exit 1
fi

# Throw error if code coverage is enabled but machine is not ncar or container
# This check can be relaxed if and when CODECOV is taken into account in other makefile templates.
# See ncar-gnu.mk as an example.
if [[ $CODECOV -eq 1 && ( "$MACHINE" != "ncar" && "$MACHINE" != "container" ) ]]; then
  echo "ERROR: Code coverage can only be enabled on the NCAR or container machine."
  exit 1
fi

# Cannot specify --codecov with --debug
if [[ $CODECOV -eq 1 && $DEBUG -eq 1 ]]; then
  echo "ERROR: Cannot specify --codecov with --debug."
  echo "Please choose one of the two options."
  exit 1
fi

if [[ $OFFLOAD -eq 1 && ( "$MACHINE" != "ncar" || "$COMPILER" != "nvhpc" ) ]]; then
  echo "ERROR: Offloading can only be enabled on NCAR machines with NVHPC compiler."
  exit 1
fi

# Check if JOBS was defined by the user, if not then set according to machine specs.
if [ -z "${JOBS}"  ]; then
    # Set -j option based on the MACHINE argument.
    case $MACHINE in
        "homebrew" )
            JOBS=2
            ;;
        "ubuntu" )
            JOBS=4
            ;;
        "ncar")
            JOBS=8
            ;;
        *)
            JOBS=4
            echo "Unknown machine type for make -j option: ${MACHINE}; defaulting to JOBS=${JOBS}"
            ;;
    esac
fi
echo "Using ${JOBS} jobs"

BLD_PATH=${ROOTDIR}/bin/${COMPILER}/MOM6_using_${INFRA}

# If override is set, remove existing build directory
if [ $OVERRIDE -eq 1 ]; then
  if [ -d ${BLD_PATH} ]; then
    echo "Removing existing build directory: ${BLD_PATH}"
    rm -rf ${BLD_PATH}
  fi
fi

# Create build directory if it does not exist
if [ ! -d ${BLD_PATH} ]; then
  mkdir -p ${BLD_PATH}
fi

# Load modules for NCAR machines
if [ "$MACHINE" == "ncar" ]; then
  HOST=$(hostname)
  # Load modules if on derecho
  if [ ! "${HOST:0:5}" == "crhtc" ] && [ ! "${HOST:0:6}" == "casper" ]; then
    module reset
    case $COMPILER in
      "intel" )
        module load ncarenv/25.10 intel/2025.2.1 ncarcompilers/1.1.0 hdf5/1.14.6 netcdf/4.9.3 parallelio/2.6.8 cmake
        ;;
      "gnu" )
        module load ncarenv/25.10 gcc/14.3.0 ncarcompilers/1.1.0 hdf5/1.14.6 netcdf/4.9.3 parallelio/2.6.8 cmake
        ;;
      "nvhpc" )
        module load ncarenv/25.10 cuda/12.9.0 hdf5/1.14.6 nvhpc/25.9 ncarcompilers/1.1.0 netcdf/4.9.3 parallelio/2.6.8 cmake
        ;;
      *)
        echo "Not loading any special modules for ${COMPILER}"
        ;;
    esac
  fi
fi

MOM6_infra_files=${MOM_ROOT}/{config_src/memory/${MEMORY_MODE},config_src/infra/${INFRA}}
# MARBL is named from ROOTDIR, not as ../MARBL beside MOM_ROOT, so a MOM6_ROOT
# outside submodules/ still finds it.
# ORDER MATTERS: MARBL's src must come BEFORE config_src/external. MOM6 ships
# stubs of four MARBL modules in config_src/external/MARBL/ (marbl_constants_mod,
# marbl_interface, marbl_interface_public_types, marbl_logging), and list_paths
# keeps only the first file with a given basename. MARBL first means the real
# modules are compiled and the stubs dropped; the other way round, the real
# MARBL sources that have no stub (e.g. marbl_pft_mod) compile against the stubs
# and fail ("Symbol 'c1' ... not found in module 'marbl_constants_mod'").
MOM6_src_files="${MOM_ROOT}/{config_src/memory/${MEMORY_MODE},config_src/drivers/solo_driver,pkg/CVMix-src/src/shared,pkg/GSW-Fortran/modules}/ ${ROOTDIR}/submodules/MARBL/src/ ${MOM_ROOT}/{config_src/external,src/{*,*/*}}/"

# 0) Build AMReX if needed; also set -D_TIM for MOM6 build
if [[ "${INFRA}" == "TIM" ]]; then
  # ParallelIO (PIO2) dependency for TIM. Resolution order: caller-provided
  # PIO_INSTALL_PATH, the Derecho parallelio module (NCAR_ROOT_PARALLELIO),
  # a prebuilt install advertised via PIO (set by both the CI containers and
  # the Derecho module), and finally a download-and-build of the pinned
  # source tarball.
  if [[ -z "${PIO_INSTALL_PATH}" && -n "${NCAR_ROOT_PARALLELIO}" ]]; then
    PIO_INSTALL_PATH="${NCAR_ROOT_PARALLELIO}"
  fi
  if [[ -z "${PIO_INSTALL_PATH}" && -n "${PIO}" ]]; then
    PIO_INSTALL_PATH="${PIO}"
  fi
  if [[ -z "${PIO_INSTALL_PATH}" ]]; then
    echo "Path to ParallelIO not declared.  Downloading and building libpioc."
    cd "${BLD_PATH}"
    mkdir -p parallelio
    cd parallelio

    PIO_INSTALL_PATH="$(pwd)/install"

    # Redeclaring variables needed because they are not exported
    TEMPLATE=${TEMPLATE}                   \
    JOBS=${JOBS}                           \
    PIO_SRC_PATH=$(pwd)/src                \
    PIO_BLD_PATH=$(pwd)/build              \
    CMAKE_BUILD_TYPE=${CMAKE_BUILD_TYPE}   \
    PIO_INSTALL_PATH=${PIO_INSTALL_PATH}   \
      make -j${JOBS} -C ${ROOTDIR}/build-utils/pio-utils/ build_pio
  fi
  # libpioc may live in lib or lib64 depending on the install layout.
  PIO_LIB_DIR="lib"
  if [[ ! -e "${PIO_INSTALL_PATH}/lib/libpioc.a" && ! -e "${PIO_INSTALL_PATH}/lib/libpioc.so" && -d "${PIO_INSTALL_PATH}/lib64" ]]; then
    PIO_LIB_DIR="lib64"
  fi
  PIO_INCLUDE_FLAGS="-I${PIO_INSTALL_PATH}/include"
  PIO_LINK_FLAGS="-L${PIO_INSTALL_PATH}/${PIO_LIB_DIR} -lpioc"

  # Check if AMREX_INSTALL_PATH was provided or if need to build from submodule first.
  if [[ -z "${AMREX_INSTALL_PATH}" ]]; then
    echo "Path to AMReX not declared.  Building AMReX through submodule."
    cd "${BLD_PATH}"
    mkdir -p amrex
    cd amrex

    AMREX_INSTALL_PATH="$(pwd)/install"

    # Redeclaring variables needed because they are not exported
    TEMPLATE=${TEMPLATE}                     \
    JOBS=${JOBS}                             \
    AMREX_ROOT=${AMREX_ROOT}                 \
    AMREX_BLD_PATH=$(pwd)/build              \
    CMAKE_BUILD_TYPE=${CMAKE_BUILD_TYPE}     \
    AMREX_INSTALL_PATH=${AMREX_INSTALL_PATH} \
      make -j${JOBS} OFFLOAD=${OFFLOAD} -C ${ROOTDIR}/build-utils/amrex-utils/ build_amrex
  fi
  AMREX_LINK_FLAGS="-L${AMREX_INSTALL_PATH}/lib -lamrex"
  AMREX_INCLUDE_FLAGS="-I${AMREX_INSTALL_PATH}/include"

  FFLAGS="-D_TIM"
fi

# 0a) Build pFUnit if needed
if [[ "${UNIT_TESTS_ONLY}" == "1" ]]; then
  if [[ -z "${PFUNIT_INSTALL_PATH}" ]]; then
    echo "Path to pFUnit not declared.  Building pFUnit through submodules."
    cd "${BLD_PATH}"
    mkdir -p pFUnit
    cd pFUnit

    PFUNIT_INSTALL_PATH="$(pwd)/install"

    # Redeclaring variables needed because they are not exported
    TEMPLATE=${TEMPLATE}                       \
    JOBS=${JOBS}                               \
    PFUNIT_ROOT=${PFUNIT_ROOT}                 \
    PFUNIT_BLD_PATH=$(pwd)/build               \
    CMAKE_BUILD_TYPE=${CMAKE_BUILD_TYPE}       \
    PFUNIT_INSTALL_PATH=${PFUNIT_INSTALL_PATH} \
    PATCH_FILE=${ROOTDIR}/build-utils/pfunit-utils/AssertIntFix_v4.15.0.patch \
      make -j${JOBS} -C ${ROOTDIR}/build-utils/pfunit-utils/ build_pfunit
  fi
fi

# 1) Build Underlying Infrastructure Library
if [[ "${INFRA}" == "TIM" ]]; then
  # TIM's C++ includes headers in another directory by their path from tim/cpp
  # (e.g. "core/tim_abort.hpp"), the include root its CMake build and install
  # layout use. mkmf only emits -I for the directory holding each header
  # (tim/cpp/core), which can't resolve those, so name the root explicitly.
  INFRA_INCLUDE_FLAGS="${AMREX_INCLUDE_FLAGS} ${PIO_INCLUDE_FLAGS} -I${INFRA_ROOT}/tim/cpp"
  INFRA_LINKING_FLAGS="${AMREX_LINK_FLAGS} ${PIO_LINK_FLAGS}"

  # The MOM C++ kernels and the turbotmp_*_bridge functions MOM6 calls under
  # -D_TIM live in protoMOMxx. Compile only its src/mom_kernels (which includes
  # turbotmp/) into libTIM.a. The protoMOMxx root would also pull in its
  # driver, tests and extern/TIM.
  if [[ ! -d "${PROTOMOM_KERNELS_ROOT}" ]]; then
    echo "ERROR: ${PROTOMOM_KERNELS_ROOT} does not exist."
    echo "The TIM build needs the protoMOMxx submodule. Initialize it with:"
    echo "  git submodule update --init --recursive"
    exit 1
  fi
  INFRA_EXTRA_PATHS="${PROTOMOM_KERNELS_ROOT}"
fi

cd ${BLD_PATH}
mkdir -p ${INFRA}
cd ${INFRA}
# One list_paths call: each call overwrites path_names. list_paths also keeps
# only the first file with a given basename, so a file in INFRA_EXTRA_PATHS
# with the same name as one in INFRA_ROOT is silently dropped.
${MKMF_ROOT}/list_paths ${INFRA_ROOT} ${INFRA_EXTRA_PATHS}
${MKMF_ROOT}/mkmf -t ${TEMPLATE} -p lib${INFRA}.a -o "${INFRA_INCLUDE_FLAGS}" -l "${INFRA_LINKING_FLAGS}" -c "-Duse_libMPI -Duse_netCDF -DSPMD" path_names
make -j${JOBS} DEBUG=${DEBUG} CODECOV=${CODECOV} OFFLOAD=${OFFLOAD} lib${INFRA}.a


LINKING_FLAGS="-L../MOM6-infra -linfra-${INFRA} -L../${INFRA} -l${INFRA}"
INCLUDE_OPTS="-I../${INFRA} -I../MOM6-infra"
if [[ "${INFRA}" == "TIM" ]]; then
  INCLUDE_OPTS="${INCLUDE_OPTS} ${AMREX_INCLUDE_FLAGS} ${PIO_INCLUDE_FLAGS}"
  # -lstdc++ link flag needed for older compilers (especially non llvm based ones)
  LINKING_FLAGS="${LINKING_FLAGS} -lstdc++ ${AMREX_LINK_FLAGS} ${PIO_LINK_FLAGS}"
fi

# 2) Build MOM6 infra
cd ${BLD_PATH}
mkdir -p MOM6-infra
cd MOM6-infra
expanded=$(eval echo ${MOM6_infra_files})
${MKMF_ROOT}/list_paths -l ${expanded}
${MKMF_ROOT}/mkmf -t ${TEMPLATE} -o "${INCLUDE_OPTS}" -p ${LIBINFRA} -c "-Duse_libMPI -Duse_netCDF -DSPMD" path_names
make -j${JOBS} DEBUG=${DEBUG} CODECOV=${CODECOV} OFFLOAD=${OFFLOAD} ${LIBINFRA}

# 3) Build unit tests or MOM6
if [ $UNIT_TESTS_ONLY -eq 1 ]; then
  cd ${BLD_PATH}
  mkdir -p unit-tests
  cd unit-tests

  # Redeclaring variables needed because they are not exported
  TEMPLATE=${TEMPLATE}                                   \
  JOBS=${JOBS}                                           \
  TEST_BUILD_DIR=$(pwd)                                  \
  PFUNIT_INSTALL_PATH=${PFUNIT_INSTALL_PATH}             \
  AMREX_INSTALL_PATH=${AMREX_INSTALL_PATH}               \
  NetCDF_C_PREFIX_PATH=$(nc-config --prefix)             \
  NetCDF_Fortran_PREFIX_PATH=$(nf-config --prefix)       \
  PATH_TO_BACKEND_LIB="${BLD_PATH}/${INFRA}"             \
  PATH_TO_LIBINFRA="${BLD_PATH}/MOM6-infra"              \
  LIB_INFRA=${INFRA}                                     \
  CMAKE_BUILD_TYPE=${CMAKE_BUILD_TYPE}                   \
    make -j${JOBS} -C ${UNIT_TEST_ROOT} build_unit_tests
else
  cd ${BLD_PATH}
  mkdir -p MOM6
  cd MOM6
  expanded=$(eval echo ${MOM6_src_files})
  ${MKMF_ROOT}/list_paths -l ${expanded}
  ${MKMF_ROOT}/mkmf -t ${TEMPLATE} -o "${INCLUDE_OPTS}" -p MOM6 -l "${LINKING_FLAGS}" -c "${FFLAGS} -Duse_libMPI -Duse_netCDF -DSPMD" path_names
  # Append a recipe-less dependency rule so the library timestamps are tracked,
  # and so a relink is triggered when the infra libraries are rebuilt.
  echo "MOM6: ../MOM6-infra/${LIBINFRA} ../${INFRA}/lib${INFRA}.a" >> Makefile
  make -j${JOBS} DEBUG=${DEBUG} CODECOV=${CODECOV} OFFLOAD=${OFFLOAD} MOM6
fi

echo "Finished build at $(date)"
