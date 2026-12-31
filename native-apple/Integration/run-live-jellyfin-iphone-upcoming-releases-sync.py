#!/usr/bin/env python3
"""Verify the nine Mobile Upcoming Releases settings on installed Moonbase."""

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
PRESENTATION = runpy.run_path(str(NATIVE / 'Integration/run-live-jellyfin-iphone-calendar-presentation-sync.py'))
IMPORT = PRESENTATION['IMPORT']
RAW, RESOLVED, MOBILE = (PRESENTATION[key] for key in ('RAW', 'RESOLVED', 'MOBILE'))
CONTROL = '/fixture/upcoming-releases-sync/'
LABEL = 'org.moonfin.fixture=iphone-upcoming-releases-sync'
GLOBAL = {'radarrCalendarShowCinema': False, 'radarrCalendarShowDigital': True, 'radarrCalendarShowDate': False,
          'radarrCalendarHideDownloaded': False, 'sonarrCalendarShowEpisodeInfo': False}
MOBILE_RELEASES = {'radarrCalendarShowPhysical': False, 'sonarrCalendarHideDownloaded': True, 'calendarRowSeeAll': False}
EXPECTED = {'radarrCalendarShowCinema': True}
CHANGED_REMOTE = {'mediaBarItemCount': 9}
save = IMPORT['save']


def initial_profiles(owner, peer, stock):
    ids = stock['libraries']
    save(owner, 'global', GLOBAL | {'calendarShowEpisodes': True, 'calendarShowMovies': True,
                                   'radarrCalendarShowPhysical': True, 'calendarRowSeeAll': True})
    save(owner, 'mobile', MOBILE_RELEASES | {'calendarShowBadges': False, 'calendarShowSpecials': False,
                                            'calendarLibraryIds': [ids['shows'], ids['films']], 'mediaBarItemCount': 6})
    save(owner, 'tv', {'radarrCalendarShowCinema': True, 'sonarrCalendarShowDate': True, 'calendarRowSeeAll': True})
    save(peer, 'mobile', {'radarrCalendarShowCinema': True, 'calendarRowSeeAll': True,
                          'calendarLibraryIds': [ids['private']]})


def probe(owner, peer, stock):
    initial_profiles(owner, peer, stock)
    before = owner.request(RAW)
    effective = owner.request(RESOLVED)
    inherited = GLOBAL | MOBILE_RELEASES
    assert {key: effective[key] for key in inherited} == inherited
    assert 'sonarrCalendarShowDate' not in before['global'] and 'sonarrCalendarShowDate' not in before['mobile']
    peer_before = peer.request(RAW)
    probe_patch = EXPECTED | {'sonarrCalendarShowDate': False}
    save(owner, 'mobile', probe_patch)
    after = owner.request(RAW)
    final = owner.request(RESOLVED)
    merged = inherited | probe_patch
    assert len(merged) == 9
    assert {key: final[key] for key in merged} == merged
    assert after['mobile'] == before['mobile'] | probe_patch
    assert all(after.get(profile) == before.get(profile) for profile in ('global', 'desktop', 'tv'))
    assert peer.request(RAW) == peer_before
    return dict(stock=stock, ownedInitial=inherited, resolvedAllNine=merged, exactProbePatch=probe_patch,
                preservedOmission=True, unrelatedMobilePreserved=True, globalAndTVPreserved=True, peerUnchanged=True)


UNIT = ('MoonfinNativeTests/ReleaseCalendarAppearanceTests/'
        'testMobileUpcomingReleasesTransferIsSparseAndKeepsOtherOptions')
UI = ('MoonfinNativeUITests/ReleaseCalendarPreferencesUITests/'
      'testSignedIPhoneTransfersUpcomingReleaseSettingsAcrossHomeAndCalendar')


class UpcomingRelay(PRESENTATION['PresentationRelay']):
    def exchange(self):
        path = urlsplit(self.path).path
        if path.startswith(CONTROL):
            if self.headers.get('X-Moonfin-Fixture-Key') != self.server.fixture_key:
                return self.reply(404)
            phase = path.removeprefix(CONTROL)
            if self.command == 'POST' and phase == 'revise':
                save(self.server.owner, 'mobile', CHANGED_REMOTE)
                with self.server.lock:
                    self.server.receipt['revised'] = True
            elif self.command != 'GET' or phase != 'state':
                return self.reply(404)
            return self.reply(200, json.dumps(self.server.state()).encode())
        if self.command == 'GET' and path == IMPORT['RADARR']:
            if not self.is_viewer(f'/Users/{self.server.viewer_id}/Items'):
                with self.server.lock:
                    self.server.receipt['wrongViewer'] += 1
                return self.reply(403)
            day = date.today().isoformat()
            films = self.server.stock['libraries']['films']
            entries = [dict(id=id, title=name, tmdbId=id, moonfinLibraryIds=[films], **{field: day})
                       for id, name, field in ((801, 'Fixture Cinema Release', 'inCinemas'),
                                               (802, 'Fixture Digital Release', 'digitalRelease'),
                                               (803, 'Fixture Physical Release', 'physicalRelease'))]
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
    with ThreadingHTTPServer(('127.0.0.1', 0), UpcomingRelay) as relay:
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
            expected = initial['mobile'] | (CHANGED_REMOTE if receipt['revised'] else {})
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
        env = dict(os.environ, TEST_RUNNER_MOONFIN_UPCOMING_RELEASES_SYNC_URL=f'http://127.0.0.1:{relay.server_port}',
                   TEST_RUNNER_MOONFIN_UPCOMING_RELEASES_SYNC_USER=IMPORT['VIEWER'],
                   TEST_RUNNER_MOONFIN_UPCOMING_RELEASES_SYNC_PASSWORD=password,
                   TEST_RUNNER_MOONFIN_UPCOMING_RELEASES_SYNC_KEY=relay.fixture_key)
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
        assert final['attempts'] == final['accepted'] == 1 and final['lostAcknowledgement'] and final['revised']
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
