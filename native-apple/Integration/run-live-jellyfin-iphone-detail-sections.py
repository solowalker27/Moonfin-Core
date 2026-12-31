#!/usr/bin/env python3
"""Check stock Jellyfin Details and the explicit authenticated Moonbase Reviews contract."""

import argparse
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import re
import runpy
import secrets
import shutil
import subprocess
from tempfile import TemporaryDirectory
from threading import Event, Lock, Thread
from time import sleep
from urllib.parse import urlencode, urlsplit

NATIVE = Path(__file__).resolve().parents[1]
LIBRARY = runpy.run_path(str(NATIVE / 'Integration/run-live-jellyfin-library-browse-search.py'))
DVR = LIBRARY['DVR']
IMAGE = 'ghcr.io/jellyfin/jellyfin:12.4'
VIEWER = 'details-sections-viewer'
PEER = 'details-sections-peer'
FILMS = 'Harbor Films'
SHOWS = 'Harbor Shows'
MOVIE = 'Harbor Lantern'
SIMILAR = 'Harbor Neighbor'
NO_ID = 'No Review Identity'
SERIES = 'Harbor Series'
CAST = 'Parker Actor'
CREW = 'Morgan Director'
STUDIO = 'Harbor Studio'
EXTRA = 'One Authorized Extra'
MOVIE_TMDB = 841011
SERIES_TMDB = 841012
CONTROL = '/fixture/detail-sections/'
UNIT = 'MoonfinNativeTests/TitleReviewTests/testJellyfinDetailsSectionsKeepViewerRolesAndCapabilityIndependent'
UI = 'MoonfinNativeUITests/JellyfinDetailSectionsUITests/testStockJellyfinHidesExactDetailsSectionsAndReviewRequests'


TV_SEED = 'MoonfinNativeTVTests/LiveTVChannelPickerTests/testSeedStockAppleTVJellyfinDetailsSectionViewers'
TV_UI = 'MoonfinNativeTVUITests/JellyfinDetailSectionsUITests/testStockAppleTVJellyfinDetailsSectionsHideAndRestoreForExactViewer'


def media(root):
    primary = root / 'sample.mp4'
    subprocess.run(['ffmpeg','-nostdin','-hide_banner','-loglevel','error','-f','lavfi','-i',
                    'color=c=blue:s=128x96:r=12:d=1','-c:v','libx264','-pix_fmt','yuv420p',str(primary)], check=True)
    credits = f'<actor><name>{CAST}</name><role>Lantern Keeper</role></actor><director>{CREW}</director><studio>{STUDIO}</studio>'
    for title, tmdb in [(MOVIE,MOVIE_TMDB),(SIMILAR,None),(NO_ID,None)]:
        folder = root / 'media' / 'films' / title
        folder.mkdir(parents=True)
        shutil.copyfile(primary, folder / (title + '.mp4'))
        identity = f'<tmdbid>{tmdb}</tmdbid>' if tmdb else ''
        extra_credits = credits if title == MOVIE else ''
        genre = 'Drama' if title == NO_ID else 'Adventure'
        (folder / (title + '.nfo')).write_text(f'<movie><title>{title}</title><plot>Exact details for {title}.</plot>'
                                               f'<genre>{genre}</genre>{identity}{extra_credits}</movie>')
        if title == MOVIE:
            (folder / 'extras').mkdir()
            shutil.copyfile(primary, folder / 'extras' / (EXTRA + '.mp4'))
    show = root / 'media' / 'shows' / SERIES
    (show / 'Season 01').mkdir(parents=True)
    (show / 'tvshow.nfo').write_text(f'<tvshow><title>{SERIES}</title><tmdbid>{SERIES_TMDB}</tmdbid>'
                                    f'<plot>Exact authorized harbor episodes.</plot>{credits}</tvshow>')
    shutil.copyfile(primary, show / 'Season 01' / 'Harbor Series S01E01.mp4')
    (show / 'Season 01' / 'Harbor Series S01E01.nfo').write_text(
        '<episodedetails><title>First Harbor Episode</title><season>1</season><episode>1</episode></episodedetails>')


def seed(origin):
    admin = DVR['Jellyfin'](origin)
    admin_id = DVR['initialize_server'](admin, secrets.token_urlsafe(18))
    version = admin.request('/System/Info/Public')['Version']
    assert version.startswith('12.4')
    admin.add_library(FILMS,'movies','/media/films')
    admin.add_library(SHOWS,'tvshows','/media/shows')
    views = {entry['Name']:entry['Id'] for entry in admin.request(f'/Users/{admin_id}/Views')['Items']}
    passwords, users, clients = {}, {}, {}
    for name in (VIEWER,PEER):
        passwords[name] = secrets.token_urlsafe(18)
        account = admin.request('/Users/New','POST',{'Name':name,'Password':passwords[name]})
        policy = account['Policy']
        policy.update(EnableAllFolders=False, EnabledFolders=[views[FILMS],views[SHOWS]])
        admin.request(f'/Users/{account["Id"]}/Policy','POST',policy)
        client = DVR['Jellyfin'](origin)
        login = client.request('/Users/AuthenticateByName','POST',{'Username':name,'Pw':passwords[name]})
        assert not login['User']['Policy']['IsAdministrator']
        users[name] = login['User']['Id']
        client.authorization += f', Token="{login["AccessToken"]}"'
        clients[name] = client
    admin.request('/Library/Refresh','POST')
    viewer, user = clients[VIEWER], users[VIEWER]
    query = urlencode({'Recursive':'true','IncludeItemTypes':'Movie,Series,Episode','Fields':'People,ProviderIds,Studios','Limit':'50'})
    for _ in range(60):
        titles = {row['Name']: row for row in viewer.request(f'/Users/{user}/Items?{query}')['Items']}
        movie = titles.get(MOVIE) or {}
        movie_provider = movie.get('ProviderIds',{}).get('Tmdb')
        series_provider = titles.get(SERIES,{}).get('ProviderIds',{}).get('Tmdb')
        people = {entry['Name']: entry for entry in movie.get('People',[])}
        if ({MOVIE,SIMILAR,NO_ID,SERIES,'First Harbor Episode'} <= titles.keys() and str(movie_provider)==str(MOVIE_TMDB)
                and str(series_provider)==str(SERIES_TMDB) and CAST in people and CREW in people and movie.get('Studios')):
            extras = viewer.request(f'/Items/{movie["Id"]}/SpecialFeatures?UserId={user}')
            relation = viewer.request(f'/Items/{movie["Id"]}/Similar?UserId={user}&Limit=12')['Items']
            matches = [item for item in extras if item['Name']==EXTRA]
            if len(matches)==1 and titles[SIMILAR]['Id'] in {row['Id'] for row in relation}:
                extra = matches[0]
                break
        sleep(1)
    else:
        raise ValueError('Stock scan did not load exact providers, roles, extra and similar title.')
    assert people[CAST]['Type']=='Actor' and people[CREW]['Type']=='Director'
    assert movie['Studios'][0]['Name']==STUDIO
    assert not titles[NO_ID].get('ProviderIds',{}).get('Tmdb')
    for client, identifier in [(viewer,user),(clients[PEER],users[PEER])]:
        actual=client.request(f'/Users/{identifier}/Items/{movie["Id"]}')
        assert actual['Id']==movie['Id'] and actual['Type']=='Movie'
    stock = dict(version=version, users=users, movies=views[FILMS], shows=views[SHOWS], movie=movie['Id'],
                 similar=titles[SIMILAR]['Id'], withoutID=titles[NO_ID]['Id'], series=titles[SERIES]['Id'],
                 episode=titles['First Harbor Episode']['Id'], actor=people[CAST]['Id'], director=people[CREW]['Id'],
                 extra=extra['Id'], movieTmdb=MOVIE_TMDB, seriesTmdb=SERIES_TMDB)
    return stock, passwords


class Relay(LIBRARY['LibraryRelay']):
    def viewer(self):
        auth = self.headers.get('Authorization','')
        match = re.search(r'\bToken="([^"]+)"',auth)
        return self.server.viewers.get(match[1]) if match else None

    def exchange(self):
        url = urlsplit(self.path)
        if url.path.startswith(CONTROL):
            if self.headers.get('X-Moonfin-Fixture-Key') != self.server.fixture_key:
                return self.reply(404)
            target = url.path.removeprefix(CONTROL)
            with self.server.lock:
                if self.command=='POST' and target in {'unsupported','supported'}:
                    self.server.supported=target=='supported'
                    return self.reply(204)
                if self.command=='GET' and target=='state':
                    return self.reply(200,json.dumps(self.server.receipt).encode())
            return self.reply(404)
        if not self.server.tv and url.path in {'/Moonfin/Ping','/Moonfin/Tmdb/Reviews'}:
            viewer = self.viewer()
            with self.server.lock:
                supported = self.server.supported
                if url.path.endswith('/Reviews'):
                    self.server.receipt['reviews'].append(dict(viewer=viewer, supported=supported, query=url.query))
                else:
                    self.server.receipt['pings'].append(dict(viewer=viewer,supported=supported))
            if self.command!='GET' or viewer is None:
                return self.reply(401)
            if url.path.endswith('/Ping'):
                return self.reply(200,json.dumps(dict(installed=True,settingsSyncEnabled=False,tmdbReviewsSupported=supported)).encode())
            query = dict(pair.split('=',1) for pair in url.query.split('&') if '=' in pair)
            identity = (query.get('tmdbId'),query.get('type'))
            if not supported or identity not in {(str(MOVIE_TMDB),'movie'),(str(SERIES_TMDB),'tv')} or not query.get('language'):
                return self.reply(404)
            return self.reply(200,json.dumps({'success':True,'reviews':[{
                'id':'harbor-review','author':'Ordinary Review Author','rating':8,'content':'The lantern and the tide make this exact title memorable.',
            }]}).encode())
        return super().exchange()

    def catalog_rejection(self, path, query):
        return None

    def observe_response(self, path, query, body, status):
        if path=='/Users/AuthenticateByName' and status==200:
            # The common relay stores the primary account token after returning the response. Both test viewers need scope here.
            return
        with self.server.lock:
            if self.server.tv and self.command == 'GET':
                match = re.fullmatch(r'(?:/Users/([^/]+))?/Items/([^/]+)', path, re.IGNORECASE)
                if match and match[2] in (self.server.stock['movie'], self.server.stock['series']):
                    viewer = self.viewer()
                    user = match[1] or query.get('userid')
                    self.server.receipt['details'].append(dict(
                        item=match[2], viewer=viewer, status=status,
                        authorized=viewer is not None and user == self.server.stock['users'][viewer],
                    ))
            if path.endswith('/PlaybackInfo') or path.startswith('/Sessions/Playing'):
                self.server.receipt['transport'].append(path)
            if self.command not in ('GET','HEAD') and path!='/Users/AuthenticateByName':
                self.server.receipt['writes'].append(path)

    def reply(self,status,body=b'',content_type='application/json',headers=None):
        if self.path=='/Users/AuthenticateByName' and status==200:
            login=json.loads(body)
            viewer=login['User']['Id']
            allowed={identifier:name for name,identifier in self.server.stock['users'].items()}
            if viewer in allowed and not login['User']['Policy']['IsAdministrator']:
                with self.server.lock:
                    self.server.viewers[login['AccessToken']]=allowed[viewer]
        return super().reply(status,body,content_type,headers)

    do_GET = exchange
    do_POST = exchange
    do_DELETE = exchange
    do_PUT = exchange
    do_PATCH = exchange
    do_HEAD = exchange


def run(args):
    platform = 'tv' if args.tv else 'iphone'
    with TemporaryDirectory(prefix=f'moonfin-stock-{platform}-detail-sections-') as directory:
        root=Path(directory)
        media(root)
        (root/'config').mkdir()
        container=subprocess.check_output([
            'docker','run','--rm','--detach','--publish','127.0.0.1::8096','--label',f'org.moonfin.fixture={platform}-details-sections',
            '--mount',f'type=bind,source={root / "config"},target=/config',
            '--mount',f'type=bind,source={root / "media"},target=/media,readonly',IMAGE,
        ],text=True).strip()
        try:
            origin='http://'+subprocess.check_output(['docker','port',container,'8096/tcp'],text=True).strip()
            resources = dict(container=container, temporary=str(root), stockPort=urlsplit(origin).port)
            print('Owned stock resources: ' + json.dumps(resources), flush=True)
            stock,passwords=seed(origin)
            if args.tv:
                for viewer, identifier in stock['users'].items():
                    ordinary = DVR['Jellyfin'](origin)
                    login = ordinary.request('/Users/AuthenticateByName','POST',{'Username':viewer,'Pw':passwords[viewer]})
                    assert login['User']['Id'] == identifier and not login['User']['Policy']['IsAdministrator']
                    ordinary.authorization += f', Token="{login["AccessToken"]}"'
                    series = ordinary.request(f'/Users/{identifier}/Items/{stock["series"]}')
                    assert series['Id']==stock['series'] and series['Type']=='Series'
                    assert {(row['Name'],row['Type']) for row in series['People']} >= {(CAST,'Actor'),(CREW,'Director')}
            if args.probe_only:
                args.receipt.write_text(json.dumps(stock,indent=2)+'\n')
                return
            with ThreadingHTTPServer(('127.0.0.1',0),Relay) as relay:
                resources['relayPort'] = relay.server_port
                print('Owned fixture resources: ' + json.dumps(resources), flush=True)
                relay.upstream=urlsplit(origin)
                relay.tv=args.tv
                relay.viewer_id=stock['users'][VIEWER]
                relay.stock=stock
                relay.lock=Lock()
                relay.released=Event()
                relay.tokens=set()
                relay.viewers={}
                relay.fixture_key=secrets.token_urlsafe(24)
                relay.supported=True
                relay.receipt=dict(reviews=[],pings=[],transport=[],writes=[])
                if args.tv:
                    relay.receipt['details']=[]
                thread=Thread(target=relay.serve_forever,daemon=True)
                thread.start()
                data=dict(URL=f'http://127.0.0.1:{relay.server_port}',USER=VIEWER,PASSWORD=passwords[VIEWER],
                          PEER=PEER,PEER_PASSWORD=passwords[PEER],KEY=relay.fixture_key,STOCK=json.dumps(stock))
                env=dict(os.environ,**{'TEST_RUNNER_MOONFIN_JELLYFIN_DETAIL_SECTIONS_'+key:value for key,value in data.items()})
                selectors=[TV_SEED,TV_UI] if args.tv else ([UI] if args.ui_only else [UNIT,UI])
                scheme='MoonfinNativeTV' if args.tv else 'MoonfinNative'
                command=['xcodebuild','test-without-building','-xctestrun',str(args.xctestrun.resolve())] if args.xctestrun else [
                    'xcodebuild','test','-project',str(NATIVE/'MoonfinNative.xcodeproj'),'-scheme',scheme,
                    '-derivedDataPath',str(args.derived_data.resolve()),'-jobs','3','CODE_SIGN_IDENTITY=-',
                    'COMPILER_INDEX_STORE_ENABLE=NO',
                ]
                try:
                    subprocess.run([*command,'-destination','id='+args.device,'-parallel-testing-enabled','NO',
                                    *['-only-testing:'+selector for selector in selectors],'-resultBundlePath',str(args.result_bundle.resolve())],
                                   check=True,env=env)
                    result=json.loads(subprocess.check_output(['xcrun','xcresulttool','get','test-results','summary','--path',str(args.result_bundle)]))
                    assert (result['passedTests'],result['failedTests'],result['skippedTests'])==(len(selectors),0,0)
                    if args.tv:
                        actual = relay.receipt['details']
                        assert all(entry['authorized'] and entry['status']==200 for entry in actual),actual
                        assert {(entry['viewer'],entry['item']) for entry in actual} == {
                            (VIEWER,stock['movie']), (VIEWER,stock['series']), (PEER,stock['movie']),
                        },actual
                        assert not relay.receipt['reviews'] and not relay.receipt['pings']
                    else:
                        assert all(entry['viewer'] in (VIEWER,PEER) and entry['supported'] for entry in relay.receipt['reviews'])
                        assert any(not entry['supported'] and entry['viewer']==VIEWER for entry in relay.receipt['pings'])
                    assert not relay.receipt['transport'] and not relay.receipt['writes'],relay.receipt
                finally:
                    relay.shutdown()
                    thread.join()
                    args.receipt.write_text(json.dumps({'stock':stock,'resources':resources,**relay.receipt},indent=2)+'\n')
        finally:
            subprocess.run(['docker','stop',container],stdout=subprocess.DEVNULL,check=True)


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('device',nargs='?')
    parser.add_argument('--derived-data',type=Path)
    parser.add_argument('--result-bundle',type=Path)
    parser.add_argument('--receipt',required=True,type=Path)
    parser.add_argument('--probe-only',action='store_true')
    parser.add_argument('--ui-only',action='store_true')
    parser.add_argument('--tv',action='store_true')
    parser.add_argument('--xctestrun',type=Path)
    args=parser.parse_args()
    if not args.probe_only and (not args.device or (args.xctestrun is None and args.derived_data is None)
                                or args.result_bundle is None or args.result_bundle.exists()):
        parser.error('Supply the simulator, derived data and a new signed result bundle.')
    run(args)


if __name__=='__main__':
    main()
