# Leptonica and Tesseract as static libraries, with only what reads text from pixels: no picture
# formats, downloads, archives, windows, training tools or the old engine.
#
# Their own build files look for libraries on this computer and choose different parts on each one,
# so this lists the files itself. It gives `libtesseract`.

# An empty SOURCE_SUBDIR only downloads and unpacks them. The SHA256 makes sure that they are the same.
FetchContent_Declare(leptonica
  URL https://github.com/DanBloomberg/leptonica/archive/refs/tags/1.85.0.tar.gz
  URL_HASH SHA256=c01376bce0379d4ea4bc2ec5d5cbddaa49e2f06f88242619ab8c059e21adf233
  SOURCE_SUBDIR not-used)
FetchContent_Declare(tesseract
  URL https://github.com/tesseract-ocr/tesseract/archive/refs/tags/5.5.1.tar.gz
  URL_HASH SHA256=a7a3f2a7420cb6a6a94d80c24163e183cf1d2f1bed2df3bbc397c81808a57237
  SOURCE_SUBDIR not-used)
FetchContent_MakeAvailable(leptonica tesseract)

set(GENERATED ${CMAKE_CURRENT_BINARY_DIR}/generated)

# ---- Leptonica

file(WRITE ${GENERATED}/leptonica/endianness.h.new "#define L_LITTLE_ENDIAN\n")
configure_file(${GENERATED}/leptonica/endianness.h.new ${GENERATED}/leptonica/endianness.h COPYONLY)

file(GLOB LEPTONICA_FILES ${leptonica_SOURCE_DIR}/src/*.c)
list(REMOVE_ITEM LEPTONICA_FILES ${leptonica_SOURCE_DIR}/src/pngiostub.c)
add_library(leptonica STATIC ${LEPTONICA_FILES} memory_png.c)
target_include_directories(leptonica SYSTEM PUBLIC ${leptonica_SOURCE_DIR}/src ${GENERATED}/leptonica)
target_compile_definitions(leptonica PRIVATE NO_CONSOLE_IO)
foreach(format JPEG TIFF PNG Z GIF UNGIF WEBP WEBP_ANIM JP2K)
  target_compile_definitions(leptonica PRIVATE HAVE_LIB${format}=0)
endforeach()

# ---- Tesseract

set(GENERIC_MAJOR_VERSION 5)
set(GENERIC_MINOR_VERSION 5)
set(GENERIC_MICRO_VERSION 1)
set(PACKAGE_VERSION 5.5.1)
configure_file(${tesseract_SOURCE_DIR}/include/tesseract/version.h.in
               ${GENERATED}/tesseract/tesseract/version.h @ONLY)

set(T ${tesseract_SOURCE_DIR}/src)
file(GLOB TESSERACT_FILES
  ${T}/ccmain/*.cpp ${T}/ccstruct/*.cpp ${T}/ccutil/*.cpp ${T}/classify/*.cpp ${T}/cutil/*.cpp
  ${T}/dict/*.cpp ${T}/lstm/*.cpp ${T}/textord/*.cpp ${T}/viewer/*.cpp ${T}/wordrec/*.cpp)
# The same files that Tesseract leaves out for DISABLED_LEGACY_ENGINE.
foreach(f
    ccmain/adaptions ccmain/docqual ccmain/equationdetect ccmain/fixspace ccmain/fixxht
    ccmain/osdetect ccmain/par_control ccmain/recogtraining ccmain/superscript ccmain/tessbox
    ccmain/tfacepp ccstruct/fontinfo ccstruct/params_training_featdef ccutil/ambigs
    ccutil/bitvector ccutil/indexmapbidi classify/adaptive classify/adaptmatch classify/blobclass
    classify/cluster classify/clusttool classify/cutoffs classify/featdefs classify/float2int
    classify/fpoint classify/intfeaturespace classify/intfx classify/intmatcher classify/intproto
    classify/kdtree classify/mf classify/mfoutline classify/mfx classify/normfeat
    classify/normmatch classify/ocrfeatures classify/outfeat classify/picofeat classify/protos
    classify/shapeclassifier classify/shapetable classify/tessclassifier classify/trainingsample
    dict/permdawg dict/hyphen wordrec/associate wordrec/chop wordrec/chopper wordrec/drawfx
    wordrec/findseam wordrec/gradechop wordrec/language_model wordrec/lm_consistency
    wordrec/lm_pain_points wordrec/lm_state wordrec/outlines wordrec/params_model wordrec/pieces
    wordrec/plotedges wordrec/render wordrec/segsearch wordrec/wordclass)
  list(REMOVE_ITEM TESSERACT_FILES ${T}/${f}.cpp)
endforeach()
list(APPEND TESSERACT_FILES ${T}/api/baseapi.cpp ${T}/api/renderer.cpp
  ${T}/arch/dotproduct.cpp ${T}/arch/simddetect.cpp ${T}/arch/intsimdmatrix.cpp)

# Fast code for each kind of processor. simddetect.cpp asks the processor and takes the best one
# that it has, so an old one still works.
set(CPU_DEFINITIONS)
if(CMAKE_SYSTEM_PROCESSOR MATCHES "^(x86_64|AMD64|amd64)$")
  list(APPEND TESSERACT_FILES ${T}/arch/dotproductavx.cpp ${T}/arch/intsimdmatrixavx2.cpp
    ${T}/arch/dotproductfma.cpp ${T}/arch/dotproductsse.cpp ${T}/arch/intsimdmatrixsse.cpp)
  set(CPU_DEFINITIONS HAVE_AVX HAVE_AVX2 HAVE_FMA HAVE_SSE4_1)
  if(MSVC)
    # Without /arch: that would also use AVX in shared pieces of the C++ library, which then
    # crash on a processor without it. The fast parts themselves don't need it.
    set(AVX -D__AVX__)
    set(AVX2 "-D__AVX__ -D__AVX2__")
    set(FMA "-D__AVX__ -D__FMA__")
    set(SSE -D__SSE4_1__)
  else()
    set(AVX -mavx)
    set(AVX2 -mavx2)
    set(FMA "-mavx -mfma")
    set(SSE -msse4.1)
  endif()
  set_source_files_properties(${T}/arch/dotproductavx.cpp PROPERTIES COMPILE_FLAGS ${AVX})
  set_source_files_properties(${T}/arch/intsimdmatrixavx2.cpp PROPERTIES COMPILE_FLAGS ${AVX2})
  set_source_files_properties(${T}/arch/dotproductfma.cpp PROPERTIES COMPILE_FLAGS ${FMA})
  set_source_files_properties(${T}/arch/dotproductsse.cpp ${T}/arch/intsimdmatrixsse.cpp
                              PROPERTIES COMPILE_FLAGS ${SSE})
elseif(CMAKE_SYSTEM_PROCESSOR MATCHES "^(aarch64|arm64|ARM64|arm)")
  list(APPEND TESSERACT_FILES ${T}/arch/dotproductneon.cpp ${T}/arch/intsimdmatrixneon.cpp)
  set(CPU_DEFINITIONS HAVE_NEON HAVE_GETAUXVAL)
endif()

add_library(libtesseract STATIC ${TESSERACT_FILES})
target_include_directories(libtesseract SYSTEM PUBLIC
  ${tesseract_SOURCE_DIR}/include ${GENERATED}/tesseract)
target_include_directories(libtesseract PRIVATE ${T} ${T}/arch ${T}/ccmain ${T}/ccstruct
  ${T}/ccutil ${T}/classify ${T}/cutil ${T}/dict ${T}/lstm ${T}/textord ${T}/viewer ${T}/wordrec)
target_compile_definitions(libtesseract PRIVATE
  ${CPU_DEFINITIONS} FAST_FLOAT GRAPHICS_DISABLED DISABLED_LEGACY_ENGINE)
target_link_libraries(libtesseract PUBLIC leptonica)

if(MSVC)
  target_compile_definitions(leptonica PRIVATE _CRT_SECURE_NO_WARNINGS)
  target_compile_definitions(libtesseract PRIVATE _CRT_SECURE_NO_WARNINGS _CRT_NONSTDC_NO_DEPRECATE NOMINMAX)
  target_compile_options(leptonica PRIVATE /W0 /MP /Gy /utf-8)
  target_compile_options(libtesseract PRIVATE /W0 /MP /Gy /utf-8 /EHsc)
else()
  foreach(t leptonica libtesseract)
    target_compile_options(${t} PRIVATE -w -ffunction-sections -fdata-sections -fvisibility=hidden)
  endforeach()
  target_link_libraries(leptonica PUBLIC m)
endif()
