# Local server discovery

Use **Find Nearby Servers** on the native server connection screen to discover Jellyfin and Emby servers. Discovery sends each server's UDP query on port 7359 after the user taps the button. Selecting a result fills in the address and server type for the normal login workflow.

On iPhone and iPad, Apple requires a provisioning profile approved for the multicast networking entitlement to send UDP broadcasts. For a build using such a profile, set the target's Code Signing Entitlements setting to `Config/LocalNetworkDiscovery.entitlements`. If you already use a custom entitlements file, add its `com.apple.developer.networking.multicast` entry to that file and keep your existing entries. The standard project leaves provisioning up to the signer. The local network permission prompt is still required. [Apple's local network privacy guidance](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy)

Enter the server address manually if the signed build or the network cannot send discovery broadcasts. The loopback XCTest verifies both provider queries and the response parser. Physical-device broadcast delivery requires the provisioned build and a local server on the same network. [Jellyfin networking documentation](https://jellyfin.org/docs/general/networking/)
