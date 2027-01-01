# Builds leaf: translation, and reading text in pictures. Windows and Android use the same code.
cmake_minimum_required(VERSION 3.18)
project(leaf LANGUAGES C CXX)
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)
if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
  set(CMAKE_BUILD_TYPE Release)
endif()

add_library(leaf SHARED leaf.cpp translate.cpp pieces.cpp kernels.cpp read.cpp)

option(LEAF_SYSTEM_TESSERACT "Use the Tesseract of this computer, for tests on Linux" OFF)
if(LEAF_SYSTEM_TESSERACT)
  target_link_libraries(leaf PRIVATE tesseract)
else()
  # Only what reads text: no picture formats, downloads, training tools or windows.
  include(FetchContent)
  FetchContent_Declare(leptonica
    URL https://github.com/DanBloomberg/leptonica/archive/refs/tags/1.85.0.tar.gz)
  FetchContent_Declare(tesseract
    URL https://github.com/tesseract-ocr/tesseract/archive/refs/tags/5.5.1.tar.gz)
  # See native/README.md for how they are put together.
  include(tesseract.cmake)
  target_link_libraries(leaf PRIVATE libtesseract)
endif()

if(MSVC)
  target_compile_options(leaf PRIVATE /utf-8 /O2 /fp:fast /EHsc)
else()
  target_compile_options(leaf PRIVATE -O3 -fvisibility=hidden -Wall)
  if(NOT WIN32 AND NOT APPLE)
    target_link_options(leaf PRIVATE -Wl,--gc-sections -Wl,--exclude-libs,ALL -Wl,-z,max-page-size=16384)
  endif()
endif()
