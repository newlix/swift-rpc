#!/usr/bin/env bash
# integration/kotlin's lint: ktfmt in the Kotlin coding conventions' style (4-space indent, 100 columns) for the
# layout of the files written by hand, and detekt with integration/kotlin/detekt.yml for every rule, on the
# generated files too. `scripts/kotlin-lint.sh format` rewrites the layout instead.
set -euo pipefail
usage="usage: scripts/kotlin-lint.sh lint|format"
[ $# -eq 1 ] || { echo "$usage" >&2; exit 2; }
mode=$1
cd "$(dirname "$0")/../integration/kotlin"

# The tools are jars run by java, each fetched once at its pinned version and checked against its sha256 before it
# is kept: a run after the first needs no network, and build.gradle.kts gains no plugin.
tools="${XDG_CACHE_HOME:-$HOME/.cache}/onerpc-gate"
fetch() { # file url sha256
  [ ! -f "$tools/$1" ] || return 0
  mkdir -p "$tools"
  local part
  part=$(mktemp "$tools/$1.XXXXXX")
  curl -fsSL -o "$part" "$2" || { rm -f "$part"; echo "kotlin-lint: $2 was not fetched" >&2; exit 1; }
  if [ "$(sha256sum "$part" | cut -d' ' -f1)" != "$3" ]; then
    rm -f "$part"
    echo "kotlin-lint: $2 is not the file its sha256 names" >&2
    exit 1
  fi
  mv "$part" "$tools/$1"
}
maven=https://repo1.maven.org/maven2
fetch ktfmt-0.65.1-with-dependencies.jar \
  https://github.com/Kotlin/ktfmt/releases/download/v0.65.1/ktfmt-0.65.1-with-dependencies.jar \
  97caf2a7f78fe4d129e96b53d6df238d00540c2fc35cb930a86548ebfeb36da1

# a generated file's layout is its generator's
written=()
while IFS= read -r file; do
  [[ $(head -n 1 "$file") == "// Code generated "*" DO NOT EDIT." ]] || written+=("$file")
done < <(find src -name '*.kt' | sort)
ktfmt() { java -jar "$tools/ktfmt-0.65.1-with-dependencies.jar" --kotlinlang-style "$@" "${written[@]}"; }
case $mode in
  format)
    # one pass can leave a file the next pass changes again
    for _ in 1 2 3 4; do
      if ktfmt --set-exit-if-changed; then exit 0; fi
    done
    echo "kotlin-lint: ktfmt still changed a file on its fourth pass" >&2
    exit 1
    ;;
  lint) ;;
  *) echo "$usage" >&2; exit 2 ;;
esac
if ! ktfmt --dry-run --set-exit-if-changed; then
  echo "kotlin-lint: ktfmt would change the files above: scripts/kotlin-lint.sh format rewrites them" >&2
  exit 1
fi

fetch detekt-cli-1.23.8-all.jar \
  https://github.com/detekt/detekt/releases/download/v1.23.8/detekt-cli-1.23.8-all.jar \
  2ce2ff952e150baf28a29cda70a363b0340b3e81a55f43e51ec5edffc3d066c1
# the standard library of the Kotlin detekt 1.23.8 embeds: given the build's newer one, detekt resolves no
# standard library call and every rule that needs one (println, exitProcess) is silent, with no error
fetch kotlin-stdlib-2.0.21.jar \
  $maven/org/jetbrains/kotlin/kotlin-stdlib/2.0.21/kotlin-stdlib-2.0.21.jar \
  f31cc53f105a7e48c093683bbd5437561d1233920513774b470805641bedbc09
# the project's dependencies, at build.gradle.kts's versions, so detekt resolves their annotations and types
serialization=1.11.0
junit=4.13.2
for dependency in "org.jetbrains.kotlinx:kotlinx-serialization-json:$serialization" "junit:junit:$junit"; do
  grep -q "\"$dependency\"" build.gradle.kts || {
    echo "kotlin-lint: integration/kotlin/build.gradle.kts takes no $dependency: give this script its version and the sha256 of its jars" >&2
    exit 1
  }
done
fetch kotlinx-serialization-core-jvm-$serialization.jar \
  $maven/org/jetbrains/kotlinx/kotlinx-serialization-core-jvm/$serialization/kotlinx-serialization-core-jvm-$serialization.jar \
  f4a801c647d4351327cd9e1ac4113e2be9ea37a64ab0abae269c25a52e28f35d
fetch kotlinx-serialization-json-jvm-$serialization.jar \
  $maven/org/jetbrains/kotlinx/kotlinx-serialization-json-jvm/$serialization/kotlinx-serialization-json-jvm-$serialization.jar \
  563a25b4eb5c9128ae9c2479f3d1a5c44dcd176112b91cf03682e906eba5c935
fetch junit-$junit.jar $maven/junit/junit/$junit/junit-$junit.jar \
  8e495b634469d64fb8acfa3495a065cbacc8a0fff55ce1e31007be4c16dc57d3

# The classpath and the JDK give detekt the types its type-resolving rules read (!!, println, a Java platform
# type): without them those rules are silent, with no error.
jdk=$(dirname "$(dirname "$(readlink -f "$(command -v java)")")")
detekt() { # source folder
  java -jar "$tools/detekt-cli-1.23.8-all.jar" --input "$1" \
    --config detekt.yml --build-upon-default-config \
    --classpath "$tools/kotlin-stdlib-2.0.21.jar:$tools/kotlinx-serialization-core-jvm-$serialization.jar:$tools/kotlinx-serialization-json-jvm-$serialization.jar:$tools/junit-$junit.jar" \
    --jdk-home "$jdk" --jvm-target 21
}
detekt src
# The failure the classpath and the JDK guard against is silence, so a println and a platform type planted in a
# copy of the sources must still be reported.
plant=$(mktemp -d)
trap 'rm -rf "$plant"' EXIT
cp -R src "$plant/"
printf 'package app.api\n\ninternal fun lintPlant() {\n    println("plant")\n}\n\nfun lintPlantOfJava() = System.getProperty("plant")\n' \
  >"$plant/src/main/kotlin/app/api/LintPlant.kt"
if detekt "$plant/src" >"$plant/detekt.txt" 2>&1 ||
  ! grep -q 'LintPlant\.kt:4:5: .*\[ForbiddenMethodCall\]' "$plant/detekt.txt" ||
  ! grep -q 'LintPlant\.kt:7:.*\[HasPlatformType\]' "$plant/detekt.txt"; then
  cat "$plant/detekt.txt" >&2
  echo "kotlin-lint: detekt did not report the planted println and platform type: its type-resolving rules are silent" >&2
  exit 1
fi
echo "kotlin-lint: ktfmt and detekt clean, a planted println and platform type reported"
