# Moonfin for iPhone, iPad, and Apple TV

Open `MoonfinNative.xcodeproj` with Xcode 27 or later. Select **MoonfinNative** for iPhone and iPad, or **MoonfinNativeTV** for Apple TV. The deployment minimum is iOS, iPadOS, or tvOS 26. Building with the Xcode 27 SDK adopts the system’s refreshed tab bars, navigation, and Liquid Glass controls on OS 27.

Connect a Jellyfin or Emby server from the welcome screen. An address without a scheme uses HTTPS. Enter the full URL, including its path prefix, for a server behind a reverse proxy. For a local server configured for HTTP, enter the `http://` scheme explicitly. Jellyfin accounts can also sign in or approve another device through Quick Connect. For Plex, choose **Link a Plex Account**, approve the code at Plex, and select a server.

For a server-free preview, add `--demo` to the scheme’s launch arguments. Add `--fresh` alongside it to see the welcome screen. The demo uses a bundled video and temporary downloads. It never connects to a server.

## Test

Run the two shared schemes from Xcode’s Test action, or use the CLI with installed simulator names.

```sh
xcodebuild test -project MoonfinNative.xcodeproj -scheme MoonfinNative \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro'
xcodebuild test -project MoonfinNative.xcodeproj -scheme MoonfinNativeTV \
  -destination 'platform=tvOS Simulator,name=Apple TV 4K (3rd generation)'
```

When adding or removing Swift source files or changing target settings, regenerate the checked-in project with `xcodegen generate` from this directory.

For the optional Matroska compatibility build, run `python3 native-apple/Integration/prepare-aether-build.py` from the repository root with XcodeGen installed. It verifies the pinned AetherEngine source and iOS device and simulator decoder binaries, prepares source and license notices, and generates `MoonfinNativeAether.xcodeproj`. Open that project and select **MoonfinNative** for iPhone and iPad. The standard project and Apple TV build keep using AVKit without preparing these dependencies. The downloaded files and the optional project are ignored by Git. Use a separate derived data directory for each project when overriding Xcode’s default.

An H.264/AAC Matroska title can offer **Try Compatibility Playback** after AVKit rejects the direct stream. Versions with an active edit list, synchronized playback, and videos started with AirPlay active use AVKit.

See [feature coverage and verification](PARITY.md) for the Swift tests translated from Flutter and parity gaps. The [live Jellyfin runner](Integration/README.md) provisions a disposable server and exercises real EDL playback.
