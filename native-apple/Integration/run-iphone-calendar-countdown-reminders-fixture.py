#!/usr/bin/env python3
"""Verify the signed iPhone Countdown reminder with an authorized companion contract."""

import argparse
from datetime import date, timedelta
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import runpy
import secrets
import subprocess
from threading import Event, Lock, Thread
from urllib.parse import parse_qs, unquote, urlsplit

NATIVE = Path(__file__).resolve().parents[1]
BASE = runpy.run_path(str(NATIVE / 'Integration/run-calendar-countdown-fixture.py'))
REMINDERS = BASE['REMINDER_PATH']
CONTROL = '/fixture/countdown-reminders/'
CALENDARS = {'/Moonfin/Seerr/Radarr/Calendar': 'movie', '/Moonfin/Seerr/Sonarr/Calendar': 'episode'}
MOVIE_KEY, EPISODE_KEY = 'movie:701', 'episode:702:2:3'
VIEWER_INITIAL, PEER_INITIAL = ('movie:703',), ('episode:702:2:3',)
TEST = ('MoonfinNativeUITests/ReleaseCalendarCountdownUITests/'
        'testFeaturedIPhoneCountdownSchedulesAndRemovesOnlyTheCurrentReleaseReminder')


def film(identifier, name, days):
    return {'id': identifier, 'tmdbId': identifier, 'title': name,
            'digitalRelease': (date.today() + timedelta(days=days)).isoformat()}


def content():
    movie = film(701, 'Featured Reminder Film', 1)
    episode = {'id': 702, 'series': {'title': 'Featured Reminder Series', 'tvdbId': 702},
               'title': 'Exact Featured Episode', 'seasonNumber': 2, 'episodeNumber': 3,
               'airDateUtc': BASE['airing'](2)}
    ready = film(704, 'Playable Countdown Film', -1)
    ready.update(hasFile=True, moonfinItemId='ready-countdown-asset')
    unkeyed = {key: value for key, value in episode.items() if key != 'series'}
    unkeyed.update(id=705, series={'title': 'Unidentified Countdown Series'})
    return {'movie': {'movie': [movie]}, 'episode': {'episode': [episode]},
            'ready': {'movie': [ready]}, 'unkeyed': {'episode': [unkeyed]}}


class CountdownRemindersFixture(BASE['Fixture']):
    def do_GET(self):
        route = urlsplit(self.path)
        path = route.path
        if path == CONTROL + 'state':
            return self.send(self.server.state(), 200) if self.control_authorized() else self.send({}, 401)
        if path == REMINDERS:
            return self.read_reminders()
        if path in CALENDARS or path == '/Moonfin/Ping':
            if self.reminder_owner() != 'viewer':
                with self.server.lock:
                    self.server.unscoped += 1
                return self.send({}, 401)
            if path == '/Moonfin/Ping':
                return self.send({'installed': True, 'settingsSyncEnabled': True, 'calendarAvailable': True,
                                  'calendarReminders': True, 'calendarDaysBack': 7, 'calendarDaysAhead': 15})
            query = parse_qs(route.query)
            with self.server.lock:
                if not {'start', 'end'}.issubset(query):
                    self.server.unscoped += 1
                phase = self.server.phase
                entries = self.server.data[phase].get(CALENDARS[path], [])
                self.server.feeds.append(phase)
            return self.send(entries)
        if path.startswith(('/Videos/', '/Audio/', '/Sessions/Playing')):
            with self.server.lock:
                self.server.playback += 1
            return self.send({}, 403)
        return super().do_GET()

    def do_POST(self):
        path = urlsplit(self.path).path
        if path.startswith(CONTROL):
            if not self.control_authorized():
                return self.send({}, 401)
            action = path.removeprefix(CONTROL)
            with self.server.lock:
                if action in self.server.data:
                    self.server.phase = action
                elif action == 'hold':
                    self.server.arm = True
                elif action == 'release':
                    self.server.release.set()
                else:
                    return self.send({}, 404)
            return self.send(self.server.state())
        if path == REMINDERS:
            body = json.loads(self.rfile.read(int(self.headers.get('Content-Length', '0'))))
            return self.change_reminder(body)
        if path.startswith('/Sessions/Playing') or path.endswith('/PlaybackInfo'):
            with self.server.lock:
                self.server.playback += 1
            return self.send({}, 403)
        if path not in ('/Users/AuthenticateByName', '/Sessions/Capabilities', '/Sessions/Capabilities/Full'):
            with self.server.lock:
                self.server.unexpected += 1
        return super().do_POST()

    def do_DELETE(self):
        path = urlsplit(self.path).path
        if path.startswith(REMINDERS + '/'):
            return self.change_reminder(unquote(path.removeprefix(REMINDERS + '/')))
        with self.server.lock:
            self.server.unexpected += 1
        return self.send({}, 403)

    def control_authorized(self):
        return self.headers.get('X-Moonfin-Fixture-Key') == self.server.key

    def read_reminders(self):
        owner = self.reminder_owner()
        if owner not in self.server.keys:
            with self.server.lock:
                self.server.unscoped += 1
            return self.send({}, 401)
        with self.server.lock:
            held = self.server.arm and owner == 'viewer'
            if held:
                self.server.arm = False
                self.server.held = True
            keys = sorted(self.server.keys[owner])
            self.server.reminder_reads.append({'owner': owner, 'phase': self.server.phase, 'keys': keys})
        if held:
            if not self.server.release.wait(35):
                return self.send({}, 504)
            with self.server.lock:
                self.server.held_returned = True
        self.send({'Reminders': [{'Key': key} for key in keys]})

    def change_reminder(self, value):
        owner = self.reminder_owner()
        payloads = {
            'movie': (MOVIE_KEY, {'kind': 'movie', 'title': 'Featured Reminder Film', 'tmdbId': 701}),
            'episode': (EPISODE_KEY, {'kind': 'episode', 'title': 'Featured Reminder Series',
                                      'subtitle': 'Exact Featured Episode', 'seasonNumber': 2,
                                      'episodeNumber': 3, 'tvdbId': 702}),
        }
        with self.server.lock:
            phase = self.server.phase
            key, post = payloads.get(phase, (None, None))
            status = 403
            if owner == 'viewer' and key is not None:
                keys = self.server.keys[owner]
                if self.command == 'POST' and value == post and key not in keys:
                    keys.add(key)
                    status = 503 if phase == 'movie' else 200
                elif self.command == 'DELETE' and value == key and key in keys:
                    keys.remove(key)
                    status = 204
            self.server.mutations.append({'owner': owner, 'method': self.command, 'key': key, 'status': status})
        return self.send({}, status)


def verify(receipt):
    expected = [('POST', MOVIE_KEY, 503), ('DELETE', MOVIE_KEY, 204),
                ('POST', EPISODE_KEY, 200), ('DELETE', EPISODE_KEY, 204)]
    assert [(event['method'], event['key'], event['status']) for event in receipt['mutations']] == expected
    assert all(event['owner'] == 'viewer' for event in receipt['mutations'])
    assert receipt['viewer'] == list(VIEWER_INITIAL) and receipt['peer'] == list(PEER_INITIAL)
    assert receipt['held'] and receipt['heldReturned']
    assert {'movie', 'episode', 'ready', 'unkeyed'}.issubset(receipt['feeds'])
    assert receipt['playback'] == receipt['unexpected'] == receipt['unscoped'] == 0
    for key in (MOVIE_KEY, EPISODE_KEY):
        assert any(key in read['keys'] for read in receipt['reminderReads'] if read['owner'] == 'viewer')


def run(args):
    with ThreadingHTTPServer(('127.0.0.1', 0), CountdownRemindersFixture) as relay:
        relay.key, relay.lock, relay.release = secrets.token_urlsafe(24), Lock(), Event()
        relay.arm = relay.held = relay.held_returned = False
        relay.phase, relay.data = 'movie', content()
        relay.keys = {'viewer': set(VIEWER_INITIAL), 'peer': set(PEER_INITIAL)}
        relay.reminder_reads, relay.mutations, relay.feeds = [], [], []
        relay.playback = relay.unexpected = relay.unscoped = 0

        def state():
            with relay.lock:
                return dict(viewer=sorted(relay.keys['viewer']), peer=sorted(relay.keys['peer']), held=relay.held,
                            heldReturned=relay.held_returned, mutations=list(relay.mutations), feeds=list(relay.feeds),
                            reminderReads=list(relay.reminder_reads), playback=relay.playback,
                            unexpected=relay.unexpected, unscoped=relay.unscoped)

        relay.state = state
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        env = dict(os.environ, TEST_RUNNER_MOONFIN_COUNTDOWN_REMINDERS_URL=f'http://127.0.0.1:{relay.server_port}',
                   TEST_RUNNER_MOONFIN_COUNTDOWN_REMINDERS_KEY=relay.key)
        try:
            subprocess.run(['xcodebuild', 'test', '-project', str(NATIVE / 'MoonfinNative.xcodeproj'),
                            '-scheme', 'MoonfinNative', '-destination', 'id=' + args.device, '-jobs', '3',
                            '-parallel-testing-enabled', 'NO', 'CODE_SIGN_IDENTITY=-',
                            'COMPILER_INDEX_STORE_ENABLE=NO', '-derivedDataPath', str(args.derived_data),
                            '-only-testing:' + TEST, '-resultBundlePath', str(args.result_bundle)],
                           env=env, check=True)
        finally:
            relay.release.set()
            relay.shutdown()
            thread.join()
            receipt = state()
            args.receipt.write_text(json.dumps(receipt, indent=2) + '\n')
        result = json.loads(subprocess.check_output(['xcrun', 'xcresulttool', 'get', 'test-results', 'summary',
                                                     '--path', str(args.result_bundle)]))
        assert (result['passedTests'], result['failedTests'], result['skippedTests']) == (1, 0, 0)
        verify(receipt)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('device')
    parser.add_argument('--derived-data', type=Path, required=True)
    parser.add_argument('--result-bundle', type=Path, required=True)
    parser.add_argument('--receipt', type=Path, required=True)
    args = parser.parse_args()
    if args.result_bundle.exists():
        parser.error('Use a fresh signed result bundle.')
    run(args)
