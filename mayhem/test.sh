#!/usr/bin/env bash
#
# mayhem/test.sh — RUN this repo's OWN functional test suite (already built by mayhem/build.sh).
# exit 0 = pass. EDIT per repo. PATCH-grade oracle: after an agent patches the source, the grader
# rebuilds (build.sh) then runs this. DELETE this file if the repo has no meaningful tests.
#
# IMPORTANT:
#  * Must assert BEHAVIOR/OUTPUT, not just exit status. The oracle has to check asserted values /
#    golden-output diffs / known-answer results — so a PATCH that "fixes" a bug by making the program
#    exit(0) (or any no-op) FAILS here. Running inputs and checking only "exit 0 / didn't crash" is
#    NOT a functional test (it's trivially reward-hackable) — use the project's real assertion suite.
#  * Do NOT build here — mayhem/build.sh already compiled the test suite (with the project's normal
#    flags). This script only RUNS the pre-built tests and reports counts. If the test runner is
#    missing, that's a build.sh bug — fail loudly rather than silently rebuilding.
#  * REQUIRED OUTPUT — a CTRF (https://ctrf.io) summary so Mayhem/the PATCH grader reads the counts:
#      - writes a CTRF JSON report to ${CTRF_REPORT:-$SRC/ctrf-report.json}, and
#      - prints a one-line `CTRF {...}` marker to stdout (same JSON, compact).
#    Only `results.summary` (with tests/passed/failed/pending/skipped/other) is required.
#    Use the emit_ctrf helper below; it computes tests = passed+failed+skipped and sets the exit
#    code (0 iff failed==0). Map your framework's output to passed/failed/skipped.
set -uo pipefail
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH
: "${MAYHEM_JOBS:=$(nproc)}"   # build parallelism; env-overridable, falls back to nproc (use -j"$MAYHEM_JOBS")
cd "$SRC"

# emit_ctrf <tool> <passed> <failed> [skipped] [pending] [other]
# Writes a CTRF report (file + stdout `CTRF {...}` marker) and returns non-zero iff failed>0.
emit_ctrf() {
  local tool="$1" passed="$2" failed="$3" skipped="${4:-0}" pending="${5:-0}" other="${6:-0}"
  local tests=$(( passed + failed + skipped + pending + other ))
  cat > "${CTRF_REPORT:-$SRC/ctrf-report.json}" <<JSON
{
  "results": {
    "tool": { "name": "$tool" },
    "summary": {
      "tests": $tests,
      "passed": $passed,
      "failed": $failed,
      "pending": $pending,
      "skipped": $skipped,
      "other": $other
    }
  }
}
JSON
  printf 'CTRF {"results":{"tool":{"name":"%s"},"summary":{"tests":%d,"passed":%d,"failed":%d,"pending":%d,"skipped":%d,"other":%d}}}\n' \
    "$tool" "$tests" "$passed" "$failed" "$pending" "$skipped" "$other"
  [ "$failed" -eq 0 ]
}

# Upstream's whole QtTest suite: the 13 tests tests/CMakeLists.txt registers with ctest, built by
# build.sh with normal flags, run with the same arguments as their add_test(). QtTest asserts parsed
# values, generated output and server replies; sum every test's Totals line. test_mcpserver talks to
# its own server on 127.0.0.1 only. None is skipped.
TESTS="gpuinfo mix_transition_order dataqueue proxyencode exportpresetdialog edittransactiondialog
  exportpresetproperties filteranimation addonqmlgenerator subtitles hwdecoder_settings mcpserver util"
export HOME="${TMPDIR:-/tmp}/shotcut-test-home.$$"   # tests that touch QSettings write here, not ~
mkdir -p "$HOME"
passed=0 failed=0 skipped=0
log="$(mktemp)"
for t in $TESTS; do
  runner="$SRC/build/mayhem/test_$t"
  args=()
  case "$t" in exportpresetdialog|edittransactiondialog) args=(-platform offscreen) ;; esac
  if [ ! -x "$runner" ]; then
    echo "test runner $runner missing — mayhem/build.sh must build it" >&2
    failed=$((failed + 1)); continue
  fi
  QT_QPA_PLATFORM=offscreen "$runner" "${args[@]}" > "$log" 2>&1
  rc=$?
  cat "$log"
  totals="$(grep -E '^Totals: [0-9]+ passed, [0-9]+ failed, [0-9]+ skipped' "$log" | tail -1)"
  if [ -z "$totals" ]; then
    echo "test_$t: no QtTest Totals line (rc=$rc)" >&2
    failed=$((failed + 1)); continue
  fi
  p=$(echo "$totals" | sed -E 's/^Totals: ([0-9]+) passed.*/\1/')
  f=$(echo "$totals" | sed -E 's/.* ([0-9]+) failed.*/\1/')
  k=$(echo "$totals" | sed -E 's/.* ([0-9]+) skipped.*/\1/')
  [ "$rc" -eq 0 ] || [ "$f" -gt 0 ] || f=1
  passed=$((passed + p)) failed=$((failed + f)) skipped=$((skipped + k))
done
rm -rf "$log" "$HOME"
emit_ctrf "qtest" "$passed" "$failed" "$skipped"
