#!/usr/bin/env python3
"""Check native Calendar filter import from installed Moonbase and stock Jellyfin."""

import argparse
from contextlib import contextmanager
from datetime import date
from http.server import ThreadingHTTPServer
import json
import os
import re
from pathlib import Path
import runpy
import secrets
import subprocess
from tempfile import TemporaryDirectory
from threading import Event, Lock, Thread
from urllib.parse import urlsplit
from zipfile import ZipFile

NATIVE = Path(__file__).resolve().parents[1]
PERSON = runpy.run_path(str(NATIVE / 'Integration/run-live-jellyfin-iphone-person-filmography.py'))
DVR, LIBRARY = PERSON['DVR'], PERSON['BROWSE']
IMAGE = 'ghcr.io/jellyfin/jellyfin:12.4'
LABEL = 'org.moonfin.fixture=iphone-calendar-filter-import'
SETTINGS = '/Moonfin/Settings'
RESOLVED = SETTINGS + '/Resolved/mobile'
KEYS = ('calendarShowMovies', 'calendarShowEpisodes', 'calendarShowSpecials', 'calendarLibraryIds')
VIEWER, PEER = 'calendar-filter-viewer', 'calendar-filter-peer'
UNIT = 'MoonfinNativeTests/ReleaseCalendarAppearanceTests/testMobileCalendarFilterImportPreservesOmissionsAndRejectsForeignLibraries'
UI = 'MoonfinNativeUITests/ReleaseCalendarPreferencesUITests/testSignedIPhoneImportsOnlyVerifiedMobileCalendarFilters'
CONTROL = '/fixture/calendar-import/'
PING = '/Moonfin/Ping'
SONARR = '/Moonfin/Seerr/Sonarr/Calendar'
RADARR = '/Moonfin/Seerr/Radarr/Calendar'
LIBRARIES = {'shows':('Calendar Shows', 'tvshows'), 'other':('Other Calendar Shows', 'tvshows'),
             'films':('Calendar Films', 'movies'), 'private':('Private Calendar Shows', 'tvshows')}


@contextmanager
def stock_server(plugin_archive, fixture_label=LABEL):
    with TemporaryDirectory(prefix='moonfin-stock-iphone-calendar-import-') as directory:
        root = Path(directory)
        (root / 'config').mkdir()
        (root / 'media').mkdir()
        for key in LIBRARIES:
            (root / 'media' / key).mkdir()
        plugin = root / 'config' / 'plugins' / 'Moonfin_3.2.0.0'
        plugin.mkdir(parents=True)
        with ZipFile(plugin_archive) as package:
            assert 'Moonfin.Server.dll' in package.namelist()
            package.extractall(plugin)
        container = subprocess.check_output([
            'docker','run','--rm','--detach','--publish','127.0.0.1::8096','--label',fixture_label,
            '--mount',f'type=bind,source={root / "config"},target=/config',
            '--mount',f'type=bind,source={root / "media"},target=/media,readonly',IMAGE,
        ], text=True).strip()
        try:
            yield 'http://' + subprocess.check_output(['docker','port',container,'8096/tcp'],text=True).strip()
        finally:
            subprocess.run(['docker','stop',container], stdout=subprocess.DEVNULL, check=True)


def save(viewer, profile, data):
    response = viewer.request(f'{SETTINGS}/Profile/{profile}', 'POST',
                              {'profile':data, 'clientId':'calendar-import-fixture'})
    assert any(key.casefold() == 'success' and value is True for key,value in response.items())


def setup(origin):
    administrator = DVR['Jellyfin'](origin)
    admin_id = DVR['initialize_server'](administrator, secrets.token_urlsafe(18))
    version = administrator.request('/System/Info/Public')['Version']
    assert version.startswith('12.4')
    for key,(name,kind) in LIBRARIES.items():
        administrator.add_library(name, kind, f'/media/{key}')
    views = {item['Name']:item['Id'] for item in administrator.request(f'/Users/{admin_id}/Views')['Items']}
    ids = {key:views[name] for key,(name,_) in LIBRARIES.items()}

    def create(name, allowed):
        password = secrets.token_urlsafe(18)
        account = administrator.request('/Users/New','POST',{'Name':name,'Password':password})
        user = account['Id']
        policy = account['Policy'] | dict(EnableAllFolders=False, EnabledFolders=[ids[key] for key in allowed])
        administrator.request(f'/Users/{user}/Policy','POST',policy)
        client = DVR['Jellyfin'](origin)
        login = client.request('/Users/AuthenticateByName','POST',{'Username':name,'Pw':password})
        assert login['User']['Id']==user and not login['User']['Policy']['IsAdministrator']
        client.authorization += f', Token="{login["AccessToken"]}"'
        assert {entry['Id'] for entry in client.request(f'/Users/{user}/Views')['Items']} == {ids[key] for key in allowed}
        return client,user,password

    viewer, user, password = create(VIEWER, ('shows','other','films'))
    peer, peer_id, peer_password = create(PEER, ('other','private'))
    plugin = viewer.request('/Moonfin/Ping')
    assert plugin['installed'] and plugin['settingsSyncEnabled'] and plugin['version']=='3.2.0.0'
    stock = dict(version=version, plugin=plugin['version'], viewer=user, peer=peer_id, libraries=ids)
    return viewer, peer, password, peer_password, stock


def initial_profiles(viewer, peer, stock):
    ids = stock['libraries']
    save(viewer, 'global', {'calendarShowMovies':True, 'calendarShowSpecials':True,
                            'calendarLibraryIds':[ids['films']], 'mediaBarItemCount':9})
    save(viewer, 'mobile', {'calendarShowMovies':False, 'calendarLibraryIds':[ids['shows']]})
    save(viewer, 'tv', {'calendarShowEpisodes':False, 'calendarLibraryIds':[ids['other']]})
    save(peer, 'mobile', {'calendarShowSpecials':False, 'calendarLibraryIds':[ids['private']]})


def subset(value):
    return {key:value[key] for key in KEYS if value.get(key) is not None}


def probe(viewer, peer, stock):
    initial_profiles(viewer, peer, stock)
    ids = stock['libraries']
    raw = viewer.request(SETTINGS)
    resolved = subset(viewer.request(RESOLVED))
    assert raw['lastUpdated'] > 0
    assert subset(raw['global']) == {'calendarShowMovies':True,'calendarShowSpecials':True,'calendarLibraryIds':[ids['films']]}
    assert subset(raw['mobile']) == {'calendarShowMovies':False,'calendarLibraryIds':[ids['shows']]}
    assert resolved == {'calendarShowMovies':False,'calendarShowSpecials':True,'calendarLibraryIds':[ids['shows']]}
    save(viewer, 'mobile', {'calendarShowMovies':True, 'calendarLibraryIds':[]})
    explicit_empty = subset(viewer.request(RESOLVED))
    assert explicit_empty == {'calendarShowMovies':True,'calendarShowSpecials':True,'calendarLibraryIds':[]}
    after = viewer.request(SETTINGS)
    assert after['global']==raw['global'] and after['tv']==raw['tv']
    assert subset(peer.request(RESOLVED)) == {'calendarShowSpecials':False,'calendarLibraryIds':[ids['private']]}
    return dict(stock=stock, initial=resolved, explicitEmpty=explicit_empty,
                inheritedGlobalPreserved=True, tvUnaffected=True, separatePeer=True)


class CalendarImportRelay(LIBRARY['LibraryRelay']):
    def exchange(self):
        path = urlsplit(self.path).path
        if path.startswith(CONTROL):
            if self.headers.get('X-Moonfin-Fixture-Key') != self.server.fixture_key:
                return self.reply(404)
            phase = path.removeprefix(CONTROL)
            if self.command=='GET' and phase=='state':
                return self.reply(200, json.dumps(self.server.state()).encode())
            if self.command!='POST' or phase not in {'empty','foreign','stale'}:
                return self.reply(404)
            ids = self.server.stock['libraries']
            if phase=='empty':
                values = {'calendarShowMovies':True,'calendarLibraryIds':[]}
            elif phase=='foreign':
                values = {'calendarShowMovies':False,'calendarShowSpecials':False,'calendarLibraryIds':[ids['private']]}
            else:
                values = {'calendarShowMovies':False,'calendarShowSpecials':False,'calendarLibraryIds':[ids['shows']]}
            save(self.server.owner, 'mobile', values)
            with self.server.lock:
                self.server.arm_race = phase=='stale'
                self.server.receipt['phases'].append(phase)
            return self.reply(200, json.dumps(self.server.state()).encode())
        if path in (SONARR,RADARR):
            if not self.is_viewer(f'/Users/{self.server.viewer_id}/Items'):
                with self.server.lock:
                    self.server.receipt['wrongViewer'] += 1
                return self.reply(403)
            today = date.today().isoformat()
            ids = self.server.stock['libraries']
            def show(id, title, season, library):
                return {'id':id, 'series': {'title':title,'tvdbId':id+1000}, 'title':'Authored release',
                        'seasonNumber':season, 'episodeNumber':1, 'airDate':today, 'moonfinLibraryIds':[ids[library]]}
            if path==SONARR:
                releases = [show(501,'Scheduled Calendar Episode',2,'shows'),
                            show(502,'Scheduled Calendar Special',0,'shows'),
                            show(503,'Other Calendar Episode',2,'other')]
            else:
                releases = [{'id':601,'title':'Scheduled Calendar Film','tmdbId':601,'digitalRelease':today,
                             'moonfinLibraryIds':[ids['films']]}]
            with self.server.lock:
                self.server.receipt['authoredCalendarReads'] += 1
            return self.reply(200, json.dumps(releases).encode())
        return super().exchange()

    do_GET = exchange
    do_POST = exchange
    do_DELETE = exchange

    def catalog_rejection(self, path, query):
        return None

    def request_rejection(self, path, query, body):
        if self.command not in ('GET','HEAD') and path not in {
            '/Users/AuthenticateByName','/Sessions/Capabilities','/Sessions/Capabilities/Full',
        }:
            with self.server.lock:
                self.server.receipt['appWrites'] += 1
            return 403
        if (path==PING or path.startswith(SETTINGS)) and not self.is_viewer(f'/Users/{self.server.viewer_id}/Items'):
            if path==PING and not re.search(r'\bToken="[^"]+"', self.headers.get('Authorization','')):
                with self.server.lock:
                    self.server.receipt['unauthenticatedPings'] += 1
                return 401
            with self.server.lock:
                self.server.receipt['wrongViewer'] += 1
                self.server.receipt['refusedScopePaths'].append(path)
            return 403
        if path in {SETTINGS+'/Stream', SETTINGS+'/Resolved/global'}:
            with self.server.lock:
                self.server.receipt['backgroundSettingsReads'].append(path)
            if path.endswith('/Stream'):
                return 404
            return None
        if path.startswith(SETTINGS) and (path not in {SETTINGS,RESOLVED} or query):
            with self.server.lock:
                self.server.receipt['wrongViewer'] += 1
                self.server.receipt['refusedScopePaths'].append(path)
            return 403
        return None

    def observe_response(self, path, query, body, status):
        if self.command=='GET' and path in {SETTINGS,RESOLVED}:
            with self.server.lock:
                self.server.receipt['reads'].append(path)
        if self.command=='GET' and path==PING:
            with self.server.lock:
                self.server.receipt['capabilityReads'].append(status)

    def reply(self, status, body=b'', content_type='application/json', headers=None):
        path = urlsplit(self.path).path
        if self.command=='GET' and path==PING and status==200:
            data = json.loads(body)
            assert data['installed'] and data['settingsSyncEnabled']
            data.update(calendarAvailable=True, calendarReminders=False, seerrEnabled=False)
            return super().reply(status, json.dumps(data).encode(), content_type)
        if self.command=='GET' and path==RESOLVED and status==200:
            with self.server.lock:
                race = self.server.arm_race
                self.server.arm_race = False
            if race:
                save(self.server.owner, 'tv', {'mediaBarItemCount':23})
                with self.server.lock:
                    self.server.receipt['raceCount'] += 1
        return super().reply(status, body, content_type, headers)


def signed_run(args, origin, stock, owner, peer, password):
    provider = probe(owner, peer, stock)
    initial_profiles(owner, peer, stock)
    peer_initial = peer.request(SETTINGS)
    with ThreadingHTTPServer(('127.0.0.1',0),CalendarImportRelay) as relay:
        relay.upstream = urlsplit(origin)
        relay.owner, relay.viewer_id, relay.stock = owner, stock['viewer'], stock
        relay.tokens, relay.lock = set(), Lock()
        relay.fixture_key, relay.released = secrets.token_urlsafe(24), Event()
        relay.arm_race = False
        relay.receipt = dict(appWrites=0,wrongViewer=0,unauthenticatedPings=0,raceCount=0,authoredCalendarReads=0,
                             capabilityReads=[],backgroundSettingsReads=[],refusedScopePaths=[],reads=[],phases=[])

        def state():
            with relay.lock:
                return {**relay.receipt, 'reads':list(relay.receipt['reads']), 'phases':list(relay.receipt['phases'])}

        relay.state = state
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        env = dict(os.environ, TEST_RUNNER_MOONFIN_CALENDAR_IMPORT_URL=f'http://127.0.0.1:{relay.server_port}',
                   TEST_RUNNER_MOONFIN_CALENDAR_IMPORT_USER=VIEWER, TEST_RUNNER_MOONFIN_CALENDAR_IMPORT_PASSWORD=password,
                   TEST_RUNNER_MOONFIN_CALENDAR_IMPORT_KEY=relay.fixture_key)
        selectors = [UI] if args.ui_only else [UNIT,UI]
        try:
            subprocess.run(['xcodebuild','test','-project',str(NATIVE/'MoonfinNative.xcodeproj'),'-scheme','MoonfinNative',
                            '-destination','id='+args.device,'-derivedDataPath',str(args.derived_data),'-jobs','3',
                            '-parallel-testing-enabled','NO','CODE_SIGN_IDENTITY=-','COMPILER_INDEX_STORE_ENABLE=NO',
                            *['-only-testing:'+test for test in selectors],'-resultBundlePath',str(args.result_bundle)],
                           check=True,env=env)
        finally:
            relay.shutdown()
            thread.join()
            final = state()
            final['peerUnchanged'] = peer.request(SETTINGS)==peer_initial
            args.receipt.write_text(json.dumps({'providerProbe':provider,**final},indent=2)+'\n')
        result = json.loads(subprocess.check_output(['xcrun','xcresulttool','get','test-results','summary',
                                                     '--path',str(args.result_bundle)]))
        assert (result['passedTests'],result['failedTests'],result['skippedTests'])==(len(selectors),0,0)
        assert final['appWrites']==final['wrongViewer']==0 and final['raceCount']==1
        assert final['peerUnchanged'] and final['phases']==['empty','foreign','stale']
        assert final['authoredCalendarReads']>0 and final['reads'].count(RESOLVED)==4


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('plugin_archive', type=Path)
    parser.add_argument('device', nargs='?')
    parser.add_argument('--derived-data', type=Path)
    parser.add_argument('--result-bundle', type=Path)
    parser.add_argument('--ui-only', action='store_true')
    parser.add_argument('--receipt', required=True, type=Path)
    args=parser.parse_args()
    if args.device and (args.derived_data is None or args.result_bundle is None or args.result_bundle.exists()):
        parser.error('Supply derived data and a fresh result bundle for the signed iPhone workflow.')
    with stock_server(args.plugin_archive) as origin:
        viewer,peer,password,_,stock = setup(origin)
        if args.device:
            signed_run(args,origin,stock,viewer,peer,password)
        else:
            args.receipt.write_text(json.dumps(probe(viewer,peer,stock),indent=2)+'\n')


if __name__=='__main__':
    main()
