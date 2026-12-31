#!/usr/bin/env python3
"""Verify the Mobile Upcoming Releases merge setting on installed Moonbase."""

import argparse
from datetime import date
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import runpy
import secrets
import subprocess
from threading import Event, Lock, Thread
from urllib.parse import urlsplit

NATIVE = Path(__file__).resolve().parents[1]
UPCOMING = runpy.run_path(str(NATIVE / 'Integration/run-live-jellyfin-iphone-upcoming-releases-sync.py'))
IMPORT = UPCOMING['IMPORT']
RAW, RESOLVED, MOBILE = (UPCOMING[key] for key in ('RAW', 'RESOLVED', 'MOBILE'))
CONTROL = '/fixture/upcoming-merge/'
LABEL = 'org.moonfin.fixture=iphone-upcoming-merge'
FIELD = 'mergeRadarrSonarrCalendars'
EXPECTED = {FIELD: False}
save = IMPORT['save']


def initial_profiles(owner, peer, stock):
    UPCOMING['initial_profiles'](owner, peer, stock)
    save(owner, 'global', {FIELD: True, 'radarrCalendarShowCinema': True})
    save(owner, 'tv', {FIELD: True})
    save(peer, 'mobile', {FIELD: True})


def probe(owner, peer, stock):
    initial_profiles(owner, peer, stock)
    before = owner.request(RAW)
    peer_before = peer.request(RAW)
    assert FIELD not in before['mobile'] and owner.request(RESOLVED)[FIELD] is True
    save(owner, 'mobile', EXPECTED)
    after = owner.request(RAW)
    assert after['mobile'] == before['mobile'] | EXPECTED
    assert owner.request(RESOLVED)[FIELD] is False
    save(owner, 'mobile', {FIELD: True})
    final = owner.request(RAW)
    assert final['mobile'] == before['mobile'] | {FIELD: True}
    assert owner.request(RESOLVED)[FIELD] is True
    assert all(final.get(profile) == before.get(profile) for profile in ('global', 'desktop', 'tv'))
    assert peer.request(RAW) == peer_before
    return dict(stock=stock, inheritedGlobalTrue=True, explicitMobile=[False, True], exactField=FIELD,
                unrelatedMobilePreserved=True, globalAndTVPreserved=True, peerUnchanged=True)


UNIT = ('MoonfinNativeTests/ReleaseCalendarAppearanceTests/'
        'testUpcomingMergeRequiresBothOwnerRowsAndKeepsTheExactBoolean')
UI = ('MoonfinNativeUITests/ReleaseCalendarPreferencesUITests/'
      'testSignedIPhoneUpcomingMergeRequiresBothRowsAndPublishesOnlyTheMergeFlag')


class MergeRelay(UPCOMING['UpcomingRelay']):
    def exchange(self):
        path = urlsplit(self.path).path
        if path == CONTROL + 'state':
            if self.command != 'GET' or self.headers.get('X-Moonfin-Fixture-Key') != self.server.fixture_key:
                return self.reply(404)
            return self.reply(200, json.dumps(self.server.state()).encode())
        if self.command == 'GET' and path in {IMPORT['RADARR'], IMPORT['SONARR']}:
            if not self.is_viewer(f'/Users/{self.server.viewer_id}/Items'):
                with self.server.lock:
                    self.server.receipt['wrongViewer'] += 1
                return self.reply(403)
            day = date.today().isoformat()
            ids = self.server.stock['libraries']
            if path == IMPORT['RADARR']:
                entries = [dict(id=811, title='Fixture Merge Film', tmdbId=811, digitalRelease=day,
                                moonfinLibraryIds=[ids['films']])]
            else:
                entries = [dict(id=812, title='Fixture Merge Episode', series={'title': 'Fixture Merge Series', 'tvdbId': 1812},
                                seasonNumber=2, episodeNumber=1, airDate=day, moonfinLibraryIds=[ids['shows']])]
            with self.server.lock:
                self.server.receipt['authoredCalendarReads'] += 1
            return self.reply(200, json.dumps(entries).encode())
        return super().exchange()

    do_GET = exchange
    do_POST = exchange
    do_DELETE = exchange

    def request_rejection(self, path, query, body):
        if self.command == 'POST' and path == MOBILE:
            with self.server.lock:
                receipt = self.server.receipt
                receipt['attempts'] += 1
                if not self.is_viewer(f'/Users/{self.server.viewer_id}/Items'):
                    receipt['wrongViewer'] += 1
                    return 403
                payload = {'profile': EXPECTED, 'clientId': 'moonfin-native-apple'}
                if query or json.loads(body or b'null') != payload or receipt['attempts'] != 1:
                    receipt['unexpectedWrites'] += 1
                    return 422
            return None
        return super().request_rejection(path, query, body)


def signed_run(args, origin, owner, peer, password, stock):
    initial_profiles(owner, peer, stock)
    initial = owner.request(RAW)
    peer_initial = peer.request(RAW)
    with ThreadingHTTPServer(('127.0.0.1', 0), MergeRelay) as relay:
        relay.upstream = urlsplit(origin)
        relay.owner, relay.viewer_id, relay.stock = owner, stock['viewer'], stock
        relay.tokens, relay.lock = set(), Lock()
        relay.fixture_key, relay.released = secrets.token_urlsafe(24), Event()
        relay.invalid_next_resolved = relay.arm_race = False
        relay.receipt = dict(appWrites=0, wrongViewer=0, unauthenticatedPings=0, raceCount=0,
                             authoredCalendarReads=0, capabilityReads=[], backgroundSettingsReads=[],
                             refusedScopePaths=[], reads=[], phases=[], mediaRequests=0, attempts=0, accepted=0,
                             unexpectedWrites=0, readsAfterLoss=[], revised=False, invalidRead=False,
                             lostAcknowledgement=False)

        def state():
            saved = owner.request(RAW)
            resolved = owner.request(RESOLVED)
            with relay.lock:
                receipt = dict(relay.receipt)
                receipt['readsAfterLoss'] = list(receipt['readsAfterLoss'])
            expected = initial['mobile']
            if receipt['accepted']:
                expected |= EXPECTED
            return receipt | dict(unrelatedPreserved=saved['mobile'] == expected,
                                  globalAndTVPreserved=all(saved.get(profile) == initial.get(profile)
                                                           for profile in ('global', 'desktop', 'tv')),
                                  peerUnchanged=peer.request(RAW) == peer_initial,
                                  exactMobileValues=all(saved['mobile'].get(key) == value for key, value in EXPECTED.items()),
                                  exactResolvedValues=all(resolved.get(key) == value for key, value in EXPECTED.items()))

        relay.state = state
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        env = dict(os.environ, TEST_RUNNER_MOONFIN_UPCOMING_MERGE_URL=f'http://127.0.0.1:{relay.server_port}',
                   TEST_RUNNER_MOONFIN_UPCOMING_MERGE_USER=IMPORT['VIEWER'],
                   TEST_RUNNER_MOONFIN_UPCOMING_MERGE_PASSWORD=password,
                   TEST_RUNNER_MOONFIN_UPCOMING_MERGE_KEY=relay.fixture_key)
        selectors = [UI] if args.ui_only else [UNIT, UI]
        try:
            subprocess.run(['xcodebuild', 'test', '-project', str(NATIVE / 'MoonfinNative.xcodeproj'),
                            '-scheme', 'MoonfinNative', '-destination', 'id=' + args.device,
                            '-derivedDataPath', str(args.derived_data), '-jobs', '3',
                            '-parallel-testing-enabled', 'NO', 'CODE_SIGN_IDENTITY=-', 'COMPILER_INDEX_STORE_ENABLE=NO',
                            *['-only-testing:' + test for test in selectors], '-resultBundlePath', str(args.result_bundle)],
                           check=True, env=env)
        finally:
            relay.shutdown()
            thread.join()
            final = state()
            args.receipt.write_text(json.dumps({'stock': stock, **final}, indent=2) + '\n')
        result = json.loads(subprocess.check_output(['xcrun', 'xcresulttool', 'get', 'test-results', 'summary',
                                                    '--path', str(args.result_bundle)]))
        assert (result['passedTests'], result['failedTests'], result['skippedTests']) == (len(selectors), 0, 0)
        assert final['attempts'] == final['accepted'] == 1 and final['lostAcknowledgement']
        assert final['wrongViewer'] == final['unexpectedWrites'] == final['appWrites'] == final['mediaRequests'] == 0
        assert final['authoredCalendarReads'] > 0
        assert all(final[key] for key in ('unrelatedPreserved', 'globalAndTVPreserved', 'peerUnchanged',
                                         'exactMobileValues', 'exactResolvedValues'))
        assert RAW in final['readsAfterLoss'] and RESOLVED in final['readsAfterLoss']


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('plugin_archive', type=Path)
    parser.add_argument('device', nargs='?')
    parser.add_argument('--derived-data', type=Path)
    parser.add_argument('--result-bundle', type=Path)
    parser.add_argument('--ui-only', action='store_true', help='Retain the already verified hosted projection.')
    parser.add_argument('--receipt', required=True, type=Path)
    args = parser.parse_args()
    if args.device and (args.derived_data is None or args.result_bundle is None or args.result_bundle.exists()):
        parser.error('The signed run needs a simulator, derived data and a fresh result bundle.')
    with IMPORT['stock_server'](args.plugin_archive, fixture_label=LABEL) as origin:
        owner, peer, password, _, stock = IMPORT['setup'](origin)
        if args.device:
            signed_run(args, origin, owner, peer, password, stock)
        else:
            args.receipt.write_text(json.dumps(probe(owner, peer, stock), indent=2) + '\n')


if __name__ == '__main__':
    main()
