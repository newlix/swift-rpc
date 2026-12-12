#!/usr/bin/env bash
# Swift's tests run twice: here on Linux, as the servers run them, and on the Mac, whose Foundation the apps have.
# The Mac's leg needs checked-in files alone: it runs beside the steps here and is collected last.
set -uo pipefail

[ $# -eq 1 ] || { echo "usage: ./integration.sh <ssh host of a Mac that runs Swift>" >&2; exit 2; }
[ "$(uname)" = Linux ] || { echo "./integration.sh runs from Linux, where it tests the servers' Swift; this is $(uname)" >&2; exit 2; }
root=$(cd "$(dirname "$0")" && pwd)
mac=$1
failed=0

wire_tests=5
client_tests=10
kotlin_client_tests=11
server_tests=16
kotlin_reports=TEST-app.api
server_tests_file=Tests/ServerTests/APIServerTests.swift

work=$(mktemp -d)
ssh_options=(-o BatchMode=yes -o ConnectTimeout=5)
remote=""
darwin=""
not_reached=""
cleanup() {
  local stop=""
  if [ -n "$darwin" ]; then
    kill "$darwin" 2>/dev/null
    wait "$darwin" 2>/dev/null
    # the leg not collected still runs on the Mac: its own process group there, led by the shell whose id it wrote
    stop="kill -- -\$(cat '$remote/pid') 2>/dev/null; "
  fi
  [ -z "$remote" ] || ssh "${ssh_options[@]}" "$mac" "${stop}rm -rf '$remote'"
  rm -rf "$work"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# A step's seconds are counted from began, set where the step starts, or are given: the Mac's are measured there.
began=$SECONDS
result() {
  local seconds=${4:-$((SECONDS - began))}
  case $2 in
    passed) echo "$1: ran and passed: $3 (${seconds}s)" ;;
    failed) echo "$1: FAILED: $3 (${seconds}s)"; failed=1 ;;
    *) echo "$1: NOT RUN: $3"; failed=1 ;;
  esac
}

why() {
  local lines
  lines=$(grep -E "$2" "$1" | head -60)
  if [ -n "$lines" ]; then printf '%s\n' "$lines"; else tail -n 20 "$1"; fi
}
swift_why() { why "$1" '✘|↳|error:|Test run with'; }

copy() { tar -C "$root" --exclude .build --exclude .gradle --exclude .kotlin --exclude build -cf - integration/wire.json "$@"; }

swift_result() {
  local app server
  # Swift Testing's last line of each test target; XCTest's "Executed 0 tests" alone would exit 0 too
  if app=$(grep -E "Test run with $((wire_tests + client_tests)) tests in 2 suites passed" "$2") &&
    server=$(grep -E "Test run with $server_tests tests in 1 suite passed" "$2"); then
    result "$1" passed "${app#*✔ }; ${server#*✔ }" "${3:-}"
  else
    swift_why "$2"
    result "$1" failed "the $wire_tests wire tests, the $client_tests client tests and the $server_tests server tests did not all run and pass" "${3:-}"
  fi
}

# $2 holds the output of swift build in integration/reduced, and $3 its exit status
reduced_result() {
  if [ "$3" = 0 ] && grep -q '^Build complete!' "$2"; then
    result "$1" passed "each API with fewer kinds of method builds with its handlers, a call of apiAnswer and a client call" "${4:-}"
  else
    swift_why "$2"
    result "$1" failed "integration/reduced did not build: an API with fewer kinds of method has a server file its handlers or its call of apiAnswer do not fit" "${4:-}"
  fi
}

# The Mac's leg: one ssh in the background, which takes the copy, tests and builds it, and gives back each
# step's output with its exit status and seconds.
cat >"$work/darwin.sh" <<'DARWIN'
cd "$(dirname "$0")/integration" || exit
SECONDS=0
(cd swift && env -u ONERPC_UPDATE swift test) >swift.out 2>&1
echo "$SECONDS" >swift.seconds
SECONDS=0
(cd reduced && swift build) >reduced.out 2>&1
echo "$? $SECONDS" >reduced.status
tar -cf - swift.out swift.seconds reduced.out reduced.status
DARWIN
remote=$(ssh "${ssh_options[@]}" "$mac" 'command -v swift >/dev/null || exit 3; mktemp -d')
case $? in
  0)
    copy integration/swift integration/reduced -C "$work" darwin.sh >"$work/darwin-copy.tar"
    ssh "${ssh_options[@]}" "$mac" "echo \$\$ >'$remote/pid'; tar -C '$remote' -xf - && bash '$remote/darwin.sh'" \
      <"$work/darwin-copy.tar" >"$work/darwin.tar" 2>"$work/darwin.err" &
    darwin=$!
    darwin_began=$SECONDS
    ;;
  255) remote="" not_reached="$mac is not reached by ssh: check that it is on and that its key needs no passphrase typed" ;;
  3) remote="" not_reached="$mac has no swift on the PATH of a command sent by ssh" ;;
  *) remote="" not_reached="mktemp -d made no folder on $mac" ;;
esac

PATH=$HOME/.local/share/swiftly/bin:$PATH
began=$SECONDS
if ! command -v swift >/dev/null; then
  result generated not-run "no swift here"
  result "swift (Linux)" not-run "no swift here"
  result "swift (missing conformance)" not-run "no swift here"
  result "swift (reduced APIs, Linux)" not-run "no swift here"
  result readme not-run "no swift here"
else
  if (cd "$root" && env -u ONERPC_UPDATE swift test --filter theIntegrationProjectsHoldWhatTheModuleWritesNow) >"$work/generated.out" 2>&1 &&
    grep -Eq 'Test run with 1 test in .* passed' "$work/generated.out"; then
    result generated passed "integration/ holds what the module writes now"
  else
    swift_why "$work/generated.out"
    result generated failed "integration/ is stale, or the module's test of it did not run"
  fi
  began=$SECONDS
  if mkdir "$work/linux" && copy integration/swift integration/reduced | tar -C "$work/linux" -xf -; then
    (cd "$work/linux/integration/swift" && env -u ONERPC_UPDATE swift test) >"$work/linux.out" 2>&1
    swift_result "swift (Linux)" "$work/linux.out"
    began=$SECONDS
    # in the copy just built, each of the tests' handlers loses one method's function and their failure its body(of:)
    sed -i -e 's/^  func putDraft(/  func putDraftOfAnotherName(/' -e 's/^  func putNote(/  func putNoteOfAnotherName(/' \
      -e 's/^  static func body(of unanswered/  static func bodyOfAnotherName(of unanswered/' \
      "$work/linux/integration/swift/$server_tests_file"
    if (cd "$work/linux/integration/swift" && swift build --build-tests) >"$work/unhandled.out" 2>&1; then
      result "swift (missing conformance)" failed "handlers with no function for a method, and a failure with no body(of:), compiled"
    elif grep -q "does not conform to protocol 'APISignedOutHandler'" "$work/unhandled.out" &&
      grep -q "does not conform to protocol 'APISignedInHandler'" "$work/unhandled.out" &&
      grep -q "does not conform to protocol 'APIFailure'" "$work/unhandled.out"; then
      result "swift (missing conformance)" passed "a handler with no function for a method, or a failure with no body for an unanswered request, does not compile"
    else
      swift_why "$work/unhandled.out"
      result "swift (missing conformance)" failed "the build failed, and not with all three of: APISignedOutHandler, APISignedInHandler and APIFailure not conformed to"
    fi
    began=$SECONDS
    (cd "$work/linux/integration/reduced" && swift build) >"$work/reduced.out" 2>&1
    reduced_result "swift (reduced APIs, Linux)" "$work/reduced.out" $?
  else
    result "swift (Linux)" failed "integration/swift and integration/reduced could not be copied"
    result "swift (missing conformance)" not-run "integration/swift could not be copied"
    result "swift (reduced APIs, Linux)" not-run "integration/reduced could not be copied"
  fi

  # The package README.md tells a consumer to write, from its own code blocks: a block whose first line is
  # // <path>.swift is that file, the one whose second is // Package.swift: is the manifest, and the sh block that
  # holds swift run generate is the commands, run as they are written. Its dependency alone is rewritten, from
  # the repository's url to this checkout, by a link named OneRPC: a package is known by its folder's name. The
  # package's folder stays under .build/ with its build products, and each run writes its files anew.
  began=$SECONDS
  consumer=$root/.build/readme/server
  mkdir -p "$consumer" && find "$consumer" -mindepth 1 -maxdepth 1 ! -name .build -exec rm -rf {} + &&
    ln -sfn "$root" "$root/.build/readme/OneRPC" &&
    awk -v out="$consumer" '
      /^```/ {
        if (!inside) { inside = 1; count = 0; commands = 0; fence = $0; split("", lines); next }
        inside = 0
        file = ""
        if (lines[1] ~ /^\/\/ [A-Za-z\/]+\.swift$/) file = substr(lines[1], 4)
        else if (lines[2] ~ /^\/\/ Package\.swift:/) file = "Package.swift"
        else if (fence == "```sh" && commands) file = "commands.sh"
        if (file == "") next
        path = out "/" file
        folder = path
        sub(/\/[^\/]*$/, "", folder)
        system("mkdir -p \"" folder "\"")
        for (i = 1; i <= count; i++) print lines[i] >path
        close(path)
        next
      }
      inside { lines[++count] = $0; if ($0 == "swift run generate") commands = 1 }
    ' "$root/README.md" &&
    sed -i 's|\.package(url: "https://github.com/newlix/OneRPC.git", branch: "main")|.package(path: "../OneRPC")|' "$consumer/Package.swift"
  missing=""
  for file in Schema/Notes.swift Package.swift Sources/generate/main.swift Tests/GenerateTests/GenerateTests.swift commands.sh; do
    [ -f "$consumer/$file" ] || missing="$missing $file"
  done
  if [ -n "$missing" ]; then
    result readme failed "README.md has no code block of:$missing"
  elif ! grep -q '\.package(path: "\.\./OneRPC")' "$consumer/Package.swift"; then
    result readme failed "README.md's Package.swift has no line .package(url: \"https://github.com/newlix/OneRPC.git\", branch: \"main\") to point at this checkout"
  elif (cd "$consumer" && env -u ONERPC_UPDATE sh -e commands.sh) >"$work/readme.out" 2>&1 &&
    grep -Eq 'Test run with 1 test in .* passed' "$work/readme.out"; then
    result readme passed "the package of README.md's code blocks generates, and its test of the generated files passes"
  else
    swift_why "$work/readme.out"
    result readme failed "the package of README.md's code blocks did not build, generate and pass its one test"
  fi
fi

began=$SECONDS
if ! command -v java >/dev/null; then
  result kotlin not-run "no java here"
elif ! "$root/scripts/kotlin-lint.sh" lint >"$work/kotlin-lint.out" 2>&1; then
  cat "$work/kotlin-lint.out"
  result kotlin failed "scripts/kotlin-lint.sh lint reports integration/kotlin: ktfmt its layout, which scripts/kotlin-lint.sh format rewrites, or detekt a rule of integration/kotlin/detekt.yml"
elif ! { mkdir "$work/kotlin" && copy integration/kotlin | tar -C "$work/kotlin" -xf -; }; then
  result kotlin failed "integration/kotlin could not be copied"
else
  (cd "$work/kotlin/integration/kotlin" && ./gradlew test --console=plain) >"$work/kotlin.out" 2>&1
  reports=$work/kotlin/integration/kotlin/build/test-results/test
  if grep -q "tests=\"$wire_tests\" skipped=\"0\" failures=\"0\" errors=\"0\"" "$reports/$kotlin_reports.ApiWireTest.xml" 2>/dev/null &&
    grep -q "tests=\"$kotlin_client_tests\" skipped=\"0\" failures=\"0\" errors=\"0\"" "$reports/$kotlin_reports.ApiClientTest.xml" 2>/dev/null; then
    result kotlin passed "$wire_tests wire tests and $kotlin_client_tests client tests ran, 0 failed"
  else
    why "$work/kotlin.out" 'FAILED|AssertionError|e: |What went wrong'
    # what each failing test wanted and got, and how many tests each class ran, are in the reports alone
    grep -ho -e '<failure message="[^"]*"' -e '<testsuite name="[^"]*" tests="[^"]*"' "$reports"/*.xml 2>/dev/null | head -20
    result kotlin failed "the $wire_tests wire tests and the $kotlin_client_tests client tests did not all run and pass"
  fi
fi

if [ -z "$darwin" ]; then
  result "swift (Darwin)" not-run "$not_reached"
  result "swift (reduced APIs, Darwin)" not-run "$not_reached"
else
  wait "$darwin"
  darwin=""
  if mkdir "$work/darwin" && tar -C "$work/darwin" -xf "$work/darwin.tar" 2>/dev/null &&
    read -r swift_seconds <"$work/darwin/swift.seconds" &&
    read -r reduced_status reduced_seconds <"$work/darwin/reduced.status"; then
    swift_result "swift (Darwin)" "$work/darwin/swift.out" "$swift_seconds"
    reduced_result "swift (reduced APIs, Darwin)" "$work/darwin/reduced.out" "$reduced_status" "$reduced_seconds"
  else
    cat "$work/darwin.err"
    result "swift (Darwin)" failed "the copy on $mac gave back no results" $((SECONDS - darwin_began))
    result "swift (reduced APIs, Darwin)" not-run "the copy on $mac gave back no results"
  fi
fi
exit $failed
