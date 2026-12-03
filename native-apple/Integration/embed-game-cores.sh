#!/bin/sh
set -eu

licenses_directory="$SRCROOT/../assets/licenses/cores"
case "$PLATFORM_NAME" in
  iphoneos) cores_directory="$SRCROOT/../ios/game_host/cores" ;;
  appletvos) cores_directory="$SRCROOT/../tvos/Frameworks/Cores" ;;
  iphonesimulator)
    cores_directory=/dev/null
    licenses_directory=
    if [ "$CONFIGURATION" = Debug ] && [ -n "${MOONFIN_GAME_TEST_FRAMEWORKS:-}" ]; then
      cores_directory="$MOONFIN_GAME_TEST_FRAMEWORKS"
    fi
    ;;
  *) exit 0 ;;
esac

frameworks_directory="$TARGET_BUILD_DIR/$FRAMEWORKS_FOLDER_PATH"
for core in fceumm snes9x gambatte mgba genesis_plus_gx pcsx_rearmed; do
  framework="${core}_libretro.framework"
  destination="$frameworks_directory/$framework"
  if [ -d "$cores_directory/$framework" ]; then
    mkdir -p "$frameworks_directory"
    /usr/bin/ditto "$cores_directory/$framework" "$destination"
    if [ -n "$licenses_directory" ]; then
      /usr/bin/install -m 644 "$licenses_directory/$core.txt" "$destination/License.txt"
    fi
    if [ "${CODE_SIGNING_ALLOWED:-NO}" = YES ] && [ -n "${EXPANDED_CODE_SIGN_IDENTITY:-}" ]; then
      /usr/bin/codesign --force --sign "$EXPANDED_CODE_SIGN_IDENTITY" "$destination"
    fi
  elif [ -d "$destination" ]; then
    rm -rf "$destination"
  fi
done
