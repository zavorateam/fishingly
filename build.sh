#!/usr/bin/env bash
set -Eeuo pipefail

APP="fishingly"
ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
TOOLCHAIN_REF="${J2ME_COMPILER_REF:-6264ba9953c122de6e6a1c9ef9eb33f8cdd58e52}"
TOOLCHAIN_DIR="${J2ME_COMPILER_DIR:-$ROOT_DIR/j2me_compiler}"
WTK_HOME="$TOOLCHAIN_DIR/WTK2.5.2"

if [[ ! -x "$WTK_HOME/bin/preverify" || ! -f "$WTK_HOME/lib/cldcapi11.jar" ]]; then
  if [[ -e "$TOOLCHAIN_DIR" ]]; then
    echo "J2ME toolchain directory exists but is incomplete: $TOOLCHAIN_DIR" >&2
    exit 1
  fi
  echo "Fetching pinned J2ME WTK/ProGuard toolchain..."
  git clone --filter=blob:none --no-checkout https://github.com/Feodor0090/j2me_compiler.git "$TOOLCHAIN_DIR"
  git -C "$TOOLCHAIN_DIR" sparse-checkout init --cone
  git -C "$TOOLCHAIN_DIR" sparse-checkout set WTK2.5.2 proguard
  git -C "$TOOLCHAIN_DIR" fetch --depth 1 origin "$TOOLCHAIN_REF"
  git -C "$TOOLCHAIN_DIR" checkout --detach "$TOOLCHAIN_REF"
fi

if [[ -n "${JAVA_HOME:-}" && -x "$JAVA_HOME/bin/javac" ]]; then
  JAVAC="$JAVA_HOME/bin/javac"
  JAR="$JAVA_HOME/bin/jar"
else
  JAVAC="$(command -v javac || true)"
  JAR="$(command -v jar || true)"
fi
if [[ -z "$JAVAC" || -z "$JAR" ]]; then
  echo "A JDK with javac and jar is required. JDK 8 is recommended." >&2
  exit 1
fi

CLDCAPI="$WTK_HOME/lib/cldcapi11.jar"
MIDPAPI="$WTK_HOME/lib/midpapi20.jar"
PREVERIFY="$WTK_HOME/bin/preverify"
PROGUARD="$TOOLCHAIN_DIR/proguard/bin/proguard.sh"
[[ -f "$MIDPAPI" && -x "$PREVERIFY" ]] || {
  echo "The pinned WTK is incomplete: $WTK_HOME" >&2
  exit 1
}

VERSION="$(sed -n 's/^MIDlet-Version: *//p' "$ROOT_DIR/Application Descriptor" | head -n 1 | tr -d '\r')"
[[ -n "$VERSION" ]] || {
  echo "MIDlet-Version is missing from Application Descriptor" >&2
  exit 1
}

BUILD_DIR="$ROOT_DIR/build"
OUTPUT_DIR="$ROOT_DIR/jar"
rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR/classes" "$BUILD_DIR/preverified" "$OUTPUT_DIR"
MANIFEST="$BUILD_DIR/MANIFEST.MF"
cp "$ROOT_DIR/Application Descriptor" "$MANIFEST"
COMMIT="$(git -C "$ROOT_DIR" rev-parse --short HEAD 2>/dev/null || echo unknown)"
printf 'Build-Commit: %s\n' "$COMMIT" >>"$MANIFEST"
sed -i "s|^MIDlet-Jar-URL: .*|MIDlet-Jar-URL: ${APP}-${VERSION}.jar|" "$MANIFEST"

mapfile -t SOURCES < <(find "$ROOT_DIR/src" -type f -name '*.java' -print | sort)
(("${#SOURCES[@]}" > 0)) || {
  echo "No Java sources found under src/" >&2
  exit 1
}

shopt -s nullglob
LIB_JARS=("$WTK_HOME"/lib/*.jar)
shopt -u nullglob
(("${#LIB_JARS[@]}" > 0)) || {
  echo "No WTK libraries found in $WTK_HOME/lib" >&2
  exit 1
}
CLASSPATH="$(
  IFS=:
  printf '%s' "${LIB_JARS[*]}"
)"

echo "Compiling $APP $VERSION..."
(
  cd "$ROOT_DIR"
  "$JAVAC" \
    -bootclasspath "$CLDCAPI:$MIDPAPI" \
    -source 1.3 -target 1.3 \
    -encoding UTF-8 \
    -d "$BUILD_DIR/classes" \
    -classpath "$BUILD_DIR/classes:$CLASSPATH" \
    "${SOURCES[@]}"
)

echo "Preverifying classes..."
chmod +x "$PREVERIFY"
"$PREVERIFY" \
  -classpath "$CLDCAPI:$MIDPAPI:$CLASSPATH:$BUILD_DIR/classes" \
  -d "$BUILD_DIR/preverified" \
  "$BUILD_DIR/classes"

BASE_JAR="$OUTPUT_DIR/${APP}-${VERSION}.jar"
"$JAR" cfm "$BASE_JAR" "$MANIFEST" -C "$BUILD_DIR/preverified" .
if [[ -d "$ROOT_DIR/res" ]]; then
  "$JAR" uf "$BASE_JAR" -C "$ROOT_DIR/res" .
fi

FINAL_JAR="$BASE_JAR"
if [[ "${SKIP_PROGUARD:-0}" != "1" ]]; then
  [[ -f "$PROGUARD" ]] || {
    echo "ProGuard is missing. Set SKIP_PROGUARD=1 to build without obfuscation." >&2
    exit 1
  }
  chmod +x "$PROGUARD"
  OBF_JAR="$OUTPUT_DIR/${APP}-${VERSION}_obf.jar"
  PROGUARD_CONFIG="$BUILD_DIR/proguard.pro"
  cp "$ROOT_DIR/proguard.cfg" "$PROGUARD_CONFIG"
  printf '\n-injars "%s"\n-outjars "%s"\n' \
    "$BASE_JAR" "$OBF_JAR" >>"$PROGUARD_CONFIG"
  for library_jar in "${LIB_JARS[@]}"; do
    printf -- '-libraryjars "%s"\n' "$library_jar" >>"$PROGUARD_CONFIG"
  done
  "$PROGUARD" "@$PROGUARD_CONFIG"
  FINAL_JAR="$OBF_JAR"
fi

FINAL_NAME="$(basename "$FINAL_JAR")"
JAD="$OUTPUT_DIR/${APP}-${VERSION}.jad"
cp "$MANIFEST" "$JAD"
printf 'MIDlet-Jar-Size: %s\n' "$(wc -c <"$FINAL_JAR" | tr -d ' ')" >>"$JAD"
sed -i "s|^MIDlet-Jar-URL: .*|MIDlet-Jar-URL: $FINAL_NAME|" "$JAD"

echo "Build complete:"
echo "  JAR: $FINAL_JAR"
echo "  JAD: $JAD"
