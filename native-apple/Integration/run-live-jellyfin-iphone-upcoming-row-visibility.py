#!/usr/bin/env python3
"""Verify iPhone Upcoming Releases Home row settings on installed Moonbase."""

import argparse
from datetime import date, timedelta
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import runpy
import secrets
import subprocess
from threading import Lock, Thread
from urllib.parse import parse_qs, urlsplit

NATIVE = Path(__file__).resolve().parents[1]
IMPORT = runpy.run_path(str(NATIVE / 'Integration/run-live-jellyfin-iphone-calendar-filter-import.py'))
RAW, RESOLVED = IMPORT['SETTINGS'], IMPORT['RESOLVED']
LABEL = 'org.moonfin.fixture=iphone-upcoming-row-visibility'
RADARR, SONARR = 'enableRadarrCalendar', 'enableSonarrCalendar'
MERGE = 'mergeRadarrSonarrCalendars'
MOVIES, SHOWS = 'radarr_calendar', 'sonarr_calendar'
LAYOUT = [
    {'type': 'genres', 'enabled': True, 'order': 2},
    {'type': MOVIES, 'enabled': True, 'order': 7},
    {'type': 'unknown_future_row', 'enabled': False, 'order': 8},
    {'type': SHOWS, 'enabled': False, 'order': 13},
    {'type': 'studios', 'enabled': True, 'order': 23},
]
save = IMPORT['save']


def probe(owner, peer, stock):
    save(owner, 'global', {RADARR: True, SONARR: False, MERGE: True})
    save(owner, 'mobile', {'calendarShowEpisodes': True, 'calendarShowMovies': True, 'calendarShowBadges': True})
    save(owner, 'tv', {RADARR: False, SONARR: True, MERGE: False})
    save(peer, 'mobile', {RADARR: True, SONARR: True, MERGE: True, 'homeSections': LAYOUT})
    peer.request(RESOLVED)
    independent_start = owner.request(RAW)
    peer_before = peer.request(RAW)
    effective = owner.request(RESOLVED)
    assert RADARR not in independent_start['mobile'] and SONARR not in independent_start['mobile']
    assert RADARR in effective and SONARR in effective and effective[RADARR] is True and effective[SONARR] is False

    scalar_delta = {RADARR: False, SONARR: True}
    save(owner, 'mobile', scalar_delta)
    independent_after = owner.request(RAW)
    effective = owner.request(RESOLVED)
    assert independent_after['mobile'] == independent_start['mobile'] | scalar_delta
    assert effective[RADARR] is False and effective[SONARR] is True and effective[MERGE] is True

    submitted = [row | {'unrecognizedFixtureField': True} if row['type'] == 'genres' else row for row in LAYOUT]
    save(owner, 'global', {'homeSections': submitted})
    inherited = owner.request(RAW)
    resolved = owner.request(RESOLVED)
    assert 'homeSections' not in inherited['mobile'], sorted(inherited['mobile'])
    assert inherited['global']['homeSections'] == LAYOUT, json.dumps(inherited['global']['homeSections'], sort_keys=True)
    assert resolved['homeSections'] == LAYOUT and resolved[RADARR] is False and resolved[SONARR] is True

    save(owner, 'mobile', {'homeSections': LAYOUT, RADARR: True, SONARR: False})
    layout_before = owner.request(RAW)
    assert owner.request(RESOLVED)['homeSections'] == layout_before['mobile']['homeSections'] == LAYOUT
    new_sections = [row | {'enabled': True} if row['type'] == SHOWS else row for row in LAYOUT]
    layout_delta = {'homeSections': new_sections, SONARR: True}
    save(owner, 'mobile', layout_delta)
    layout_after = owner.request(RAW)
    resolved = owner.request(RESOLVED)
    assert layout_after['mobile'] == layout_before['mobile'] | layout_delta
    assert resolved['homeSections'] == new_sections and resolved[SONARR] is True and resolved[RADARR] is True
    assert resolved[MERGE] is True
    assert all(layout_after.get(profile) == layout_before.get(profile) for profile in ('global', 'desktop', 'tv'))
    assert peer.request(RAW) == peer_before
    return dict(stock=stock, inheritedScalarValues={RADARR: True, SONARR: False}, scalarDelta=scalar_delta,
                inheritedLayoutKeepsIndependentScalarValues=True,
                layoutPatch=layout_delta, pluginOmitsUnrecognizedRowAttributes=True,
                unrelatedMobilePreserved=True, mergeUnchanged=True,
                globalAndTVPreserved=True, peerUnchanged=True)


UNIT = ('MoonfinNativeTests/ReleaseCalendarAppearanceTests/'
        'testUpcomingHomeRowsFollowOwnedLayoutAndKeepSparseViewerPreferences')
UI = ('MoonfinNativeUITests/ReleaseCalendarPreferencesUITests/'
      'testSignedIPhoneTransfersUpcomingHomeRowsWithoutChangingCalendarOrInheritedLayout')
CONTROL = '/fixture/upcoming-home-rows/'
SCALAR = {RADARR: True, SONARR: False, MERGE: True}
INHERITED = [row | {'enabled': row['type'] == SHOWS} if row['type'] in (MOVIES, SHOWS) else row
             for row in LAYOUT]
EXPECTED = {RADARR: True, 'homeSections': [row | {'enabled': True} if row['type'] == MOVIES else row
                                          for row in INHERITED]}
VIEW = runpy.run_path(str(NATIVE / 'Integration/run-live-jellyfin-iphone-calendar-view-preferences.py'))


class RowsRelay(VIEW['ViewRelay']):
    def exchange(self):
        route = urlsplit(self.path)
        path = route.path
        if path.startswith(CONTROL):
            if self.headers.get('X-Moonfin-Fixture-Key') != self.server.fixture_key:
                return self.reply(404)
            action = path.removeprefix(CONTROL)
            if self.command == 'POST' and action == 'inherited-layout':
                if self.server.mode != 'scalars':
                    return self.reply(409)
                save(self.server.owner, 'global', {'homeSections': INHERITED})
                self.server.mode = 'inherited'
            elif self.command == 'POST' and action == 'owned-layout':
                if self.server.mode != 'inherited':
                    return self.reply(409)
                save(self.server.owner, 'mobile', {'homeSections': INHERITED, RADARR: False, SONARR: True})
                self.server.before_submit = self.server.owner.request(RAW)
                self.server.mode = 'owned'
            elif self.command != 'GET' or action != 'state':
                return self.reply(404)
            return self.reply(200, json.dumps(self.server.state()).encode())
        if self.command == 'GET' and path in (IMPORT['RADARR'], IMPORT['SONARR']):
            if self.viewer() != self.server.stock['viewer']:
                with self.server.lock:
                    self.server.receipt['wrongViewer'] += 1
                return self.reply(403)
            args = {key.lower(): values[0] for key, values in parse_qs(route.query).items()}
            date_start = date.fromisoformat(args['start'])
            today = date.today()
            library = self.server.stock['libraries']
            if path == IMPORT['RADARR']:
                entries = [dict(id=871, tmdbId=871, title='Fixture Upcoming Film',
                                digitalRelease=today.isoformat(), moonfinLibraryIds=[library['films']])]
                source = 'radarr'
            else:
                entries = [dict(id=872, series={'title': 'Fixture Upcoming Series', 'tvdbId': 1872},
                                seasonNumber=2, episodeNumber=1, airDate=today.isoformat(),
                                moonfinLibraryIds=[library['shows']])]
                source = 'sonarr'
            with self.server.lock:
                destination = 'home' if date_start >= today - timedelta(days=1) else 'calendar'
                self.server.receipt['feedReads'].append([self.server.mode, destination, source])
            return self.reply(200, json.dumps(entries).encode())
        return super().exchange()

    do_GET = exchange
    do_POST = exchange
    do_DELETE = exchange

    def request_rejection(self, path, query, body):
        if self.command == 'POST' and path == RAW + '/Profile/mobile':
            with self.server.lock:
                receipt = self.server.receipt
                receipt['attempts'] += 1
                if self.viewer() != self.server.stock['viewer']:
                    receipt['wrongViewer'] += 1
                    return 403
                payload = {'profile': EXPECTED, 'clientId': 'moonfin-native-apple'}
                if self.server.mode != 'owned' or query or json.loads(body or b'null') != payload or receipt['attempts'] != 1:
                    receipt['unexpectedWrites'] += 1
                    return 422
            return None
        return super().request_rejection(path, query, body)


def signed_run(args, origin, owner, peer, password, stock):
    save(owner, 'global', SCALAR)
    save(owner, 'mobile', {'calendarShowEpisodes': True, 'calendarShowMovies': True, 'calendarShowBadges': True})
    save(owner, 'tv', {RADARR: False, SONARR: True, MERGE: False, 'radarrCalendarShowDate': True})
    save(peer, 'mobile', {RADARR: True, SONARR: False, MERGE: False, 'homeSections': LAYOUT})
    peer.request(RESOLVED)
    peer_before = peer.request(RAW)
    with ThreadingHTTPServer(('127.0.0.1', 0), RowsRelay) as relay:
        relay.upstream, relay.owner, relay.stock = urlsplit(origin), owner, stock
        relay.viewer_id = stock['viewer']
        relay.tokens, relay.identities, relay.lock = set(), {}, Lock()
        relay.fixture_key = secrets.token_urlsafe(24)
        relay.mode, relay.before_submit = 'scalars', owner.request(RAW)
        relay.receipt = dict(attempts=0, accepted=0, wrongViewer=0, unexpectedWrites=0, appWrites=0, mediaRequests=0,
                             lostAcknowledgement=False, readsAfterLoss=[], feedReads=[])
        relay.receipt.update(ownerProgress=False)

        def state():
            saved = owner.request(RAW)
            resolved = owner.request(RESOLVED)
            before = relay.before_submit
            peer_saved = peer.request(RAW)
            with relay.lock:
                receipt = dict(relay.receipt)
                receipt['readsAfterLoss'] = list(receipt['readsAfterLoss'])
                receipt['feedReads'] = list(receipt['feedReads'])
            expected = before['mobile'] | (EXPECTED if receipt['accepted'] else {})
            return receipt | dict(unrelatedPreserved=saved['mobile'] == expected,
                                  globalAndTVPreserved=all(saved.get(profile) == before.get(profile)
                                                           for profile in ('global', 'desktop', 'tv'))
                                                       and resolved.get(MERGE) is True,
                                  peerUnchanged=peer_saved == peer_before,
                                  exactMobileValues=all(saved['mobile'].get(key) == value for key, value in EXPECTED.items()),
                                  exactResolvedValues=all(resolved.get(key) == value for key, value in EXPECTED.items()))

        relay.state = state
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        env = dict(os.environ, TEST_RUNNER_MOONFIN_UPCOMING_ROWS_URL=f'http://127.0.0.1:{relay.server_port}',
                   TEST_RUNNER_MOONFIN_UPCOMING_ROWS_USER=IMPORT['VIEWER'],
                   TEST_RUNNER_MOONFIN_UPCOMING_ROWS_PASSWORD=password,
                   TEST_RUNNER_MOONFIN_UPCOMING_ROWS_KEY=relay.fixture_key)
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
        assert all(final[key] for key in ('unrelatedPreserved', 'globalAndTVPreserved', 'peerUnchanged',
                                         'exactMobileValues', 'exactResolvedValues'))
        assert RAW in final['readsAfterLoss'] and RESOLVED in final['readsAfterLoss']
        reads = {tuple(entry) for entry in final['feedReads']}
        assert {('scalars', 'home', 'radarr'), ('scalars', 'calendar', 'radarr'), ('scalars', 'calendar', 'sonarr'),
                ('inherited', 'home', 'sonarr')}.issubset(reads)
        assert ('scalars', 'home', 'sonarr') not in reads


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('plugin_archive', type=Path)
    parser.add_argument('device', nargs='?')
    parser.add_argument('--derived-data', type=Path)
    parser.add_argument('--result-bundle', type=Path)
    parser.add_argument('--ui-only', action='store_true', help='Retain an unchanged, already verified hosted projection.')
    parser.add_argument('--receipt', type=Path, required=True)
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
