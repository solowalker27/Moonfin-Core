#!/usr/bin/env python3
"""Serve isolated Jellyfin Schedules Direct country and lineup reads."""

from http.server import ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit
import runpy


TUNERS = runpy.run_path(str(Path(__file__).with_name("run-admin-livetv-tuner-fixture.py")))
CONFIG = "/System/Configuration/livetv"
PROVIDERS = "/LiveTv/ListingProviders"
COUNTRIES = PROVIDERS + "/SchedulesDirect/Countries"
LINEUPS = PROVIDERS + "/Lineups"


class SchedulesDirect(TUNERS["JellyfinTuners"]):
    guide_reads = 0
    country_reads = 0
    lineup_reads = []
    unexpected = []
    provider_posts = []
    providers = [
        {"Id": "xmltv-peer", "Type": "xmltv", "Path": "/srv/peer.xml"},
        {"Id": "sd-one+live", "Type": "SchedulesDirect", "Username": "fixture-account-sentinel",
         "Password": "fixture-password-sentinel", "ZipCode": "M5V 2T6", "Country": "CAN",
         "ListingsId": "CAN-OTA-existing"},
        {"Id": "sd-peer", "Type": "SchedulesDirect", "ZipCode": "90210", "Country": "USA", "ListingsId": "USA-peer"},
    ]

    def do_GET(self):
        target = urlsplit(self.path)
        if target.path.startswith("/schedules-fixture/"):
            with self.lock:
                action = target.path.rsplit("/", 1)[-1]
                if action == "state":
                    return self.reply({"guideReads": self.guide_reads, "countries": self.country_reads,
                                       "lineups": self.lineup_reads, "rejected": self.unexpected,
                                       "posts": self.provider_posts, "otherWrites": self.writes})
                if action == "revoke":
                    type(self).revoked = True
                    return self.reply({})
                return self.reply({}, 404)
        if target.path not in {CONFIG, COUNTRIES, LINEUPS}:
            return super().do_GET()
        with self.lock:
            if not self.is_admin() or self.revoked:
                self.unexpected.append("An unprivileged guide read reached its provider endpoint")
                return self.reply({}, 403)
            if target.path == CONFIG and not target.query:
                type(self).guide_reads += 1
                return self.reply({"ListingProviders": self.providers, "TunerHosts": self.hosts})
            if target.path == COUNTRIES and not target.query:
                type(self).country_reads += 1
                return self.reply({
                    "NorthAmerica": [{"shortName": "USA", "fullName": "United States"},
                                     {"shortName": "CAN", "fullName": "Canada"}],
                    "ZZZ": [{"shortName": "ZZZ", "fullName": "Hidden fixture country"}],
                    "Malformed region": {"shortName": "BAD", "fullName": "Malformed fixture country"},
                })
            query = parse_qs(target.query)
            if target.path == LINEUPS and query == {"Id": ["sd-one+live"], "Location": ["M5V 2T6"], "Country": ["CAN"]}:
                self.lineup_reads.append(query)
                return self.reply([{"Id": "CAN-OTA-existing", "Name": "Toronto Antenna"},
                                   {"Id": "CAN-CABLE-peer", "Name": "Toronto Cable"}])
            self.unexpected.append("Unexpected Schedules Direct query or provider")
            return self.reply({}, 400)

    def do_POST(self):
        target = urlsplit(self.path)
        if target.path == PROVIDERS or target.path.startswith(PROVIDERS + "/"):
            with self.lock:
                self.provider_posts.append(target.path)
                return self.reply({}, 400)
        return super().do_POST()


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), SchedulesDirect) as server:
        print(f"MOONFIN_ADMIN_SCHEDULES_DIRECT_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()
