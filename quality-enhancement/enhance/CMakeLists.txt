cmake_minimum_required(VERSION 3.20)
project(frame_enhance LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

find_package(PkgConfig REQUIRED)
pkg_check_modules(AV REQUIRED IMPORTED_TARGET libavcodec libavformat libavutil)

# Side-information probe: decoder QP, block QP offsets and motion vectors, per frame.
add_executable(fe_sideinfo src/sideinfo.cpp)
target_link_libraries(fe_sideinfo PRIVATE PkgConfig::AV)

# Temporal fusion prototype (H.264 first; HEVC after the QP parser exists).
add_executable(fe_fuse src/fuse.cpp)
target_link_libraries(fe_fuse PRIVATE PkgConfig::AV)

# Spatial TV restoration inside a QP-dependent band (core A approximation).
add_executable(fe_tvbox src/tvbox.cpp)
target_link_libraries(fe_tvbox PRIVATE PkgConfig::AV)
