#!/usr/bin/env bash
# Generates the android/ios/web platform folders with `flutter create`
# (existing files in lib/ and pubspec.yaml are NOT overwritten) and adds the
# permissions / settings the app needs (location, photos, Google sign-in).
#   env GOOGLE_IOS_CLIENT_ID (optional) – adds the iOS Google sign-in URL scheme
set -euo pipefail
PLATFORMS="${1:-android,ios,web}"
COMPILE_SDK=36   # plugins such as flutter_quick_video_encoder ship with compileSdk 33; AndroidX deps need >= 34

flutter create . --platforms="$PLATFORMS" --org com.jeeva.tourguide --project-name flutter_map_app
rm -rf test   # default counter-app test does not apply to this app

# ---------------- Android ----------------
if [ -f android/app/src/main/AndroidManifest.xml ]; then
  M=android/app/src/main/AndroidManifest.xml
  if ! grep -q ACCESS_FINE_LOCATION "$M"; then
    sed -i.bak 's#<application#<uses-permission android:name="android.permission.INTERNET"/>\
    <uses-permission android:name="android.permission.ACCESS_NETWORK_STATE"/>\
    <uses-permission android:name="android.permission.ACCESS_FINE_LOCATION"/>\
    <uses-permission android:name="android.permission.ACCESS_COARSE_LOCATION"/>\
    <uses-permission android:name="android.permission.WAKE_LOCK"/>\
    <uses-permission android:name="android.permission.WRITE_EXTERNAL_STORAGE" android:maxSdkVersion="28"/>\
    <application#' "$M" && rm -f "$M.bak"
  fi
  sed -i.bak 's#android:label="[^"]*"#android:label="Tour Guide"#' "$M" && rm -f "$M.bak"
  # stop the build if the location permissions did not make it into the manifest
  if ! grep -q 'android.permission.ACCESS_FINE_LOCATION' "$M"; then
    echo "::error::Location permissions are missing from AndroidManifest.xml"; exit 1
  fi
  grep -n 'uses-permission' "$M"
  for G in android/app/build.gradle.kts android/app/build.gradle; do
    if [ -f "$G" ]; then
      sed -i.bak -E 's/minSdk( =|Version) flutter\.minSdkVersion/minSdk = 24/' "$G" && rm -f "$G.bak"
      # app module: compile against a new enough SDK for the AndroidX libraries
      sed -i.bak -E "s/compileSdk(Version)?( =)? flutter\.compileSdkVersion/compileSdk = $COMPILE_SDK/" "$G" && rm -f "$G.bak"
    fi
  done

  # Plugin modules (e.g. flutter_quick_video_encoder, compileSdk 33) use their own compileSdk,
  # which makes :plugin:checkReleaseAarMetadata fail. Force a newer one on every subproject.
  ROOT=""
  for R in android/build.gradle.kts android/build.gradle; do
    if [ -f "$R" ]; then ROOT="$R"; break; fi
  done
  if [ -n "$ROOT" ] && ! grep -q 'forceCompileSdk' "$ROOT"; then
    if [[ "$ROOT" == *.kts ]]; then
      cat >> "$ROOT" <<EOF

// forceCompileSdk: some plugins ship with an old compileSdk
subprojects {
    if (project.name != "app") {
        val forceCompileSdk: Project.() -> Unit = {
            extensions.findByName("android")?.withGroovyBuilder {
                "compileSdkVersion"($COMPILE_SDK)
            }
        }
        if (state.executed) forceCompileSdk() else afterEvaluate { forceCompileSdk() }
    }
}
EOF
    else
      cat >> "$ROOT" <<EOF

// forceCompileSdk: some plugins ship with an old compileSdk
subprojects { p ->
    if (p.name != "app") {
        def forceCompileSdk = {
            if (p.hasProperty("android")) { p.android.compileSdkVersion $COMPILE_SDK }
        }
        if (p.state.executed) { forceCompileSdk() } else { p.afterEvaluate { forceCompileSdk() } }
    }
}
EOF
    fi
    echo "Forced compileSdk $COMPILE_SDK on plugin modules in $ROOT"
  fi
fi

# ---------------- iOS ----------------
if [ -f ios/Runner/Info.plist ] && command -v /usr/libexec/PlistBuddy >/dev/null; then
  P=ios/Runner/Info.plist
  PB=/usr/libexec/PlistBuddy
  $PB -c "Add :NSLocationWhenInUseUsageDescription string 'Shows where you are, distances to places and turn-by-turn directions.'" "$P" || true
  $PB -c "Add :NSPhotoLibraryUsageDescription string 'Add photos when you suggest a tourist place or send a screenshot to support.'" "$P" || true
  $PB -c "Add :NSCameraUsageDescription string 'Take photos of a tourist place you suggest.'" "$P" || true
  $PB -c "Add :NSMicrophoneUsageDescription string 'Record a video of a tourist place you suggest.'" "$P" || true
  $PB -c "Add :NSPhotoLibraryAddUsageDescription string 'Save your trip videos to Photos.'" "$P" || true
  $PB -c "Set :CFBundleDisplayName 'Tour Guide'" "$P" || true
  if [ -n "${GOOGLE_IOS_CLIENT_ID:-}" ]; then
    REV=$(echo "$GOOGLE_IOS_CLIENT_ID" | awk -F. '{for(i=NF;i>0;i--) printf "%s%s",$i,(i>1?".":"")}')
    $PB -c "Add :GIDClientID string $GOOGLE_IOS_CLIENT_ID" "$P" || true
    $PB -c "Add :CFBundleURLTypes array" "$P" || true
    $PB -c "Add :CFBundleURLTypes:0 dict" "$P" || true
    $PB -c "Add :CFBundleURLTypes:0:CFBundleURLSchemes array" "$P" || true
    $PB -c "Add :CFBundleURLTypes:0:CFBundleURLSchemes:0 string $REV" "$P" || true
  fi
fi
if [ -f ios/Podfile ]; then
  sed -i.bak -E "s/^#? ?platform :ios, '[0-9.]+'/platform :ios, '15.5'/" ios/Podfile && rm -f ios/Podfile.bak
fi
if [ -f ios/Runner.xcodeproj/project.pbxproj ]; then
  sed -i.bak -E 's/IPHONEOS_DEPLOYMENT_TARGET = [0-9.]+;/IPHONEOS_DEPLOYMENT_TARGET = 15.5;/g' ios/Runner.xcodeproj/project.pbxproj && rm -f ios/Runner.xcodeproj/project.pbxproj.bak
fi

# ---------------- Web ----------------
if [ -f web/index.html ]; then
  sed -i.bak 's#<title>[^<]*</title>#<title>Tour Guide</title>#' web/index.html && rm -f web/index.html.bak
  # trip video maker (WebCodecs + MP4)
  cp tool/web/trip_video.js web/trip_video.js
  if ! grep -q trip_video.js web/index.html; then
    sed -i.bak 's#</head>#  <script src="trip_video.js"></script>\n</head>#' web/index.html && rm -f web/index.html.bak
  fi
  grep -n 'trip_video.js' web/index.html
fi
echo "Platform setup done."