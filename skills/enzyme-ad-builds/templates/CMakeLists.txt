cmake_minimum_required(VERSION 3.21)

# Select the compiler before project() enables CXX.
set(EXAMPLE_BACKEND "reactant" CACHE STRING "Compiler: reactant or enzyme")
set_property(CACHE EXAMPLE_BACKEND PROPERTY STRINGS reactant enzyme)

set(REACTANT_CLANG "${CMAKE_CURRENT_SOURCE_DIR}/../Reactant/enzyme/bazel-bin/reactant-clang"
    CACHE FILEPATH "Reactant compiler driver")
set(REACTANT_RESOURCE_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../Reactant/enzyme/bazel-bin/reactant-clang-resource"
    CACHE PATH "Clang resource dir built with Reactant")
set(REACTANT_BACKEND "cpu" CACHE STRING "Reactant backend")

set(ENZYME_CLANG "${CMAKE_CURRENT_SOURCE_DIR}/../llvm-22.1.8/bin/clang++"
    CACHE FILEPATH "clang++ matching the Enzyme plugin")
set(ENZYME_PLUGIN "${CMAKE_CURRENT_SOURCE_DIR}/../Enzyme/enzyme/build/Enzyme/ClangEnzyme-22.so"
    CACHE FILEPATH "Plain Enzyme clang plugin")

if(NOT DEFINED CMAKE_CXX_COMPILER)
  if(EXAMPLE_BACKEND STREQUAL "reactant")
    set(CMAKE_CXX_COMPILER "${REACTANT_CLANG}")
  elseif(EXAMPLE_BACKEND STREQUAL "enzyme")
    set(CMAKE_CXX_COMPILER "${ENZYME_CLANG}")
  else()
    message(FATAL_ERROR "EXAMPLE_BACKEND must be 'reactant' or 'enzyme'")
  endif()
endif()

project(reactant_square_example LANGUAGES CXX)

add_executable(square_example src/main.cpp src/square.cpp)
target_compile_features(square_example PRIVATE cxx_std_17)
target_include_directories(square_example PRIVATE src)

if(EXAMPLE_BACKEND STREQUAL "reactant")
  target_compile_options(square_example PRIVATE
    "-resource-dir=${REACTANT_RESOURCE_DIR}"
    "-mllvm" "-reactant-backend=${REACTANT_BACKEND}"
  )
  target_link_options(square_example PRIVATE
    "-resource-dir=${REACTANT_RESOURCE_DIR}"
  )
elseif(EXAMPLE_BACKEND STREQUAL "enzyme")
  target_compile_definitions(square_example PRIVATE EXAMPLE_WITH_ENZYME=1)
  target_compile_options(square_example PRIVATE "-fplugin=${ENZYME_PLUGIN}")
endif()

include(CTest)
if(BUILD_TESTING)
  add_test(NAME square_example COMMAND square_example)
  set_tests_properties(square_example PROPERTIES
    PASS_REGULAR_EXPRESSION "square\\(3\\) = 9")
endif()