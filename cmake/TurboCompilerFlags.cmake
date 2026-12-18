# Fortran compiler flags for all TurboStack targets.
# Requires TurboOptions.cmake to be included first.
#
# Flags are applied via add_compile_options() scoped to Fortran only.
# All targets in this project inherit them from the top-level scope.

if(NOT CMAKE_Fortran_COMPILER_ID)
    message(FATAL_ERROR "No Fortran compiler detected. Ensure FC is set before invoking CMake.")
endif()

# --- Compiler-specific flags ---
if(CMAKE_Fortran_COMPILER_ID MATCHES "GNU")
    set(_turbo_fortran_flags
        -fdefault-real-8 -fdefault-double-8
        -fconvert=big-endian
        -fcray-pointer -ffree-line-length-none -fno-range-check -fallow-argument-mismatch
        # Disable FMA contraction, matching -no-fma (Intel) and -Mnofma (NVHPC)
        # below, so Fortran results are bit-for-bit with the TIM C++ kernels.
        -ffp-contract=off
    )

    # Release at -O2, as the legacy mkmf template (ncar-gnu.mk) builds, instead
    # of CMake's GNU default of -O3. At -O3 gfortran vectorizes loops that call
    # sin/exp/cos into glibc's libmvec (_ZGVbN2v_*), which rounds differently
    # from the scalar libm that the TIM C++ kernels call, so MOM6's spoon
    # topography and Coriolis parameter differ from protoMOMxx's in the last
    # bits. A -fpre-include=/dev/null does not prevent it: the gfortran driver
    # adds its own pre-include of math-vector-fortran.h. A normal variable,
    # so it shadows the cache default; skipped for coverage, whose -O0 below
    # is a cache entry this would otherwise hide.
    if(NOT TURBO_CODECOV)
        set(CMAKE_Fortran_FLAGS_RELEASE "-O2 -DNDEBUG")
    endif()

elseif(CMAKE_Fortran_COMPILER_ID MATCHES "IntelLLVM|Intel")
    set(_turbo_fortran_flags
        -r8
        -convert big_endian -assume byterecl
        # Intel defaults to -assume norealloc_lhs, but MOM6/MARBL rely on F2003
        # auto-reallocation of an allocatable LHS (the legacy mkmf Intel
        # templates set this). Dropping it risks shape-mismatch crashes or
        # silently wrong results under the Intel/oneAPI backend.
        -assume realloc_lhs
        -ftz -traceback -fp-model source -no-fma
        -fpp -Wp,-w
    )

elseif(CMAKE_Fortran_COMPILER_ID MATCHES "NVHPC|PGI")
    set(_turbo_fortran_flags
        -r8
        -Mnofma -i4 -Mextend -byteswapio -Mflushz -Kieee
    )

elseif(CMAKE_Fortran_COMPILER_ID MATCHES "Flang|LLVMFlang")
    set(_turbo_fortran_flags
        -fdefault-real-8 -fdefault-double-8
        -fconvert=big-endian
    )

else()
    message(FATAL_ERROR
        "Unrecognized Fortran compiler '${CMAKE_Fortran_COMPILER_ID}'. "
        "No project-specific flags applied.")
endif()

# --- Code coverage (GNU only) ---
if(TURBO_CODECOV)
    if(NOT CMAKE_Fortran_COMPILER_ID MATCHES "GNU")
        message(FATAL_ERROR
            "TURBO_CODECOV requires a GNU Fortran compiler "
            "(got ${CMAKE_Fortran_COMPILER_ID}).")
    endif()
    list(APPEND _turbo_fortran_flags -fprofile-arcs -ftest-coverage)
    # Coverage requires unoptimized code
    set(CMAKE_Fortran_FLAGS_RELEASE "-O0" CACHE STRING "Fortran release flags (overridden for coverage)" FORCE)
endif()

# --- Apply ---
foreach(_flag IN LISTS _turbo_fortran_flags)
    add_compile_options("$<$<COMPILE_LANGUAGE:Fortran>:${_flag}>")
endforeach()

message(STATUS "Fortran compiler: ${CMAKE_Fortran_COMPILER_ID} ${CMAKE_Fortran_COMPILER_VERSION}")
message(STATUS "Fortran flags: ${_turbo_fortran_flags}")
