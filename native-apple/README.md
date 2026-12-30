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

For the optional Aether compatibility build, run `python3 native-apple/Integration/prepare-aether-build.py` from the repository root with XcodeGen installed. It verifies the pinned AetherEngine source and iOS device and simulator decoder binaries, prepares source and license notices, and generates `MoonfinNativeAether.xcodeproj`. Open that project and select **MoonfinNative** for iPhone and iPad. The standard project and Apple TV build keep using AVKit without preparing these dependencies. The downloaded files and the optional project are ignored by Git. Use a separate derived data directory for each project when overriding Xcode’s default.

An H.264/AAC Matroska title can offer **Try Compatibility Playback** after AVKit rejects the direct stream. On iPhone, that action can also play a saved Jellyfin MKV or M2TS Original from Downloads while offline. Versions with an active edit list, synchronized playback, and videos started with AirPlay active use AVKit.

## Chromecast sender build

With XcodeGen and CocoaPods installed, run `bash native-apple/Integration/prepare-google-cast.sh` from the repository root. Open `native-apple/GoogleCastBuild/MoonfinNativeCast.xcworkspace` and choose **MoonfinNative**. The separate workspace uses the original sender’s Google Cast no-Bluetooth SDK 4.8.0 and Protobuf 3.29.6. CocoaPods can prepare it offline once those versions are cached. The SDK is provided under the [Google Cast developer terms](https://developers.google.com/cast/docs/terms).

In the Cast-enabled build, open the Chromecast button during Jellyfin, Emby, or Plex video playback and choose a receiver. Plex casting supports movies and episodes stored in one file. Moonfin pauses playback on the device and shows a casting screen where you can reopen the receiver’s play, pause, seek, stop, volume, and mute controls. Stopping the cast reveals the same paused video. The receiver uses its own network connection to reach the media server.

Chromecast is also available during Silo movie and episode playback. Moonfin starts a receiver session for the current edition and ends the session on the device. Silo saves the receiver’s position on the title’s timeline. Stopping the cast returns to the title.

Track shipped and remaining work in the [parity roadmap](PARITY-ROADMAP.md). The [verification guide](PARITY.md) maps Flutter behaviors to Swift tests. The [live Jellyfin runner](Integration/README.md) provisions a disposable server and exercises real EDL playback.
