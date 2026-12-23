#!/bin/zsh
# ./build.sh        builds build/Midair.app for yourself
# ./build.sh test   builds build/test/Midair.app with the self-test hooks
# ./build.sh share  builds build/share/Midair.zip to give to someone, with nothing about you in it
set -e
cd "${0:A:h}"
FLAGS=(-c release); APP=build/Midair.app
[[ $1 == test ]] && { FLAGS+=(--scratch-path .build-test -Xswiftc -DMIDAIR_TEST); APP=build/test/Midair.app; }
[[ $1 == share ]] && { FLAGS+=(--scratch-path .build-share -Xswiftc -file-prefix-map -Xswiftc "$PWD=."); APP=build/share/Midair.app; }
swift build $FLAGS --product Midair
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$(swift build $FLAGS --show-bin-path)/Midair" "$APP/Contents/MacOS/"
[[ -f build/Midair.icns ]] || { swiftc -parse-as-library Tools/icon.swift Sources/Midair/Bloom.swift -o build/icon && build/icon build/Midair.iconset && iconutil -c icns build/Midair.iconset -o build/Midair.icns; }
cp build/Midair.icns "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.freefall.app</string>
<key>CFBundleName</key><string>Midair</string>
<key>CFBundleExecutable</key><string>Midair</string>
<key>CFBundleIconFile</key><string>Midair</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.1</string>
<key>CFBundleVersion</key><string>2</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
<key>NSAppleEventsUsageDescription</key><string>Midair texts you back through Messages when you text it.</string>
<key>NSMicrophoneUsageDescription</key><string>Midair listens while a live conversation is on.</string>
<key>NSSpeechRecognitionUsageDescription</key><string>Midair listens for the word Jarvis. This happens on your Mac only.</string>
<key>NSDesktopFolderUsageDescription</key><string>Midair reads and changes files on your Desktop when you ask it to.</string>
<key>NSDocumentsFolderUsageDescription</key><string>Midair reads and changes files in Documents when you ask it to.</string>
<key>NSDownloadsFolderUsageDescription</key><string>Midair reads and changes files in Downloads when you ask it to.</string>
<key>NSRemovableVolumesUsageDescription</key><string>Midair reads and changes files on external drives when you ask it to.</string>
<key>NSNetworkVolumesUsageDescription</key><string>Midair reads and changes files on network drives when you ask it to.</string>
</dict></plist>
P
# Where the source is, so Midair can edit and rebuild itself. Left out of shared copies.
[[ $1 == share ]] || /usr/libexec/PlistBuddy -c "Add :MidairSource string $PWD" "$APP/Contents/Info.plist"
# A real certificate keeps macOS permissions across rebuilds; ad-hoc signing loses them.
ID=$(security find-identity -v -p codesigning | awk '/Apple Development|Developer ID Application/{print $2; exit}')
# A shared copy is signed without a name, because a personal certificate contains your email.
[[ $1 == share ]] && { ID=; strip -Sx "$APP/Contents/MacOS/Midair"; }
# The hardened runtime stops other programs loading code into Midair and borrowing its permissions.
codesign --force --options runtime --entitlements Midair.entitlements --sign "${ID:--}" "$APP"
if [[ $1 == share ]]; then
  if grep -rqaF -e "$HOME" -e "/Users/$USER" "$APP"; then echo "Stopped: this copy contains your home folder path."; exit 1; fi
  cp "Tools/READ ME FIRST.txt" LICENSE build/share/
  (cd build/share && rm -f Midair.zip && mkdir Midair && mv Midair.app "READ ME FIRST.txt" LICENSE Midair/ && ditto -c -k --norsrc --keepParent Midair Midair.zip && rm -rf Midair)
  APP=build/share/Midair.zip
fi
echo "Built $APP"
