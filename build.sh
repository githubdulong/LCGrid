#!/bin/bash
set -e
cd "$(dirname "$0")"
SDK="${IOS_SDK:-$(xcrun --sdk iphoneos --show-sdk-path)}"
clang -Os -arch arm64 -isysroot "$SDK" -miphoneos-version-min=15.0 -dynamiclib -fobjc-arc \
 -framework UIKit -framework Foundation -framework QuartzCore -framework CoreGraphics -framework ImageIO -framework LocalAuthentication \
 -install_name @rpath/LCGrid.dylib -o LCGrid.dylib LCGrid.m
strip -x LCGrid.dylib
codesign -f -s - LCGrid.dylib
file LCGrid.dylib
