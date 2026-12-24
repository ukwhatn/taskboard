#!/bin/bash
# Mac の音声認識（Haas）を動かす speech.cpp の公式の配布物を取得し、App/Vendor/SpeechCpp.xcframework に組む（docs/development.md「依存の版」）。
# `xcodegen generate` の前に毎回走る（App/project.yml の preGenCommand）。同じ版を組み終えていれば何もしない。
# framework の名前を Speech にしないのは、Apple の Speech.framework と重なるため
#
#   scripts/fetch-speech.sh
set -euo pipefail
version=0.20.0
sha256=51a42cc2b0ad5e084de9f82d9d382af9b777bfeb4f7f058c7fcbc1607940be3a
cd "$(dirname "$0")/.."
out=App/Vendor/SpeechCpp.xcframework
stamp="$version $sha256 $(shasum -a 256 scripts/fetch-speech.sh App/Resources/Licenses/speech.cpp-LICENSE | shasum -a 256 | cut -c1-16)"
[ "$(cat "$out/.stamp" 2>/dev/null || true)" = "$stamp" ] && exit 0

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
curl -fsSL --retry 3 -o "$work/speech.zip" "https://github.com/nyosegawa/speech.cpp/releases/download/v$version/speech-$version-macos-arm64-metal.zip"
echo "$sha256  $work/speech.zip" | shasum -a 256 -c - >/dev/null || { echo "speech.cpp $version の配布物のハッシュが違う" >&2; exit 1; }
unzip -q "$work/speech.zip" -d "$work/zip"

framework="$work/SpeechCpp.framework"
current="$framework/Versions/A"
mkdir -p "$current/Headers" "$current/Modules" "$current/Resources"
cp "$work/zip/speech.h" "$current/Headers/speech.h"
cp App/Resources/Licenses/speech.cpp-LICENSE "$current/Resources/LICENSE"
cp -L "$work/zip/libspeech.4.dylib" "$current/SpeechCpp"
install_name_tool -id @rpath/SpeechCpp.framework/Versions/A/SpeechCpp "$current/SpeechCpp" 2>/dev/null
cat >"$current/Modules/module.modulemap" <<'EOF'
framework module SpeechCpp {
    header "speech.h"
    export *
}
EOF
cat >"$current/Resources/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>SpeechCpp</string>
<key>CFBundleIdentifier</key><string>uk.whatn.taskboard.speechcpp</string>
<key>CFBundleName</key><string>SpeechCpp</string>
<key>CFBundlePackageType</key><string>FMWK</string>
<key>CFBundleShortVersionString</key><string>$version</string>
<key>CFBundleVersion</key><string>$version</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
</dict></plist>
EOF
ln -s A "$framework/Versions/Current"
for item in SpeechCpp Headers Modules Resources; do ln -s "Versions/Current/$item" "$framework/$item"; done
# install name を変えると元の署名が壊れるので付け直す（アプリに入れるときは Xcode がアプリの証明書で署名し直す）
codesign --force --sign - "$framework" 2>/dev/null
xcodebuild -create-xcframework -framework "$framework" -output "$work/SpeechCpp.xcframework" >/dev/null
printf '%s' "$stamp" >"$work/SpeechCpp.xcframework/.stamp"
mkdir -p App/Vendor
rm -rf "$out"
mv "$work/SpeechCpp.xcframework" "$out"
echo "speech.cpp $version を $out に組んだ"
