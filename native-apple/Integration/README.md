# Live Jellyfin playback

Run the opt-in XCTest suite on an iPhone simulator with Docker, FFmpeg, Python 3, and the full Xcode installation available. The runner builds the Jellyfin EDL plugin from a local checkout and starts Jellyfin 12.4 on a Docker-assigned loopback port. It creates two synthetic H.264/AAC movies and a temporary test account, then stops the server when the suite ends.

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  python3 native-apple/Integration/run-live-jellyfin.py SIMULATOR_ID \
  --plugin-source ../jellyfin-edl
```

Use `xcrun simctl list devices available` to find the iPhone simulator identifier. The plugin checkout must target Jellyfin 12 and support the default `edl/<media stem>.edl` layout.

The suite verifies authenticated catalog search and detail loading, direct playback with a real version-specific plugin export, cut and mute behavior in AVPlayer, a stop position persisted by Jellyfin, forced HLS transcoding, and ordinary playback for a title without an EDL. The server's minimum resume duration is lowered for the synthetic clips so Jellyfin persists their positions.

The standard test scheme skips the live suite unless the environment is configured. The runner configures a separate test launch, keeps the generated credentials in a private temporary file, and prints the XCTest result bundle path.
