cmake_minimum_required(VERSION 3.20)
project(llc_core CXX)
add_library(llc_core
    src/drift.cpp
    src/edid.cpp
    src/iec61937.cpp
    src/macrosilicon.cpp
    src/ring.cpp)
target_compile_features(llc_core PUBLIC cxx_std_20)
target_include_directories(llc_core PUBLIC include)
