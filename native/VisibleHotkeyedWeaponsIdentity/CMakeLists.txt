cmake_minimum_required(VERSION 3.22)

set(TARGET VisibleHotkeyedWeaponsIdentity)
project(${TARGET})

add_library(${TARGET} SHARED src/dllmain.cpp)
target_link_libraries(${TARGET} PRIVATE UE4SS)
target_compile_features(${TARGET} PRIVATE cxx_std_23)
