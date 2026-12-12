#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
output="$PWD/.build"
app="$output/Assistant.app"
copy="$output/Prototype Workouts"

mkdir -p "$output"
if [[ $# -gt 1 ]]; then
    echo "Использование: bash scripts/build.sh [путь к папке Workouts]" >&2
    exit 2
fi

if [[ $# -eq 1 && ! -d "$copy/📓 Journal" ]]; then
    if [[ ! -d "$1/📓 Journal" ]]; then
        echo "Укажите папку Workouts, в которой находится 📓 Journal." >&2
        exit 2
    fi
    staging="$(mktemp -d "$output/journal.XXXXXX")"
    trap 'rm -rf "$staging"' EXIT
    cp -RP "$1" "$staging/Workouts"
    if [[ -e "$copy" || -L "$copy" ]]; then
        echo "Рядом со сборкой уже есть неполная копия журнала: $copy" >&2
        exit 2
    fi
    mv "$staging/Workouts" "$copy"
fi

mkdir -p "$app/Contents/MacOS" "$output/ModuleCache"
cp Resources/Info.plist "$app/Contents/Info.plist"
sources=()
while IFS= read -r -d '' source; do
    sources+=("$source")
done < <(find Sources -type f -name '*.swift' -print0)
swiftc -swift-version 6 -warnings-as-errors -parse-as-library \
    -target "$(uname -m)-apple-macosx14.0" \
    -module-cache-path "$output/ModuleCache" \
    -Xcc "-fmodules-cache-path=$output/ModuleCache" \
    "${sources[@]}" -o "$app/Contents/MacOS/Assistant"
codesign --force --sign - "$app"
echo "$app"
