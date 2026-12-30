#!/usr/bin/env python3
"""Verify the iPhone Mobile download transport settings with installed Jellyfin Moonbase."""

import argparse
import hashlib
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import re
from runpy import run_path
import secrets
from tempfile import TemporaryDirectory
from threading import Lock, Thread
import time
from urllib.parse import urlencode, urlsplit
from zipfile import ZipFile

SCRIPTS = Path(__file__).resolve().parent
DOWNLOAD = run_path(SCRIPTS / "run-download-edition-fixture.py")
DVR = run_path(SCRIPTS / "run-live-jellyfin-dvr.py")
BROWSE = run_path(SCRIPTS / "run-live-jellyfin-library-browse-search.py")
RUN = DOWNLOAD["run"]
PLUGIN_DIGEST = "1483801e320b1bcbe91420e92cb2e903591856329a1c3df8a5f169c554fc712d"
RAW = "/Moonfin/Settings"
MOBILE = RAW + "/Profile/mobile"
OWNER = "Phone Download Viewer"
PEER = "Other Download Viewer"
TITLE = "Download Transport Fixture"
SEED = "MoonfinNativeTests/DownloadQueueTests/testStockDownloadPolicySeedsExactFilesAndProtectsAdmittedTransfers"
SCREEN = "MoonfinNativeUITests/DownloadStorageCapUITests/testStockJellyfinImportsAndPublishesOnlyTheActiveMobileDownloadPolicy"
PUBLISHED = {"defaultDownloadQuality": "mobile360p", "downloadWifiOnly": True, "downloadStorageLimitMb": 10_240}


def save(client, profile, fields):
    reply = client.request(f"{RAW}/Profile/{profile}", "POST", {"profile": fields, "clientId": "fixture-mobile-peer"})
    assert reply.get("success", reply.get("Success")) is True


def exact_movie(admin, owner, owner_id):
    admin.add_library("Download Transport Originals", "movies", "/media")
    admin.request("/Library/Refresh", "POST")
    query = urlencode({"Recursive": "true", "IncludeItemTypes": "Movie", "Fields": "MediaSources"})
    for _ in range(40):
        listing = owner.request(f"/Users/{owner_id}/Items?{query}")["Items"]
        title = next((item for item in listing if item["Name"] == TITLE), None)
        if title:
            source, = owner.request(f"/Users/{owner_id}/Items/{title['Id']}?Fields=MediaSources")["MediaSources"]
            assert source["Id"] == title["Id"] and source["Container"] == "mp4"
            return title["Id"]
        time.sleep(1)
    raise RuntimeError("Stock Jellyfin did not expose the exact Original.")


def prepare(root, archive):
    media = root / "media"
    media.mkdir()
    cache = root / "cache"
    cache.mkdir()
    clip = media / (TITLE + " (2025).mp4")
    RUN("ffmpeg", "-hide_banner", "-loglevel", "error",
        "-f", "lavfi", "-i", "color=blue:duration=24:size=320x180:rate=24",
        "-f", "lavfi", "-i", "sine=frequency=510:duration=24",
        "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p",
        "-c:a", "aac", "-movflags", "+faststart", str(clip))
    (media / (TITLE + " (2025).nfo")).write_text(f"<movie><title>{TITLE}</title><year>2025</year></movie>\n")
    plugin = root / "config" / "plugins" / "Moonfin_3.2.0.0"
    plugin.mkdir(parents=True)
    with ZipFile(archive) as package:
        assert "Moonfin.Server.dll" in package.namelist()
        package.extractall(plugin)
    return hashlib.sha256(clip.read_bytes()).hexdigest()


def saved_originals(device, address, owner_id, peer_id, item, digest):
    directory = DOWNLOAD["local_download_folder"](device)
    records = json.loads((directory / "index.json").read_text())
    summaries = {}
    for identity, position in ((owner_id, 30_000_000), (peer_id, 60_000_000)):
        account = f"jellyfin|{address}|{identity}"
        copies = [row for row in records if row.get("accountID") == account and row.get("itemID") == item]
        assert len(copies) == 1, copies
        copy = copies[0]
        assert copy.get("mediaSourceID") == item and copy.get("positionTicks") == position
        assert hashlib.sha256((directory / copy["fileName"]).read_bytes()).hexdigest() == digest
        summaries[identity] = {"fileName": copy["fileName"], "source": copy["mediaSourceID"], "ticks": copy["positionTicks"]}
    assert len({copy["fileName"] for copy in summaries.values()}) == 2
    return summaries


class DownloadPolicyRelay(BROWSE["LibraryRelay"]):
    def do_GET(self):
        if self.path != "/fixture/state":
            return self.exchange()
        if self.headers.get("X-Moonfin-Fixture-Key") != self.server.fixture_key:
            return self.reply(404)
        return self.reply(200, json.dumps(self.server.state()).encode())

    def do_POST(self):
        if self.path != "/fixture/change-unrelated":
            return self.exchange()
        server = self.server
        if self.headers.get("X-Moonfin-Fixture-Key") != server.fixture_key:
            return self.reply(404)
        save(server.owner, "mobile", {"mediaBarItemCount": 9})
        with server.lock:
            server.receipt["revised"] = True
        return self.reply(200, json.dumps(server.state()).encode())

    def catalog_rejection(self, path, query):
        return None

    def viewer_scope(self):
        match = re.search(r'\bToken="([^"]+)"', self.headers.get("Authorization", ""))
        return self.server.valid_tokens.get(match[1]) if match else None

    def request_rejection(self, path, query, body):
        server = self.server
        settings_write = path.startswith(RAW) and self.command in ("POST", "PUT", "PATCH", "DELETE")
        if path in (RAW, RAW + "/Resolved/mobile") or settings_write:
            if self.viewer_scope() != server.viewer_id:
                with server.lock:
                    server.receipt["wrongScope"] += 1
                return 403
        if settings_write:
            with server.lock:
                server.receipt["writes"] += 1
                if (self.command != "POST" or path != MOBILE or query or server.receipt["writes"] != 1
                        or not server.receipt["revised"]
                        or json.loads(body or b"null") != {"clientId": "moonfin-native-apple", "profile": PUBLISHED}):
                    return 422
        return None

    def observe_response(self, path, query, body, status):
        server = self.server
        with server.lock:
            if path == MOBILE and self.command == "POST" and status == 200:
                server.receipt["accepted"] += 1
            if path in (RAW, RAW + "/Resolved/mobile", MOBILE):
                server.receipt["settingsTrace"].append(
                    {"method": self.command, "path": path, "status": status, "scope": self.viewer_scope()}
                )
            if self.command == "GET" and path.startswith("/Items/") and path.endswith("/Download") and status == 200:
                server.receipt["originalDownloads"] += 1
            elif path.endswith("/PlaybackInfo") or path.startswith(("/Videos/", "/Sessions/Playing", "/Audio/")):
                if not self.observe_bookmark_reconciliation(path, body):
                    server.receipt["mediaReads"] += 1

    def observe_bookmark_reconciliation(self, path, body):
        # The signed seed leaves two ordinary offline bookmarks. Native sign-in can reconcile each once.
        if self.command != "POST" or path != "/Sessions/Playing/Stopped":
            return False
        viewer = self.viewer_scope()
        expected = self.server.bookmarks.get(viewer)
        payload = json.loads(body or b"{}")
        if (expected is None or payload.get("ItemId") != self.server.original or payload.get("MediaSourceId") != self.server.original
                or payload.get("PositionTicks") != expected or "PlaySessionId" in payload
                or viewer in self.server.reconciled_bookmarks):
            return False
        self.server.reconciled_bookmarks.add(viewer)
        self.server.receipt["offlineBookmarkReconciliations"] += 1
        return True

    def reply(self, status, body=b"", content_type="application/json", headers=None):
        route = urlsplit(self.path).path
        if route == "/Users/AuthenticateByName" and status == 200:
            login = json.loads(body)
            with self.server.lock:
                self.server.valid_tokens[login["AccessToken"]] = login["User"]["Id"]
        if route == MOBILE and self.command == "POST" and status == 200:
            with self.server.lock:
                self.server.receipt["lostReceipt"] = True
            return super().reply(503)
        return super().reply(status, body, content_type, headers)


def verify_on_device(options, address, owner, owner_id, owner_password, peer, peer_id, peer_password, item, digest):
    save(owner, "global", {"defaultDownloadQuality": "high1080p", "downloadWifiOnly": True,
                           "downloadStorageLimitMb": 2048, "mediaBarItemCount": 7})
    save(owner, "mobile", {"downloadWifiOnly": False, "downloadStorageLimitMb": 5120, "mediaBarItemCount": 6})
    save(owner, "tv", {"defaultDownloadQuality": "original", "downloadWifiOnly": False, "downloadStorageLimitMb": 0})
    save(peer, "mobile", {"defaultDownloadQuality": "future2160p", "downloadWifiOnly": True,
                          "downloadStorageLimitMb": 1024, "mediaBarItemCount": 2})
    initial = owner.request(RAW)
    peer_before = peer.request(RAW)["mobile"]
    with ThreadingHTTPServer(("127.0.0.1", 0), DownloadPolicyRelay) as relay:
        relay.upstream = urlsplit(address)
        relay.viewer_id, relay.owner = owner_id, owner
        relay.original = item
        relay.bookmarks = {owner_id: 30_000_000, peer_id: 60_000_000}
        relay.reconciled_bookmarks = set()
        relay.tokens, relay.valid_tokens, relay.lock = set(), {}, Lock()
        relay.fixture_key = secrets.token_urlsafe(24)
        relay.receipt = dict(writes=0, accepted=0, wrongScope=0, mediaReads=0,
                             originalDownloads=0, offlineBookmarkReconciliations=0, revised=False,
                             lostReceipt=False, settingsTrace=[])
        endpoint = f"http://127.0.0.1:{relay.server_port}"
        def state():
            stored = owner.request(RAW)
            mobile = stored["mobile"]
            with relay.lock:
                observed = dict(relay.receipt)
            merged = initial["mobile"] | ({"mediaBarItemCount": 9} if observed["revised"] else {})
            if observed["accepted"] == 1:
                merged = merged | PUBLISHED
            return observed | {
                "mobileQuality": owner.request(RAW + "/Resolved/mobile")["defaultDownloadQuality"],
                "mobileWiFiOnly": mobile["downloadWifiOnly"], "mobileStorageMiB": mobile["downloadStorageLimitMb"],
                "unrelatedPreserved": (mobile == merged and all(stored.get(profile) == initial.get(profile)
                                                               for profile in ("global", "desktop", "tv"))),
                "peerPreserved": peer.request(RAW)["mobile"] == peer_before,
                "savedOriginalsPreserved": saved_originals(options.device, endpoint, owner_id, peer_id, item, digest) == seeded,
            }
        relay.state = state
        worker = Thread(target=relay.serve_forever, daemon=True)
        worker.start()
        values = {"URL": endpoint, "KEY": relay.fixture_key, "ITEM": item, "OWNER_NAME": OWNER,
                  "OWNER_PASSWORD": owner_password, "OWNER_ID": owner_id, "PEER_NAME": PEER,
                  "PEER_PASSWORD": peer_password, "PEER_ID": peer_id}
        environment = {f"MOONFIN_DOWNLOAD_SYNC_{key}": value for key, value in values.items()}
        try:
            xctestrun = options.xctestrun.resolve()
            DOWNLOAD["run_hosted_test"](options.device, xctestrun, options.seed_result.resolve(), environment, SEED)
            seeded = saved_originals(options.device, endpoint, owner_id, peer_id, item, digest)
            env = os.environ | {f"TEST_RUNNER_{key}": value for key, value in environment.items()}
            try:
                RUN("xcodebuild", "test-without-building", "-xctestrun", str(xctestrun), "-destination", f"id={options.device}",
                    "-parallel-testing-enabled", "NO", f"-only-testing:{SCREEN}",
                    "-resultBundlePath", str(options.result.resolve()), environment=env)
            finally:
                options.receipt.write_text(json.dumps(state(), indent=2) + "\n")
        finally:
            relay.shutdown()
            worker.join()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--moonbase-archive", type=Path, required=True)
    parser.add_argument("--device", required=True)
    parser.add_argument("--xctestrun", type=Path, required=True)
    parser.add_argument("--seed-result", type=Path, required=True)
    parser.add_argument("--result", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    options = parser.parse_args()
    assert hashlib.sha256(options.moonbase_archive.read_bytes()).hexdigest() == PLUGIN_DIGEST
    with TemporaryDirectory(prefix="moonfin-download-policy-stock-") as folder:
        root = Path(folder)
        digest = prepare(root, options.moonbase_archive)
        container = RUN("docker", "run", "--detach", "--rm", "--publish", "127.0.0.1::8096",
                        "--label", "org.moonfin.fixture=iphone-download-policy-sync",
                        "--mount", f"type=bind,source={root / 'config'},target=/config",
                        "--mount", f"type=bind,source={root / 'cache'},target=/cache",
                        "--mount", f"type=bind,source={root / 'media'},target=/media,readonly",
                        "ghcr.io/jellyfin/jellyfin:12.4", capture=True)
        try:
            address = "http://" + RUN("docker", "port", container, "8096/tcp", capture=True)
            admin = DVR["Jellyfin"](address)
            DVR["initialize_server"](admin, secrets.token_urlsafe(18))
            endpoint = "/Plugins/8c5d0e91-4f2a-4b6d-9e3f-1a7c8d9e0f2b/Configuration"
            config = admin.request(endpoint)
            key = next((key for key in config if key.casefold() == "enablesettingssync"), "EnableSettingsSync")
            admin.request(endpoint, "POST", config | {key: True})
            owner, owner_id, owner_password = DOWNLOAD["ordinary_downloader"](admin, OWNER)
            peer, peer_id, peer_password = DOWNLOAD["ordinary_downloader"](admin, PEER)
            item = exact_movie(admin, owner, owner_id)
            ping = owner.request("/Moonfin/Ping")
            assert ping["installed"] and ping["settingsSyncEnabled"]
            print(f"Stock Jellyfin {admin.request('/System/Info/Public')['Version']} and official Moonbase {ping['version']}.",
                  flush=True)
            verify_on_device(options, address, owner, owner_id, owner_password, peer, peer_id, peer_password, item, digest)
        finally:
            RUN("docker", "stop", container, capture=True)


if __name__ == "__main__":
    main()
