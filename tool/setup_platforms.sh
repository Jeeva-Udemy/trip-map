#!/usr/bin/env bash
# Generates the android/ios/web platform folders with `flutter create`
# (existing files in lib/, assets/, pubspec.yaml are NOT overwritten)
# and adds the permissions/settings MapLibre and location need.
set -euo pipefail
PLATFORMS="${1:-android,ios,web}"

flutter create . --platforms="$PLATFORMS" --org com.jeeva.tourguide --project-name flutter_map_app
rm -rf test   # default counter-app test does not apply to this app

if [ -f android/app/src/main/AndroidManifest.xml ]; then
  M=android/app/src/main/AndroidManifest.xml
  if ! grep -q ACCESS_FINE_LOCATION "$M"; then
    sed -i.bak 's#<application#<uses-permission android:name="android.permission.INTERNET"/>\
    <uses-permission android:name="android.permission.ACCESS_FINE_LOCATION"/>\
    <uses-permission android:name="android.permission.ACCESS_COARSE_LOCATION"/>\
    <application#' "$M" && rm -f "$M.bak"
  fi
  sed -i.bak 's#android:label="[^"]*"#android:label="Tour Guide Map"#' "$M" && rm -f "$M.bak"
  for G in android/app/build.gradle.kts android/app/build.gradle; do
    [ -f "$G" ] && sed -i.bak -E 's/minSdk( =|Version) flutter\.minSdkVersion/minSdk = 24/' "$G" && rm -f "$G.bak"
  done
fi

if [ -f ios/Runner/Info.plist ] && command -v /usr/libexec/PlistBuddy >/dev/null; then
  P=ios/Runner/Info.plist
  /usr/libexec/PlistBuddy -c "Add :NSLocationWhenInUseUsageDescription string 'Shows your position and road routes to tourist places.'" "$P" || true
  /usr/libexec/PlistBuddy -c "Set :CFBundleDisplayName 'Tour Guide Map'" "$P" || true
fi
if [ -f ios/Podfile ]; then
  sed -i.bak -E "s/^#? ?platform :ios, '[0-9.]+'/platform :ios, '15.5'/" ios/Podfile && rm -f ios/Podfile.bak
fi
if [ -f ios/Runner.xcodeproj/project.pbxproj ]; then
  sed -i.bak -E 's/IPHONEOS_DEPLOYMENT_TARGET = [0-9.]+;/IPHONEOS_DEPLOYMENT_TARGET = 15.5;/g' ios/Runner.xcodeproj/project.pbxproj && rm -f ios/Runner.xcodeproj/project.pbxproj.bak
fi
if [ -f web/index.html ]; then
  sed -i.bak 's#<title>[^<]*</title>#<title>Tour Guide Map</title>#' web/index.html && rm -f web/index.html.bak
fi
echo "Platform setup done."
