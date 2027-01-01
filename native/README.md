# leaf

The part of Copyleaf that translates, and that reads the text in pictures. It works on the device
itself. Windows gets `leaf.dll`. The code also builds for Android (`libleaf.so`), but the phone app doesn't use it now.

| File | What it does |
| --- | --- |
| `leaf.h`, `leaf.cpp` | What the app calls |
| `translate.cpp`, `pieces.cpp`, `kernels.cpp` | Runs the translation models of Firefox |
| `read.cpp` | Prepares a picture, reads it with Tesseract, and reads the lines that Tesseract leaves out |
| `memory_png.c` | Keeps pieces of the picture in memory, so they never reach the disk |
| `tesseract.cmake` | Builds Leptonica 1.85.0 and Tesseract 5.5.1 with only what reads text |

`flutter build windows` and `flutter build apk` build it too. The first time, CMake downloads
Leptonica and Tesseract, and checks their SHA256. It is always built with full optimization, also
for a debug build of the app. It asks the processor what it can do, so old ones work too.

To work offline, or to skip the download for every new build folder, unpack both and add
`-DFETCHCONTENT_SOURCE_DIR_LEPTONICA=<folder> -DFETCHCONTENT_SOURCE_DIR_TESSERACT=<folder>`.

## Only the library, for tests

Windows, in a "x64 Native Tools Command Prompt" of Visual Studio 2022:

```
cmake -S native -B build/leaf -A x64
cmake --build build/leaf --config Release --target leaf
```

Linux, with the Tesseract of the computer (`sudo apt install libtesseract-dev`):

```
cmake -S native -B build/leaf -DLEAF_SYSTEM_TESSERACT=ON
cmake --build build/leaf --target leaf
```

Without `-DLEAF_SYSTEM_TESSERACT=ON`, Linux builds the same Tesseract as the app.

The tests of the real engine also need a folder with the files of Bangla and Japanese. Their
addresses and SHA256 are in `assets/languages/languages.json`. A translation file is unpacked and
named after the first 16 characters of its SHA256, with `.bin`. A reader keeps its name, such as
`Japanese.traineddata`.

```
set LEAF_LIBRARY=build\leaf\Release\leaf.dll
set LEAF_FILES=<folder>
flutter test test/lang_test.dart
```
