#!/usr/bin/env python3
"""Verify exact read-only Jellyfin parent Collections against disposable stock."""

import argparse
import json
from http.server import ThreadingHTTPServer
import os
from pathlib import Path
import runpy
import re
import secrets
import shutil
import subprocess
from tempfile import TemporaryDirectory
from time import sleep
from threading import Event, Lock, Thread
from urllib.parse import urlencode, urlsplit

NATIVE = Path(__file__).resolve().parents[1]
DETAILS = runpy.run_path(str(NATIVE / 'Integration/run-live-jellyfin-iphone-detail-sections.py'))
LIBRARY, DVR = DETAILS['LIBRARY'], DETAILS['DVR']
FILMS, SHOWS = DETAILS['FILMS'], DETAILS['SHOWS']
MOVIE, OTHER, SERIES = DETAILS['MOVIE'], DETAILS['SIMILAR'], DETAILS['SERIES']
DENIED_LIBRARY, DENIED_MOVIE = 'Restricted Films', 'Restricted Harbor Film'
VIEWER = 'parent-collections-viewer'
MOVIE_BOX, SHARED_BOX = 'Harbor Movie Collection', 'Harbor Mixed Collection'
OTHER_BOX, DENIED_BOX = 'Unrelated Harbor Collection', 'Restricted Harbor Collection'
IMAGE = 'ghcr.io/jellyfin/jellyfin:12.4'
LABEL = 'org.moonfin.fixture=iphone-parent-collections'
UNIT = 'MoonfinNativeTests/TitleReviewTests/testJellyfinParentCollectionsScopeAndPaging'
UI = ('MoonfinNativeUITests/JellyfinParentCollectionsUITests/'
      'testStockJellyfinDetailsShowsExactParentCollectionsAndHonorsVisibility')


def seed_media(root):
    DETAILS['media'](root)
    folder = root / 'media' / 'denied' / DENIED_MOVIE
    folder.mkdir(parents=True)
    shutil.copyfile(root / 'sample.mp4', folder / (DENIED_MOVIE + '.mp4'))
    (folder / (DENIED_MOVIE + '.nfo')).write_text(f'<movie><title>{DENIED_MOVIE}</title></movie>')
    entries = [
        (root / 'media' / 'films' / MOVIE / (MOVIE + '.nfo'), 'movie', '2021-05-04'),
        (root / 'media' / 'films' / OTHER / (OTHER + '.nfo'), 'movie', '2023-01-09'),
        (root / 'media' / 'shows' / SERIES / 'tvshow.nfo', 'tvshow', '2019-06-02'),
    ]
    for path, kind, premiere in entries:
        path.write_text(path.read_text().replace(f'</{kind}>', f'<premiered>{premiere}</premiered></{kind}>'))


def item_page(client, viewer, **params):
    return client.request(f'/Users/{viewer}/Items?' + urlencode(params))


def item_ids(page):
    return [item['Id'] for item in page['Items']]


def seed(origin):
    admin = DVR['Jellyfin'](origin)
    administrator = DVR['initialize_server'](admin, secrets.token_urlsafe(18))
    version = admin.request('/System/Info/Public')['Version']
    assert version.startswith('12.4')
    admin.add_library(FILMS, 'movies', '/media/films')
    admin.add_library(SHOWS, 'tvshows', '/media/shows')
    admin.add_library(DENIED_LIBRARY, 'movies', '/media/denied')
    admin.request('/Library/Refresh', 'POST')
    expected = {MOVIE, OTHER, SERIES, DENIED_MOVIE}
    for _ in range(60):
        page = item_page(admin, administrator, Recursive='true', IncludeItemTypes='Movie,Series', Fields='PremiereDate')
        titles = {item['Name']: item for item in page['Items']}
        if expected <= titles.keys() and all(titles[name].get('PremiereDate') for name in (MOVIE, OTHER, SERIES)):
            break
        sleep(1)
    else:
        raise ValueError('Stock server did not index the exact catalog metadata.')
    ids = {name: titles[name]['Id'] for name in expected}
    specs = [
        (MOVIE_BOX, [ids[MOVIE], ids[OTHER]]),
        (SHARED_BOX, [ids[MOVIE], ids[SERIES], ids[DENIED_MOVIE]]),
        (OTHER_BOX, [ids[OTHER]]),
        (DENIED_BOX, [ids[DENIED_MOVIE]]),
    ]
    collections = LIBRARY['seed_exact_collections'](admin, admin, administrator, specs)
    views = {item['Name']: item['Id'] for item in admin.request(f'/Users/{administrator}/Views')['Items']}
    boxes_view, = [item['Id'] for item in admin.request(f'/Users/{administrator}/Views')['Items']
                   if item.get('CollectionType') == 'boxsets']
    password = secrets.token_urlsafe(18)
    account = admin.request('/Users/New', 'POST', {'Name':VIEWER, 'Password':password})
    viewer_id = account['Id']
    policy = account['Policy']
    policy.update(EnableAllFolders=False, EnabledFolders=[views[FILMS], views[SHOWS], boxes_view])
    admin.request(f'/Users/{viewer_id}/Policy', 'POST', policy)
    viewer = DVR['Jellyfin'](origin)
    login = viewer.request('/Users/AuthenticateByName', 'POST', {'Username':VIEWER,'Pw':password})
    assert not login['User']['Policy']['IsAdministrator']
    viewer.authorization += f', Token="{login["AccessToken"]}"'
    ids_of_boxes = {name: item[0] for name, item in collections.items()}
    return viewer, password, dict(version=version, viewer=viewer_id, movie=ids[MOVIE], other=ids[OTHER],
                                  series=ids[SERIES], denied=ids[DENIED_MOVIE], collections=ids_of_boxes,
                                  moviesLibrary=views[FILMS], seriesLibrary=views[SHOWS], boxesLibrary=boxes_view)


def probe(viewer, stock):
    viewer_id, boxes = stock['viewer'], stock['collections']
    lists = {}
    for label, params in [('global', {}), ('collectionsView', {'ParentId':stock['boxesLibrary']})]:
        listed = item_page(viewer, viewer_id, Recursive='true', IncludeItemTypes='BoxSet', SortBy='SortName',
                           EnableTotalRecordCount='true', **params)
        first = item_page(viewer, viewer_id, Recursive='true', IncludeItemTypes='BoxSet', SortBy='SortName',
                          EnableTotalRecordCount='true', StartIndex=0, Limit=1, **params)
        lists[label] = dict(ids=item_ids(listed), first=item_ids(first), total=first['TotalRecordCount'])
    def allow_denial(call):
        try:
            return call()
        except RuntimeError as error:
            status = re.search(r'HTTP (401|403|404)$', str(error))
            if status:
                return {'status':int(status[1])}
            raise

    memberships = {}
    for label, collection in boxes.items():
        direct = allow_denial(lambda: item_page(viewer, viewer_id, ParentId=collection, Recursive='false',
                                                SortBy='PremiereDate,SortName', SortOrder='Ascending',
                                                EnableTotalRecordCount='true'))
        memberships[label] = direct if 'status' in direct else dict(
            items=item_ids(direct), names=[item['Name'] for item in direct['Items']],
            types=[item['Type'] for item in direct['Items']])
    ancestors = {}
    for type_key in ('movie','series'):
        rows = viewer.request(f'/Items/{stock[type_key]}/Ancestors?UserId={viewer_id}')
        ancestors[type_key] = [row['Id'] for row in rows if row['Type']=='BoxSet']
    denial = allow_denial(lambda: viewer.request(f'/Users/{viewer_id}/Items/{stock["denied"]}'))
    visible = {boxes[MOVIE_BOX], boxes[SHARED_BOX], boxes[OTHER_BOX]}
    assert set(lists['global']['ids']) == visible
    assert memberships[MOVIE_BOX]['items'] == [stock['movie'], stock['other']]
    assert memberships[SHARED_BOX]['items'] == [stock['series'], stock['movie']]
    assert memberships[OTHER_BOX]['items'] == [stock['other']]
    assert memberships[DENIED_BOX].get('status') in {401,403,404}
    assert denial.get('status') in {401,403,404}
    return dict(stock=stock, candidateBoxSets=lists, directMembership=memberships,
                parentBoxSetAncestors=ancestors, deniedItem=denial)


class Relay(LIBRARY['LibraryRelay']):
    def catalog_rejection(self, path, query):
        return None

    def observe_response(self, path, query, body, status):
        with self.server.lock:
            selected_box = query.get('parentid') in self.server.stock['collections'].values()
            collection_search = 'boxset' in query.get('includeitemtypes','').lower().split(',')
            if path.endswith('/Items') and (selected_box or collection_search):
                self.server.receipt['reads'].append(self.path)
                self.server.receipt['wrongViewer'] += not self.is_viewer(path)
            if path.endswith('/PlaybackInfo') or path.startswith('/Sessions/Playing'):
                self.server.receipt['transport'].append(path)
            if self.command not in ('GET','HEAD') and path not in {
                '/Users/AuthenticateByName', '/Sessions/Capabilities', '/Sessions/Capabilities/Full',
            }:
                self.server.receipt['writes'].append(path)


def signed_run(args, origin, stock, contract, password):
    with ThreadingHTTPServer(('127.0.0.1',0), Relay) as relay:
        relay.upstream = urlsplit(origin)
        relay.viewer_id = stock['viewer']
        relay.stock = stock
        relay.lock = Lock()
        relay.released = Event()
        relay.tokens = set()
        relay.fixture_key = secrets.token_urlsafe(24)
        relay.receipt = dict(reads=[], wrongViewer=0, transport=[], writes=[])
        thread = Thread(target=relay.serve_forever, daemon=True)
        thread.start()
        data = dict(URL=f'http://127.0.0.1:{relay.server_port}', USER=VIEWER, PASSWORD=password,
                    KEY=relay.fixture_key, STOCK=json.dumps(stock))
        env = dict(os.environ, **{'TEST_RUNNER_MOONFIN_JELLYFIN_PARENT_COLLECTIONS_'+key:value for key,value in data.items()})
        selectors = [UI] if args.ui_only else [UNIT, UI]
        try:
            subprocess.run(['xcodebuild','test','-project',str(NATIVE/'MoonfinNative.xcodeproj'),
                            '-scheme','MoonfinNative','-destination','id='+args.device,
                            '-derivedDataPath',str(args.derived_data),'-jobs','3',
                            '-parallel-testing-enabled','NO','CODE_SIGN_IDENTITY=-','COMPILER_INDEX_STORE_ENABLE=NO',
                            *['-only-testing:'+selector for selector in selectors],
                            '-resultBundlePath',str(args.result_bundle)], check=True, env=env)
            result = json.loads(subprocess.check_output(['xcrun','xcresulttool','get','test-results','summary',
                                                         '--path',str(args.result_bundle)]))
            assert (result['passedTests'],result['failedTests'],result['skippedTests']) == (len(selectors),0,0)
            assert not relay.receipt['wrongViewer'] and not relay.receipt['transport'] and not relay.receipt['writes']
        finally:
            relay.shutdown()
            thread.join()
            args.receipt.write_text(json.dumps({**contract, **relay.receipt}, indent=2)+'\n')


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('device', nargs='?')
    parser.add_argument('--receipt', required=True, type=Path)
    parser.add_argument('--derived-data', type=Path)
    parser.add_argument('--result-bundle', type=Path)
    parser.add_argument('--ui-only', action='store_true')
    args=parser.parse_args()
    if args.device and (args.derived_data is None or args.result_bundle is None or args.result_bundle.exists()):
        parser.error('Supply derived data and a fresh result bundle for the signed iPhone workflow.')
    with TemporaryDirectory(prefix='moonfin-stock-iphone-parent-collections-') as directory:
        root=Path(directory)
        seed_media(root)
        (root/'config').mkdir()
        container=subprocess.check_output([
            'docker','run','--rm','--detach','--publish','127.0.0.1::8096','--label',LABEL,
            '--mount',f'type=bind,source={root / "config"},target=/config',
            '--mount',f'type=bind,source={root / "media"},target=/media,readonly',IMAGE,
        ],text=True).strip()
        try:
            origin='http://'+subprocess.check_output(['docker','port',container,'8096/tcp'],text=True).strip()
            viewer, password, stock = seed(origin)
            contract = probe(viewer, stock)
            if args.device:
                signed_run(args, origin, stock, contract, password)
            else:
                args.receipt.write_text(json.dumps(contract,indent=2)+'\n')
        finally:
            subprocess.run(['docker','stop',container],stdout=subprocess.DEVNULL,check=True)


if __name__=='__main__':
    main()
