#!/usr/bin/env python3
"""Verify Mobile Calendar view settings with installed Moonbase and two ordinary Jellyfin viewers."""

import argparse
from datetime import date, timedelta
from http.server import ThreadingHTTPServer
import json
import os
import plistlib
from pathlib import Path
import re
import runpy
import secrets
import subprocess
from threading import Event, Lock, Thread
from urllib.parse import parse_qs, urlsplit

NATIVE = Path(__file__).resolve().parents[1]
IMPORT = runpy.run_path(str(NATIVE / 'Integration/run-live-jellyfin-iphone-calendar-filter-import.py'))
RAW, RESOLVED = IMPORT['SETTINGS'], IMPORT['RESOLVED']
MOBILE = RAW + '/Profile/mobile'
CONTROL = '/fixture/calendar-views/'
LABEL = 'org.moonfin.fixture=iphone-calendar-view-preferences'
GLOBAL = {'calendarStyle': 'agenda', 'calendarScope': 'myShows'}
MOBILE_VIEW = {'calendarStyle': 'countdown', 'calendarSpoilerSafe': False}
EXPECTED = {'calendarSpoilerSafe': True, 'calendarIncludeUnmonitored': True}
LEGACY = {'calendarDisplay': 'countdown', 'calendarScope': 'myShows',
          'calendarSpoilerSafe': True, 'calendarIncludeUnmonitored': True}
save = IMPORT['save']


def initial_profiles(owner, peer, stock):
    ids = stock['libraries']
    save(owner, 'global', GLOBAL | {'calendarWeekStart': 'monday', 'calendarShowEpisodes': True})
    save(owner, 'mobile', MOBILE_VIEW | {'calendarShowBadges': True, 'calendarLibraryIds': [ids['shows'], ids['films']],
                                         'mediaBarItemCount': 6})
    save(owner, 'tv', {'calendarStyle': 'agenda', 'calendarScope': 'everything', 'calendarSpoilerSafe': False})
    save(peer, 'mobile', {'calendarStyle': 'agenda', 'calendarScope': 'everything',
                          'calendarSpoilerSafe': False, 'calendarIncludeUnmonitored': False, 'mediaBarItemCount': 8})


def probe(owner, peer, stock):
    initial_profiles(owner, peer, stock)
    before = owner.request(RAW)
    effective = owner.request(RESOLVED)
    inherited = GLOBAL | MOBILE_VIEW
    assert {key: effective[key] for key in inherited} == inherited
    assert 'calendarIncludeUnmonitored' not in before['global'] and 'calendarIncludeUnmonitored' not in before['mobile']
    peer_before = peer.request(RAW)
    save(owner, 'mobile', EXPECTED)
    after = owner.request(RAW)
    final = owner.request(RESOLVED)
    merged = inherited | EXPECTED
    assert len(merged) == 4 and {key: final[key] for key in merged} == merged
    assert after['mobile'] == before['mobile'] | EXPECTED
    assert all(after.get(profile) == before.get(profile) for profile in ('global', 'desktop', 'tv'))
    assert peer.request(RAW) == peer_before
    return dict(stock=stock, ownedInitial=inherited, resolvedAllFour=merged, exactPatch=EXPECTED,
                preservedOmission=True, unrelatedMobilePreserved=True, globalAndTVPreserved=True, peerUnchanged=True)


UNIT = ('MoonfinNativeTests/ReleaseCalendarAppearanceTests/'
        'testCalendarViewSettingsKeepLegacyLocalAndMonthGridOffTheWire')
UI = ('MoonfinNativeUITests/ReleaseCalendarPreferencesUITests/'
      'testSignedIPhoneCalendarViewsMigrateOnlyByChoiceAndTransferForTheExactViewer')
SERIES = ('calendar-fixture-followed', 'calendar-fixture-unfollowed', 'calendar-fixture-unmonitored')


class ViewRelay(IMPORT['LIBRARY']['LibraryRelay']):
    def viewer(self):
        token = re.search(r'\bToken="([^"]+)"', self.headers.get('Authorization', ''))
        return self.server.identities.get(token[1]) if token else None

    def exchange(self):
        route = urlsplit(self.path)
        path = route.path
        query = {key.lower(): values[0] for key, values in parse_qs(route.query).items()}
        if path == CONTROL + 'state':
            if self.command != 'GET' or self.headers.get('X-Moonfin-Fixture-Key') != self.server.fixture_key:
                return self.reply(404)
            return self.reply(200, json.dumps(self.server.state()).encode())
        if self.command == 'GET' and path in (IMPORT['SONARR'], IMPORT['RADARR']):
            viewer = self.viewer()
            if viewer is None:
                return self.reply(403)
            unmonitored = query.get('unmonitored') == 'true'
            today = date.today()
            home = query.get('start', '') >= (today - timedelta(days=1)).isoformat()
            primary = viewer == self.server.stock['viewer']
            library = self.server.stock['libraries']['shows' if primary else 'other']
            with self.server.lock:
                if primary and unmonitored:
                    key = 'ownerHomeUnmonitored' if home else 'ownerCalendarUnmonitored'
                    self.server.receipt[key] = True
                if not primary and not home and not unmonitored:
                    self.server.receipt['peerCalendarMonitored'] = True
            def episode(number, name, series, subtitle, overview=None):
                return dict(id=number, series={'title': name, 'tvdbId': number + 1000}, title=subtitle,
                            seasonNumber=2, episodeNumber=2, airDate=today.isoformat(),
                            moonfinItemId=series, moonfinLibraryIds=[library], overview=overview)
            episodes = [episode(901, 'Fixture Followed Series', SERIES[0], 'Fixture episode plot twist', 'Private authored overview'),
                        episode(902, 'Fixture Unfollowed Series', SERIES[1], 'Unrelated authored episode')]
            if unmonitored:
                episodes.append(episode(903, 'Fixture Unmonitored Series', SERIES[2], 'Unmonitored authored episode'))
            return self.reply(200, json.dumps(episodes if path == IMPORT['SONARR'] else []).encode())
        if self.command == 'GET' and query.get('fields') == 'RecursiveItemCount' and 'ids' in query:
            viewer = self.viewer()
            ids = set(query['ids'].split(','))
            if ids.intersection(SERIES):
                if viewer is None or path != f'/Users/{viewer}/Items' or not ids.issubset(SERIES):
                    with self.server.lock:
                        self.server.receipt['wrongViewer'] += 1
                    return self.reply(403)
                primary = viewer == self.server.stock['viewer']
                with self.server.lock:
                    if primary:
                        self.server.receipt['ownerProgress'] = True
                items = [dict(Id=id, RecursiveItemCount=8,
                              UserData={'UnplayedItemCount': 3 if primary and id == SERIES[0] else 8}) for id in sorted(ids)]
                return self.reply(200, json.dumps({'Items': items}).encode())
        return super().exchange()

    do_GET = exchange
    do_POST = exchange
    do_DELETE = exchange

    def catalog_rejection(self, path, query):
        return None

    def request_rejection(self, path, query, body):
        if path.startswith(('/Sessions/Playing', '/Videos/', '/Audio/')) or path.endswith('/PlaybackInfo'):
            with self.server.lock:
                self.server.receipt['mediaRequests'] += 1
            return 403
        if self.command == 'POST' and path == MOBILE:
            with self.server.lock:
                receipt = self.server.receipt
                receipt['attempts'] += 1
                if self.viewer() != self.server.stock['viewer']:
                    receipt['wrongViewer'] += 1
                    return 403
                payload = {'profile': EXPECTED, 'clientId': 'moonfin-native-apple'}
                if query or json.loads(body or b'null') != payload or receipt['attempts'] != 1:
                    receipt['unexpectedWrites'] += 1
                    return 422
            before = self.server.peer_settings()
            with self.server.lock:
                self.server.peer_before_publish = before
            return None
        if self.command not in {'GET', 'HEAD'} and path not in {
            '/Users/AuthenticateByName', '/Sessions/Capabilities', '/Sessions/Capabilities/Full',
        }:
            with self.server.lock:
                self.server.receipt['appWrites'] += 1
            return 403
        if path.startswith('/Moonfin/Settings'):
            if self.viewer() is None:
                with self.server.lock:
                    self.server.receipt['wrongViewer'] += 1
                return 403
            if path == RAW + '/Stream':
                return 404
        return None

    def reply(self, status, body=b'', content_type='application/json', headers=None):
        path = urlsplit(self.path).path
        if status == 200 and path == '/Users/AuthenticateByName' and self.command == 'POST':
            payload = json.loads(body)
            viewer = payload['User']['Id']
            if viewer in (self.server.stock['viewer'], self.server.stock['peer']):
                assert not payload['User']['Policy']['IsAdministrator']
                with self.server.lock:
                    self.server.identities[payload['AccessToken']] = viewer
        if status == 200 and path == IMPORT['PING'] and self.viewer() is not None:
            payload = json.loads(body)
            assert payload['installed'] and payload['settingsSyncEnabled']
            payload.update(calendarAvailable=True, calendarReminders=False, seerrEnabled=False,
                           calendarDaysBack=14, calendarDaysAhead=90)
            body = json.dumps(payload).encode()
        if status == 200 and path == MOBILE and self.command == 'POST':
            with self.server.lock:
                self.server.receipt['accepted'] += 1
                self.server.receipt['lostAcknowledgement'] = True
            return super().reply(503)
        if status == 200 and path in (RAW, RESOLVED) and self.command == 'GET':
            with self.server.lock:
                if self.server.receipt['lostAcknowledgement'] and self.viewer() == self.server.stock['viewer']:
                    self.server.receipt['readsAfterLoss'].append(path)
        return super().reply(status, body, content_type, headers)


def install_legacy_settings(args):
    app = args.derived_data / 'Build/Products/Debug-iphonesimulator/MoonfinNative.app'
    descriptor = plistlib.loads((app / 'Info.plist').read_bytes())
    bundle = descriptor['CFBundleIdentifier']
    assert bundle == 'org.moonfin.native'
    subprocess.run(['xcrun', 'simctl', 'install', args.device, str(app)], check=True)
    data = Path(subprocess.check_output(['xcrun', 'simctl', 'get_app_container', args.device, bundle, 'data'],
                                        text=True).strip())
    assert args.device in str(data)
    path = data / 'Library/Preferences' / (bundle + '.plist')
    values = plistlib.loads(path.read_bytes()) if path.exists() else {}
    assert not values.get('releaseCalendarPreferencesByAccount')
    path.parent.mkdir(exist_ok=True, parents=True)
    path.write_bytes(plistlib.dumps(values | LEGACY, fmt=plistlib.FMT_BINARY))


def signed_run(args, origin, owner, peer, password, peer_password, stock):
    initial_profiles(owner, peer, stock)
    initial = owner.request(RAW)
    # The installed plugin initializes empty hidden-content metadata on its first resolved Mobile read.
    peer.request(RESOLVED)
    peer_initial = peer.request(RAW)
    with ThreadingHTTPServer(('127.0.0.1', 0), ViewRelay) as relay:
        relay.upstream = urlsplit(origin)
        relay.viewer_id, relay.stock = stock['viewer'], stock
        relay.tokens, relay.identities, relay.lock = set(), {}, Lock()
        relay.fixture_key, relay.released = secrets.token_urlsafe(24), Event()
        relay.peer_settings = lambda: peer.request(RAW)
        relay.peer_before_publish = None
        relay.receipt = dict(attempts=0, accepted=0, wrongViewer=0, unexpectedWrites=0, appWrites=0, mediaRequests=0,
                             lostAcknowledgement=False, readsAfterLoss=[], ownerHomeUnmonitored=False,
                             ownerCalendarUnmonitored=False, peerCalendarMonitored=False, ownerProgress=False)

        def state():
            saved = owner.request(RAW)
            resolved = owner.request(RESOLVED)
            peer_saved = relay.peer_settings()
            with relay.lock:
                receipt = dict(relay.receipt)
                receipt['readsAfterLoss'] = list(receipt['readsAfterLoss'])
                peer_before_publish = relay.peer_before_publish
            profiles = ('global', 'mobile', 'desktop', 'tv')
            expected = initial['mobile'] | (EXPECTED if receipt['accepted'] else {})
            return receipt | dict(unrelatedPreserved=saved['mobile'] == expected,
                                  globalAndTVPreserved=all(saved.get(profile) == initial.get(profile)
                                                           for profile in ('global', 'desktop', 'tv')),
                                  peerProfilesUnchanged=all(peer_saved.get(profile) == peer_initial.get(profile)
                                                            for profile in profiles),
                                  peerChangedFieldsDuringVisit=sorted(key for key in peer_initial.keys() | peer_saved.keys()
                                                                      if peer_initial.get(key) != peer_saved.get(key)),
                                  peerUnchangedAfterOwnerWrite=peer_before_publish is not None
                                                               and peer_saved == peer_before_publish,
                                  exactMobileValues=all(saved['mobile'].get(key) == value for key, value in EXPECTED.items()),
                                  exactResolvedValues=all(resolved.get(key) == value for key, value in EXPECTED.items()))

        relay.state = state
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        env = dict(os.environ, TEST_RUNNER_MOONFIN_CALENDAR_VIEWS_URL=f'http://127.0.0.1:{relay.server_port}',
                   TEST_RUNNER_MOONFIN_CALENDAR_VIEWS_USER=IMPORT['VIEWER'],
                   TEST_RUNNER_MOONFIN_CALENDAR_VIEWS_PASSWORD=password,
                   TEST_RUNNER_MOONFIN_CALENDAR_VIEWS_PEER=IMPORT['PEER'],
                   TEST_RUNNER_MOONFIN_CALENDAR_VIEWS_PEER_PASSWORD=peer_password,
                   TEST_RUNNER_MOONFIN_CALENDAR_VIEWS_KEY=relay.fixture_key)
        selectors = [UI] if args.ui_only else [UNIT, UI]
        common = ['-project', str(NATIVE / 'MoonfinNative.xcodeproj'), '-scheme', 'MoonfinNative',
                  '-destination', 'id=' + args.device, '-derivedDataPath', str(args.derived_data), '-jobs', '3',
                  '-parallel-testing-enabled', 'NO', 'CODE_SIGN_IDENTITY=-', 'COMPILER_INDEX_STORE_ENABLE=NO']
        try:
            subprocess.run(['xcodebuild', 'build-for-testing', *common], check=True, env=env)
            install_legacy_settings(args)
            subprocess.run(['xcodebuild', 'test-without-building', *common,
                            *['-only-testing:' + test for test in selectors], '-resultBundlePath', str(args.result_bundle)],
                           check=True, env=env)
        finally:
            relay.shutdown()
            thread.join()
            final = state()
            args.receipt.write_text(json.dumps({'stock': stock, 'legacySeed': LEGACY, **final}, indent=2) + '\n')
        result = json.loads(subprocess.check_output(['xcrun', 'xcresulttool', 'get', 'test-results', 'summary',
                                                    '--path', str(args.result_bundle)]))
        assert (result['passedTests'], result['failedTests'], result['skippedTests']) == (len(selectors), 0, 0)
        assert final['attempts'] == final['accepted'] == 1 and final['lostAcknowledgement']
        assert final['wrongViewer'] == final['unexpectedWrites'] == final['appWrites'] == final['mediaRequests'] == 0
        assert all(final[key] for key in ('unrelatedPreserved', 'globalAndTVPreserved', 'peerProfilesUnchanged',
                                         'peerUnchangedAfterOwnerWrite',
                                         'exactMobileValues', 'exactResolvedValues', 'ownerProgress',
                                         'ownerHomeUnmonitored', 'ownerCalendarUnmonitored', 'peerCalendarMonitored'))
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
        owner, peer, password, peer_password, stock = IMPORT['setup'](origin)
        if args.device:
            signed_run(args, origin, owner, peer, password, peer_password, stock)
        else:
            args.receipt.write_text(json.dumps(probe(owner, peer, stock), indent=2) + '\n')


if __name__ == '__main__':
    main()
