#!/bin/sh
# Builds "Film Scanner.app" next to this script. Needs Xcode (or its command line tools) and: brew install libusb
set -e
cd "$(dirname "$0")"
A="Film Scanner.app"
U=$(brew --prefix libusb)
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT

for f in usb picture; do
  clang -O3 -ffast-math -Wall -mmacosx-version-min=14.0 -I"$U/include" -c "Sources/$f.c" -o "$T/$f.o"
done
swiftc -O -wmo -swift-version 5 -parse-as-library -target "$(uname -m)-apple-macos14.0" \
  -import-objc-header Sources/scanner.h Sources/*.swift "$T/usb.o" "$T/picture.o" \
  "$U/lib/libusb-1.0.a" -framework QuickLook -framework IOKit -framework Security -o "$T/app"

rm -rf "$A"
mkdir -p "$A/Contents/MacOS" "$A/Contents/Resources"
cp "$T/app" "$A/Contents/MacOS/Film Scanner"
cp Resources/Info.plist "$A/Contents/"
cp Resources/AppIcon.icns Resources/libusb-LICENSE.txt LICENSE "$A/Contents/Resources/"
codesign --force --sign - "$A"
echo "Built $PWD/$A"
