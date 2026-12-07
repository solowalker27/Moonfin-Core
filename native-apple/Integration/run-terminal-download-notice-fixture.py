#!/usr/bin/env python3
"""Serve generated save, failure, and cancellation outcomes for signed notifications."""

from http.server import ThreadingHTTPServer
from pathlib import Path
from runpy import run_path
from threading import Event, Lock
from urllib.parse import parse_qs, urlsplit

ROOT = Path(__file__).resolve().parents[1]
SHARED = run_path(ROOT / "Integration/run-native-track-fixture.py")
OUTCOMES = ("notice-saved", "notice-failed", "notice-canceled")
ITEMS = {
    name: {"Id": name, "Name": name.replace("-", " ").title(), "Type": "Movie", "RunTimeTicks": 240_000_000}
    for name in OUTCOMES
}


class NoticeFixture(SHARED["Fixture"]):
    def do_GET(self):
        route = urlsplit(self.path)
        query = parse_qs(route.query)
        if route.path == "/System/Info/Public":
            return self.data({"ServerName": "Terminal Notice Fixture", "ProductName": "Jellyfin Server"})
        if route.path == "/fixture/outcomes":
            with self.server.lock:
                return self.data({"requests": self.server.requests[:]})
        if not self.authorized():
            return self.reply(401)
        if route.path == "/Users/viewer/Items" and (search := query.get("SearchTerm")):
            matches = [item for item in ITEMS.values() if search[0].lower() in item["Name"].lower()]
            return self.data({"Items": matches, "TotalRecordCount": len(matches)})
        if route.path.startswith("/Users/viewer/Items/") and (item := ITEMS.get(route.path.split("/")[-1])):
            return self.data({**item, "MediaSources": [{"Id": item["Id"], "Size": len(self.server.movie), "Container": "mp4"}]})
        if route.path.startswith("/Items/") and route.path.endswith("/Download"):
            identifier = route.path.split("/")[2]
            if identifier in OUTCOMES:
                with self.server.lock:
                    self.server.requests.append(identifier)
                if identifier == "notice-failed":
                    return self.reply(503)
                if identifier == "notice-saved":
                    return self.serve_movie()
                self.send_response(200)
                self.send_header("Content-Type", "video/mp4")
                self.send_header("Content-Length", str(len(self.server.movie)))
                self.end_headers()
                try:
                    self.wfile.write(self.server.movie[:32_768])
                    self.wfile.flush()
                except (BrokenPipeError, ConnectionResetError):
                    return
                # This request must still be in flight when the user cancels it.
                self.server.hold.wait(timeout=85)
                return
        return super().do_GET()


def main():
    with ThreadingHTTPServer(("127.0.0.1", 0), NoticeFixture) as server:
        server.movie = (ROOT / "Resources/Demo.mp4").read_bytes()
        server.premiere_media = server.premiere_tracks = False
        server.lock, server.hold = Lock(), Event()
        server.requests = []
        print(f"MOONFIN_TERMINAL_NOTICE_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
