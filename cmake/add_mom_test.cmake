# add_mom_tests(TEST_FILES file1.pf file2.pf ... [LINK_LIBRARIES lib1 lib2 ...])
# TEST_FILES first, then optional LINK_LIBRARIES.
# Convenience wrapper that calls add_mom_test() for each file in TEST_FILES.
# LINK_LIBRARIES are passed through to each test (see add_mom_test below).
function(add_mom_tests)
    cmake_parse_arguments(SUITE "" "" "TEST_FILES;LINK_LIBRARIES" ${ARGN})
    # Catch positional callers (`add_mom_tests(foo.pf bar.pf)`) -- those used
    # to silently register zero tests because the wrapper only looks at
    # SUITE_TEST_FILES.
    if(SUITE_UNPARSED_ARGUMENTS)
        message(FATAL_ERROR
            "add_mom_tests: unexpected positional arguments "
            "'${SUITE_UNPARSED_ARGUMENTS}'. Pass test files via "
            "TEST_FILES ... and link libs via LINK_LIBRARIES ....")
    endif()
    # An empty SUITE_LINK_LIBRARIES expands to a bare `LINK_LIBRARIES` keyword,
    # which add_mom_test parses to an empty list -- so no need to branch on it.
    foreach(TEST_FILE IN LISTS SUITE_TEST_FILES)
        add_mom_test("${TEST_FILE}" LINK_LIBRARIES ${SUITE_LINK_LIBRARIES})
    endforeach()
endfunction()

# add_mom_test(file.pf [LINK_LIBRARIES lib1 lib2 ...])
# Creates a pFUnit CTest from a single .pf file.
# Always links TURBO::infra_r8 (provides MPI and NetCDF transitively).
# Pass additional libraries under test via LINK_LIBRARIES.
function(add_mom_test TEST_FILE)
    cmake_parse_arguments(TEST "" "" "LINK_LIBRARIES" ${ARGN})
    # Mirror add_mom_tests' guard: reject stray/positional args (e.g. the old
    # `add_mom_test(name PFUNIT_FILE file.pf)` form) instead of silently
    # registering a broken target.
    if(TEST_UNPARSED_ARGUMENTS)
        message(FATAL_ERROR
            "add_mom_test: unexpected arguments '${TEST_UNPARSED_ARGUMENTS}'. "
            "Usage: add_mom_test(file.pf [LINK_LIBRARIES lib1 lib2 ...]).")
    endif()
    get_filename_component(TEST_TARGET ${TEST_FILE} NAME_WE)

    set(_pfunit_other_sources "")
    if(BASE_MOM_PFUNIT_INFRA)
        set(_pfunit_other_sources OTHER_SOURCES "${BASE_MOM_PFUNIT_INFRA}")
    endif()
    add_pfunit_ctest(${TEST_TARGET}
        TEST_SOURCES "${TEST_FILE}"
        LINK_LIBRARIES TURBO::infra_r8 ${TEST_LINK_LIBRARIES}
        ${_pfunit_other_sources}
        MAX_PES 4
    )

    # Drive the test exe link via the C++ compiler rather than the Fortran
    # one. The test sources are Fortran, so CMake would otherwise pick
    # LINKER_LANGUAGE Fortran -- but the Fortran driver does not auto-link
    # the full C++ runtime (libstdc++, libgcc_s, libgcc, or the Intel
    # equivalents) that AMReX needs when MOM6_INFRA=TIM is pulled in
    # transitively through TURBO::infra_r8. The C++ driver links in both
    # FMS2 and TIM configurations; CMake still appends -lgfortran/
    # -lquadmath because Fortran objects contribute to the target.
    #
    # Intel is the exception: an ifx or ifort main program gets `main` from
    # Intel's for_main.o, which only the Intel Fortran driver links, so a
    # C++ linker fails with "undefined reference to `main'". The Fortran
    # compiler links instead, and -cxxlib has it add the C++ runtime that
    # the C++ driver would have.
    if(CMAKE_Fortran_COMPILER_ID MATCHES "IntelLLVM|Intel")
        set_property(TARGET ${TEST_TARGET} PROPERTY LINKER_LANGUAGE Fortran)
        target_link_options(${TEST_TARGET} PRIVATE -cxxlib)
    else()
        set_property(TARGET ${TEST_TARGET} PROPERTY LINKER_LANGUAGE CXX)
    endif()
endfunction()

# copy_dummy_fms_input_nml()
# Copies input.nml into the current build directory so FMS can find it at runtime.
# Call once per test subdirectory that links against FMS if input.nml is not already present in the source directory.
function(copy_dummy_fms_input_nml)
    configure_file(${CONFIG_FILES}/input.nml input.nml COPYONLY)
endfunction()
