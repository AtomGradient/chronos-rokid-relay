# SPDX-License-Identifier: Apache-2.0
# Copyright (c) 2026 AtomGradient. All rights reserved.
#
# 100% bound to the official public Chronos v0.6.16 Android SDK release archive:
#   chronos-sdk-v0.6.16-android-arm64-v8a.tar.gz (`include/chronos_learn.h` + `lib/libchronos_learn.so`)

cmake_minimum_required(VERSION 3.18)
project(rokid_vision LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

if(NOT DEFINED CHRONOS_ANDROID_SDK OR NOT EXISTS "${CHRONOS_ANDROID_SDK}/include/chronos_learn.h")
    message(FATAL_ERROR "CHRONOS_ANDROID_SDK must point to extracted chronos-sdk-v0.6.16-android-arm64-v8a")
endif()

if(NOT DEFINED NCNN_ANDROID OR NOT EXISTS "${NCNN_ANDROID}/lib/libncnn.so")
    message(FATAL_ERROR "NCNN_ANDROID must point to extracted ncnn arm64-v8a directory")
endif()

add_library(chronos_learn SHARED IMPORTED)
set_target_properties(chronos_learn PROPERTIES
    IMPORTED_LOCATION "${CHRONOS_ANDROID_SDK}/lib/libchronos_learn.so"
    INTERFACE_INCLUDE_DIRECTORIES "${CHRONOS_ANDROID_SDK}/include"
)

add_library(ncnn SHARED IMPORTED)
set_target_properties(ncnn PROPERTIES
    IMPORTED_LOCATION "${NCNN_ANDROID}/lib/libncnn.so"
    INTERFACE_INCLUDE_DIRECTORIES "${NCNN_ANDROID}/include/ncnn"
)

add_library(rokid_vision SHARED
    native/detector.cpp
    native/vision_jni.cpp
    native/relay_jni.cpp
)
target_include_directories(rokid_vision PRIVATE native)
target_compile_options(rokid_vision PRIVATE -ffunction-sections -fdata-sections)
target_link_options(rokid_vision PRIVATE -Wl,--exclude-libs,ALL -Wl,--gc-sections)
target_link_libraries(rokid_vision PRIVATE chronos_learn ncnn android log)

set(ROKID_YOLO_MODEL "yolo11n" CACHE STRING "Packaged COCO detector")
if(NOT ROKID_YOLO_MODEL MATCHES "^yolo11(n|m)$")
    message(FATAL_ERROR "Unsupported Rokid detector: ${ROKID_YOLO_MODEL}")
endif()
target_compile_definitions(rokid_vision PRIVATE ROKID_YOLO_MODEL="${ROKID_YOLO_MODEL}")

add_library(rokid_compare SHARED EXCLUDE_FROM_ALL
    tests/model_compare.cpp
    native/detector.cpp
)
target_include_directories(rokid_compare PRIVATE native)
target_link_libraries(rokid_compare PRIVATE ncnn android)
