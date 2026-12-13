#!/usr/bin/env bash
# mayhem/build.sh — builds shotcut's fuzz harnesses and upstream's QtTest suite (tests/).
#
# Shotcut is a Qt6/MLT GUI app; the untrusted-input parsers fuzzed here are self-contained
# and need only QtCore (apt qt6-base-dev): src/spatialmedia (MP4 box parser/rewriter, with
# the in-tree CuteLogger for its LOG_* calls) and src/models/subtitles.cpp (SRT, pure STL).
# Everything goes to build/mayhem (gitignored by upstream's `build/`), so `git clean -ffdX`
# removes it and a re-run rebuilds it. Idempotent and offline.
set -euo pipefail
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH

: "${SANITIZER_FLAGS=-fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer}"
: "${DEBUG_FLAGS:=-g -gdwarf-3}"
: "${CC:=clang}" ; : "${CXX:=clang++}" ; : "${LIB_FUZZING_ENGINE:=-fsanitize=fuzzer}"
: "${MAYHEM_JOBS:=$(nproc)}"
: "${COVERAGE_FLAGS=}"
: "${SRC:=/mayhem}"
export SANITIZER_FLAGS DEBUG_FLAGS CC CXX LIB_FUZZING_ENGINE MAYHEM_JOBS COVERAGE_FLAGS

cd "$SRC"
OUT="$SRC/build/mayhem"
OBJ="$OUT/obj"
mkdir -p "$OUT" "$OBJ/fuzz" "$OBJ/test"

QT_CFLAGS="$(pkg-config --cflags Qt6Core) -fPIC -std=c++17"
QT_LIBS="$(pkg-config --libs Qt6Core)"
QT_TEST_CFLAGS="$(pkg-config --cflags Qt6Core Qt6Test) -fPIC -std=c++17"
QT_TEST_LIBS="$(pkg-config --libs Qt6Core Qt6Test)"
MOC="$(pkg-config --variable=libexecdir Qt6Core 2>/dev/null)/moc"
[ -x "$MOC" ] || MOC=/usr/lib/qt6/libexec/moc

CUTELOGGER_SRCS="CuteLogger/src/Logger.cpp CuteLogger/src/AbstractAppender.cpp
  CuteLogger/src/AbstractStringAppender.cpp CuteLogger/src/ConsoleAppender.cpp"
SM_SRCS="src/spatialmedia/box.cpp src/spatialmedia/container.cpp src/spatialmedia/mpeg4_container.cpp
  src/spatialmedia/sa3d.cpp src/spatialmedia/spatialmedia.cpp"
# -fsanitize=fuzzer-no-link: SanCov-instrument the project and harness objects (the base's
# SANITIZER_FLAGS carries no coverage flag); at link time it adds only the no-main runtime, so
# the -standalone reproducer stays libFuzzer-driver-free.
FUZZ_FLAGS="$SANITIZER_FLAGS $DEBUG_FLAGS -O1 -fsanitize=fuzzer-no-link"
INC="-ICuteLogger/include -Isrc/spatialmedia -Isrc/models -DCUTELOGGER_LIBRARY"

# 1) Sanitized + DWARF-3 objects of the fuzzed project code.
compile_fuzz() {
  local s="$1" o="$OBJ/fuzz/$(echo "$1" | tr '/' '_').o"
  local extra=""
  # Mpeg4Container::load casts the first `mdat` Box* to Mpeg4Container* (mpeg4_container.cpp:65)
  # only to read Box members; UBSan's vptr check aborts on it for EVERY mp4 with an mdat, which would
  # stop the fuzzer before the injection/save code. Relax only `vptr`, only in this file.
  case "$s" in src/spatialmedia/mpeg4_container.cpp) extra="-fno-sanitize=vptr" ;; esac
  $CXX $FUZZ_FLAGS $extra $QT_CFLAGS $INC -c "$s" -o "$o"
  echo "$o"
}
SM_OBJS=""
for s in $SM_SRCS $CUTELOGGER_SRCS; do SM_OBJS="$SM_OBJS $(compile_fuzz "$s")"; done
SRT_OBJ="$(compile_fuzz src/models/subtitles.cpp)"
$CXX $SANITIZER_FLAGS $DEBUG_FLAGS -c mayhem/lsan_off.cc -o "$OBJ/fuzz/lsan_off.o"
$CC $SANITIZER_FLAGS $DEBUG_FLAGS -c "$STANDALONE_FUZZ_MAIN" -o "$OBJ/fuzz/standalone_main.o"

# 2) Each harness twice: libFuzzer binary + run-once standalone reproducer.
link_harness() {
  local name="$1" objs="$2" libs="$3"
  local h="$OBJ/fuzz/$name.o"
  $CXX $FUZZ_FLAGS $QT_CFLAGS $INC -c "mayhem/harnesses/$name.cpp" -o "$h"
  $CXX $FUZZ_FLAGS $LIB_FUZZING_ENGINE "$h" $objs "$OBJ/fuzz/lsan_off.o" $libs -o "$OUT/$name"
  $CXX $FUZZ_FLAGS "$OBJ/fuzz/standalone_main.o" "$h" $objs "$OBJ/fuzz/lsan_off.o" $libs \
    -o "$OUT/$name-standalone"
}
link_harness fuzz_spatialmedia "$SM_OBJS" "$QT_LIBS"
link_harness fuzz_srt "$SRT_OBJ" ""

# MCP server: the source set of upstream's tests/test_mcpserver (QtCore + QtNetwork + CuteLogger),
# with SHOTCUT_MCP_NO_DEFAULT_TOOLS=1 as there. moc the Q_OBJECT headers first.
MCP_DEFS="-DSHOTCUT_MCP_NO_DEFAULT_TOOLS=1"
QTNET_CFLAGS="$(pkg-config --cflags Qt6Core Qt6Network) -fPIC -std=c++17"
QTNET_LIBS="$(pkg-config --libs Qt6Core Qt6Network)"
MCP_OBJS=""
for h in forumsearch mcpclient mcpserver; do
  "$MOC" $MCP_DEFS -Isrc "src/mcp/$h.h" -o "$OBJ/fuzz/moc_$h.cpp"
  $CXX $FUZZ_FLAGS $QTNET_CFLAGS $MCP_DEFS -Isrc -ICuteLogger/include -DCUTELOGGER_LIBRARY \
    -c "$OBJ/fuzz/moc_$h.cpp" -o "$OBJ/fuzz/moc_$h.o"
  MCP_OBJS="$MCP_OBJS $OBJ/fuzz/moc_$h.o"
done
for s in forumsearch httpserver mcpclient mcpserver shotcuttools toolregistry; do
  $CXX $FUZZ_FLAGS $QTNET_CFLAGS $MCP_DEFS -Isrc -ICuteLogger/include -DCUTELOGGER_LIBRARY \
    -c "src/mcp/$s.cpp" -o "$OBJ/fuzz/mcp_$s.o"
  MCP_OBJS="$MCP_OBJS $OBJ/fuzz/mcp_$s.o"
done
for s in $CUTELOGGER_SRCS; do MCP_OBJS="$MCP_OBJS $OBJ/fuzz/$(echo "$s" | tr '/' '_').o"; done
QT_CFLAGS_SAVE="$QT_CFLAGS"; QT_CFLAGS="$QTNET_CFLAGS $MCP_DEFS -Isrc"
link_harness fuzz_mcp_http "$MCP_OBJS" "$QTNET_LIBS"
QT_CFLAGS="$QT_CFLAGS_SAVE"

# MLT resource-string helpers: util_resource.cpp as in upstream's tests/test_util. It only needs
# util.h's declarations (QtWidgets + MltProperties.h headers); it calls no MLT or Widgets code.
UTIL_CFLAGS="$(pkg-config --cflags Qt6Core Qt6Gui Qt6Widgets mlt++-7) -fPIC -std=c++17 -Isrc"
UTIL_OBJ="$OBJ/fuzz/util_resource.o"
$CXX $FUZZ_FLAGS $UTIL_CFLAGS -c src/util_resource.cpp -o "$UTIL_OBJ"
QT_CFLAGS_SAVE="$QT_CFLAGS"; QT_CFLAGS="$UTIL_CFLAGS"
link_harness fuzz_util_resource "$UTIL_OBJ" "$QT_LIBS"
QT_CFLAGS="$QT_CFLAGS_SAVE"

# 3) Upstream's whole QtTest suite (all 13 tests in tests/CMakeLists.txt), normal flags: each test
#    gets the same sources, defines and Qt/MLT modules as there. moc'd/uic'd files go to $OBJ/test.
TST="$OBJ/test"
UIC="$(dirname "$MOC")/uic"
CL_TEST_SRCS="$CUTELOGGER_SRCS CuteLogger/src/FileAppender.cpp"
TEST_CFLAGS="-O1 $COVERAGE_FLAGS -fPIC -std=c++17 -Isrc -I$TST"
build_test() {  # build_test <name> "<pkg-config modules>" "<extra flags>" <sources...>
  local name="$1" mods="$2" extra="$3"; shift 3
  "$MOC" "tests/test_$name.cpp" -o "$TST/test_$name.moc"
  # shellcheck disable=SC2046
  $CXX $TEST_CFLAGS $extra $(pkg-config --cflags $mods Qt6Test) "tests/test_$name.cpp" "$@" \
    $(pkg-config --libs $mods Qt6Test) $COVERAGE_FLAGS -o "$OUT/test_$name"
}
test_moc() {  # test_moc <header> [moc flags] -> prints the generated .cpp
  local o="$TST/moc_$(basename "$1" .h).cpp"; "$MOC" "${@:2}" -Isrc "$1" -o "$o"; echo "$o"
}
build_test subtitles "Qt6Core" "-Isrc/models" src/models/subtitles.cpp
build_test dataqueue "Qt6Core" ""
build_test proxyencode "Qt6Core" "" src/proxyencode.cpp
build_test gpuinfo "Qt6Core" "" src/gpuinfo.cpp
build_test util "Qt6Core Qt6Widgets mlt++-7" "" src/util_resource.cpp
build_test mix_transition_order "Qt6Core mlt++-7" "" src/models/mixtransitionorder.cpp
build_test filteranimation "Qt6Core mlt++-7" "" src/api/filteranimation.cpp
build_test addonqmlgenerator "Qt6Core mlt++-7" "" src/controllers/addonqmlgenerator.cpp
build_test exportpresetproperties "Qt6Core Qt6Xml mlt++-7" "" src/exportpreset.cpp
"$UIC" src/dialogs/addencodepresetdialog.ui -o "$TST/ui_addencodepresetdialog.h"
build_test exportpresetdialog "Qt6Widgets" "-Isrc/dialogs" src/dialogs/addencodepresetdialog.cpp \
  "$(test_moc src/dialogs/addencodepresetdialog.h)"
build_test edittransactiondialog "Qt6Widgets Qt6Network mlt++-7" "-ICuteLogger/include -DCUTELOGGER_LIBRARY" \
  src/api/transaction.cpp src/dialogs/edittransactiondialog.cpp $CL_TEST_SRCS \
  "$(test_moc src/api/transaction.h)" "$(test_moc src/dialogs/edittransactiondialog.h)"
build_test hwdecoder_settings "Qt6Core Qt6Multimedia Qt6Widgets mlt++-7" "-ICuteLogger/include -DCUTELOGGER_LIBRARY" \
  src/settings.cpp $CL_TEST_SRCS "$(test_moc src/settings.h)"
build_test mcpserver "Qt6Core Qt6Network" "-ICuteLogger/include -DCUTELOGGER_LIBRARY $MCP_DEFS" \
  src/mcp/forumsearch.cpp src/mcp/httpserver.cpp src/mcp/mcpclient.cpp src/mcp/mcpserver.cpp \
  src/mcp/shotcuttools.cpp src/mcp/toolregistry.cpp $CL_TEST_SRCS \
  "$(test_moc src/mcp/forumsearch.h $MCP_DEFS)" "$(test_moc src/mcp/mcpclient.h $MCP_DEFS)" \
  "$(test_moc src/mcp/mcpserver.h $MCP_DEFS)"
echo "built: $(ls "$OUT")"
