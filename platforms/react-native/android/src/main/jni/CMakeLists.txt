cmake_minimum_required(VERSION 3.13)

set(package ${CMAKE_CURRENT_SOURCE_DIR}/../../../..)
set(generated ${package}/android/build/generated/source/codegen/jni)
set(components react/renderer/components/MarkitSpec)

file(GLOB sources CONFIGURE_DEPENDS
  ${CMAKE_CURRENT_SOURCE_DIR}/*.cpp
  ${package}/cpp/${components}/*.cpp
  ${generated}/*.cpp
  ${generated}/${components}/*.cpp)

add_library(react_codegen_MarkitSpec SHARED ${sources})
target_include_directories(react_codegen_MarkitSpec PUBLIC
  ${CMAKE_CURRENT_SOURCE_DIR} ${package}/cpp ${generated} ${generated}/${components})
target_link_libraries(react_codegen_MarkitSpec fbjni jsi reactnative)
target_compile_reactnative_options(react_codegen_MarkitSpec PUBLIC)
