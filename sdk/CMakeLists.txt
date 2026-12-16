cmake_minimum_required(VERSION 3.24)
project(frame_booster LANGUAGES CXX OBJCXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
find_program(FFMPEG_EXECUTABLE ffmpeg REQUIRED)
find_program(FFPROBE_EXECUTABLE ffprobe REQUIRED)
find_program(XCRUN_EXECUTABLE xcrun REQUIRED)

set(METAL_AIR ${CMAKE_CURRENT_BINARY_DIR}/interpolate.air)
set(METAL_LIB ${CMAKE_CURRENT_BINARY_DIR}/frame_booster.metallib)
add_custom_command(OUTPUT ${METAL_LIB}
  COMMAND ${XCRUN_EXECUTABLE} -sdk macosx metal -c ${CMAKE_CURRENT_SOURCE_DIR}/src/interpolate.metal -o ${METAL_AIR}
  COMMAND ${XCRUN_EXECUTABLE} -sdk macosx metallib ${METAL_AIR} -o ${METAL_LIB}
  DEPENDS src/interpolate.metal VERBATIM)
add_custom_target(frame_booster_metal DEPENDS ${METAL_LIB})

add_library(frame_booster src/frame_booster.mm)
add_dependencies(frame_booster frame_booster_metal)
target_include_directories(frame_booster PUBLIC ${CMAKE_CURRENT_SOURCE_DIR}/include)
target_compile_options(frame_booster PRIVATE -fobjc-arc)
target_compile_definitions(frame_booster PRIVATE
  FB_FFMPEG_PATH="${FFMPEG_EXECUTABLE}"
  FB_FFPROBE_PATH="${FFPROBE_EXECUTABLE}"
  FB_METALLIB_PATH="${METAL_LIB}"
  FB_RIFE_MODEL_PATH="${CMAKE_CURRENT_SOURCE_DIR}/models/RIFE_2560x1536_s16.mlpackage"
  FB_AMT_MODEL_PATH="${CMAKE_CURRENT_SOURCE_DIR}/models/AMT_S_1472x2560.mlpackage")
target_link_libraries(frame_booster PRIVATE "-framework Foundation" "-framework Metal" "-framework CoreML" "-framework Accelerate")
set_target_properties(frame_booster PROPERTIES PUBLIC_HEADER include/frame_booster.hpp)

add_executable(frame-booster-cli src/main.cpp)
target_link_libraries(frame-booster-cli PRIVATE frame_booster)
