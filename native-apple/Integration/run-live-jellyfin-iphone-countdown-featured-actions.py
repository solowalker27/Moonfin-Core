#!/usr/bin/env python3
"""Check exact iPhone Countdown Play and Request using stock Jellyfin and a companion contract."""

import argparse
from datetime import date, timedelta
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import runpy
import secrets
import subprocess
from tempfile import TemporaryDirectory
from threading import Event, Lock, Thread
from urllib.parse import parse_qs, urlsplit

NATIVE = Path(__file__).resolve().parents[1]
FEATURE = runpy.run_path(str(NATIVE / 'Integration/run-live-jellyfin-iphone-calendar-countdown-movie.py'))
STOCK = FEATURE['STOCK']
ROOT, SONARR, RADARR = (FEATURE[name] for name in ('ROOT', 'SONARR', 'RADARR'))
CONTROL = '/fixture/countdown-actions/'
TEST = ('MoonfinNativeUITests/ReleaseCalendarCountdownUITests/'
        'testFeaturedIPhoneCountdownPlaysReadyAndOpensOnlyAuthorizedSeerrRequests')
PHASES = {'future', 'ready', 'stale-episode', 'seerr-film', 'seerr-series', 'foreign', 'disabled'}


class ActionsRelay(STOCK['LIBRARY']['LibraryRelay']):
    def exchange(self):
        route = urlsplit(self.path)
        path = route.path
        server = self.server
        if path.startswith(CONTROL):
            if self.headers.get('X-Moonfin-Fixture-Key') != server.key:
                return self.reply(404)
            action = path.removeprefix(CONTROL)
            with server.lock:
                if self.command == 'POST' and action in PHASES:
                    server.phase = action
                elif self.command == 'POST' and action == 'hold':
                    server.arm = True
                elif self.command == 'POST' and action == 'release':
                    server.release.set()
                elif self.command != 'GET' or action != 'state':
                    return self.reply(404)
                data = json.dumps(server.receipt).encode()
            return self.reply(200, data)
        if path in {'/Moonfin/Ping', '/Moonfin/Seerr/Status', SONARR, RADARR} or path.startswith(ROOT + '/'):
            if not self.is_viewer(f'/Users/{server.viewer_id}/Items'):
                if path != '/Moonfin/Ping':
                    with server.lock:
                        server.receipt['unscoped'] += 1
                return self.reply(401)
            if self.command != 'GET':
                with server.lock:
                    server.receipt['writes'] += 1
                return self.reply(403)
            return self.companion(path, parse_qs(route.query))
        return super().exchange()

    do_GET = exchange
    do_POST = exchange
    do_DELETE = exchange

    def companion(self, path, query):
        server = self.server
        stock = server.stock
        with server.lock:
            phase = server.phase
        if path == '/Moonfin/Ping':
            payload = {'installed': True, 'settingsSyncEnabled': True, 'calendarAvailable': True,
                       'seerrEnabled': True, 'calendarReminders': False}
        elif path == '/Moonfin/Seerr/Status':
            payload = {'enabled': True, 'authenticated': True, 'seerrUserId': 31}
        elif path in {SONARR, RADARR}:
            if set(query) - {'unmonitored'} != {'start', 'end'}:
                return self.reply(400)
            future = (date.today() + timedelta(days=2)).isoformat()
            yesterday = (date.today() - timedelta(days=1)).isoformat()
            movies = {
                'future': dict(id=1701, title='Future Monitored Film', tmdbId=1701,
                               digitalRelease=future, moonfinItemId=stock['movie'], moonfinLibraryIds=[stock['movies']]),
                'ready': dict(id=1702, title='Ready Exact Film', tmdbId=stock['tmdb']['movie'],
                              digitalRelease=yesterday, moonfinItemId=stock['movie'], moonfinLibraryIds=[stock['movies']],
                              hasFile=True),
                'seerr-film': dict(id=1704, title='Unmonitored Request Film', tmdbId=1704, digitalRelease=future,
                                   monitored=False),
            }
            episodes = {
                'stale-episode': dict(id=1703, series={'title': 'Ready Episode Fixture', 'tmdbId': stock['tmdb']['series']},
                                      title='Stale Play Target', seasonNumber=2, episodeNumber=3, airDate=yesterday,
                                      moonfinItemId=stock['series'], moonfinEpisodeId=stock['episode'],
                                      moonfinLibraryIds=[stock['shows']]),
                'seerr-series': dict(id=1705, series={'title': 'Unmonitored Request Series', 'tmdbId': 2705},
                                     seasonNumber=2, episodeNumber=5, airDate=future, monitored=False),
                'foreign': dict(id=1706, series={'title': 'Foreign Request Series', 'tmdbId': 2706},
                                seasonNumber=2, episodeNumber=6, airDate=future, monitored=False),
                'disabled': dict(id=1707, series={'title': 'Disabled Request Series', 'tmdbId': 2707},
                                 seasonNumber=2, episodeNumber=7, airDate=future, monitored=False),
            }
            entry = (movies if path == RADARR else episodes).get(phase)
            payload = [entry] if entry else []
        elif path in {ROOT + '/settings/discover'}:
            payload = []
        elif path == ROOT + '/settings/public':
            payload = {'movie4kEnabled': False, 'series4kEnabled': False}
        elif path == ROOT + '/auth/me':
            payload = {'id': 71 if phase == 'foreign' else 31, 'permissions': 32}
            with server.lock:
                server.receipt['requests'].append(f'{phase}:/auth/me')
        elif path == ROOT + '/movie/1704' and phase == 'seerr-film':
            payload = {'id': 1704, 'title': 'Exact Seerr Countdown Film', 'mediaType': 'movie'}
            with server.lock:
                server.receipt['requests'].append(f'{phase}:/movie/1704')
        elif path == ROOT + '/tv/2705' and phase == 'seerr-series':
            payload = {'id': 2705, 'name': 'Exact Seerr Countdown Series', 'mediaType': 'tv',
                       'seasons': [{'id': 27051, 'seasonNumber': 2, 'episodeCount': 7}]}
            with server.lock:
                server.receipt['requests'].append(f'{phase}:/tv/2705')
        else:
            return self.reply(404)
        return self.reply(200, json.dumps(payload).encode())

    def catalog_rejection(self, path, query):
        server = self.server
        if self.command == 'GET' and path == f'/Users/{server.viewer_id}/Items/{server.stock["episode"]}':
            if not self.is_viewer(f'/Users/{server.viewer_id}/Items'):
                with server.lock:
                    server.receipt['unscoped'] += 1
                return 403
            with server.lock:
                hold = server.arm and server.phase == 'stale-episode'
                if hold:
                    server.arm = False
                    server.receipt['held'] = True
            if hold:
                if not server.release.wait(40):
                    return 504
                with server.lock:
                    server.receipt['heldReturned'] = True
        return None

    def request_rejection(self, path, query, body):
        server = self.server
        item = server.stock['movie']
        movie_path = path.split('/')
        if path.startswith('/Videos/'):
            if len(movie_path) > 2 and movie_path[2] == item and (query.get('api_key') in server.tokens
                    or self.is_viewer(f'/Users/{server.viewer_id}/Items')) and server.phase == 'ready':
                return None
            with server.lock:
                server.receipt['unscoped'] += 1
            return 403
        if path.endswith('/PlaybackInfo') or path.startswith('/Sessions/Playing'):
            if not self.is_viewer(f'/Users/{server.viewer_id}/Items') or server.phase != 'ready':
                with server.lock:
                    server.receipt['unscoped'] += 1
                return 403
            if path.endswith('/PlaybackInfo'):
                authorized = path == f'/Items/{item}/PlaybackInfo'
            else:
                payload = json.loads(body or b'{}')
                authorized = payload.get('ItemId') == item and bool(payload.get('PlaySessionId'))
            if not authorized:
                with server.lock:
                    server.receipt['unscoped'] += 1
                return 403
            return None
        if self.command not in {'GET', 'HEAD'} and path not in {
            '/Users/AuthenticateByName', '/Sessions/Capabilities', '/Sessions/Capabilities/Full',
        }:
            with server.lock:
                server.receipt['writes'] += 1
            return 403
        return None

    def observe_response(self, path, query, body, status):
        item = self.server.stock['movie']
        event = None
        if path == f'/Items/{item}/PlaybackInfo':
            event = 'negotiate'
        elif path == '/Sessions/Playing':
            event = 'start'
        elif path == '/Sessions/Playing/Stopped':
            event = 'stop'
        elif self.command == 'GET' and path.startswith(f'/Videos/{item}/'):
            event = 'asset'
        if event is not None:
            with self.server.lock:
                self.server.receipt['transport'].append({'event': event, 'status': status, 'phase': self.server.phase})


def run(args, origin, stock, password):
    with ThreadingHTTPServer(('127.0.0.1', 0), ActionsRelay) as server:
        server.upstream, server.stock, server.viewer_id = urlsplit(origin), stock, stock['viewer']
        server.tokens, server.lock, server.release = set(), Lock(), Event()
        server.key, server.arm, server.phase = secrets.token_urlsafe(24), False, 'future'
        server.receipt = dict(held=False, heldReturned=False, writes=0, unscoped=0, transport=[], requests=[])
        thread = Thread(target=server.serve_forever, daemon=True)
        thread.start()
        env = dict(os.environ, TEST_RUNNER_MOONFIN_COUNTDOWN_ACTIONS_URL=f'http://127.0.0.1:{server.server_port}',
                   TEST_RUNNER_MOONFIN_COUNTDOWN_ACTIONS_KEY=server.key,
                   TEST_RUNNER_MOONFIN_COUNTDOWN_ACTIONS_USER=STOCK['VIEWER'],
                   TEST_RUNNER_MOONFIN_COUNTDOWN_ACTIONS_PASSWORD=password)
        try:
            subprocess.run(['xcodebuild', 'test', '-project', str(NATIVE / 'MoonfinNative.xcodeproj'),
                            '-scheme', 'MoonfinNative', '-destination', 'id=' + args.device, '-jobs', '3',
                            '-parallel-testing-enabled', 'NO', 'CODE_SIGN_IDENTITY=-', 'COMPILER_INDEX_STORE_ENABLE=NO',
                            '-derivedDataPath', str(args.derived_data), '-only-testing:' + TEST,
                            '-resultBundlePath', str(args.result_bundle)], env=env, check=True)
        finally:
            server.release.set()
            server.shutdown()
            thread.join()
            receipt = dict(server.receipt)
            args.receipt.write_text(json.dumps({'stock': stock, **receipt}, indent=2) + '\n')
        result = json.loads(subprocess.check_output(['xcrun', 'xcresulttool', 'get', 'test-results', 'summary',
                                                     '--path', str(args.result_bundle)]))
        assert (result['passedTests'], result['failedTests'], result['skippedTests']) == (1, 0, 0)
        assert receipt['writes'] == receipt['unscoped'] == 0
        assert receipt['held'] and receipt['heldReturned']
        events = [entry['event'] for entry in receipt['transport']]
        assert [entry for entry in events if entry != 'asset'] == ['negotiate', 'start', 'stop']
        assert 'asset' in events
        assert all(entry['phase'] == 'ready' and 200 <= entry['status'] < 300 for entry in receipt['transport'])
        assert {'seerr-film:/movie/1704', 'seerr-series:/tv/2705', 'foreign:/auth/me'}.issubset(receipt['requests'])
        assert 'foreign:/tv/2706' not in receipt['requests']


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('device')
    parser.add_argument('--derived-data', type=Path, required=True)
    parser.add_argument('--result-bundle', type=Path, required=True)
    parser.add_argument('--receipt', type=Path, required=True)
    args = parser.parse_args()
    if args.result_bundle.exists():
        parser.error('Use a fresh signed result bundle.')
    with TemporaryDirectory(prefix='moonfin-stock-countdown-featured-actions-') as directory:
        root = Path(directory)
        STOCK['media'](root)
        film_name = STOCK['DETAIL']['MOVIE']
        film = root / 'media' / 'films' / film_name / (film_name + '.mp4')
        subprocess.run(['ffmpeg', '-nostdin', '-hide_banner', '-loglevel', 'error', '-y', '-f', 'lavfi', '-i',
                        'testsrc2=s=320x180:r=24:d=40', '-c:v', 'libx264', '-pix_fmt', 'yuv420p',
                        '-movflags', '+faststart', str(film)], check=True)
        (root / 'config').mkdir()
        label = 'org.moonfin.fixture=iphone-countdown-featured-actions-' + secrets.token_hex(6)
        container = subprocess.check_output(['docker', 'run', '--rm', '--detach', '--publish', '127.0.0.1::8096',
                                             '--label', label,
                                             '--mount', f'type=bind,source={root / "config"},target=/config',
                                             '--mount', f'type=bind,source={root / "media"},target=/media,readonly',
                                             STOCK['IMAGE']], text=True).strip()
        print(f'Owned Jellyfin fixture container {container}', flush=True)
        try:
            origin = 'http://' + subprocess.check_output(['docker', 'port', container, '8096/tcp'], text=True).strip()
            stock, password = STOCK['seed'](origin)
            run(args, origin, stock, password)
        finally:
            subprocess.run(['docker', 'stop', container], stdout=subprocess.DEVNULL, check=True)
