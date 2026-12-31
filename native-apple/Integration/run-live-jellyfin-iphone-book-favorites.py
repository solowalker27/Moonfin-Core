#!/usr/bin/env python3
"""Verify native Books Library Favorites on a disposable stock Jellyfin library."""

import argparse
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import re
import runpy
import secrets
import subprocess
from tempfile import TemporaryDirectory
from threading import Event, Lock, Thread
from time import sleep
from urllib.parse import urlencode, urlsplit

NATIVE = Path(__file__).resolve().parents[1]
BOOKS = runpy.run_path(str(NATIVE / 'Integration/run-live-jellyfin-tvos-books.py'))
SERIES = runpy.run_path(str(NATIVE / 'Integration/run-live-jellyfin-iphone-book-series.py'))
IMAGE = BOOKS['IMAGE']
VIEWER = BOOKS['VIEWER']
COMIC = 'Wind Atlas Comic'
PEER = 'Peer Only Comic'
FILLER = [f'Atlas Chapter {number:02}' for number in range(1, 61)]
TV_FILLER = [f'Tide Volume {number:02}' for number in range(1, 61)]
PEER_VIEWER = 'peer-book-favorites'
TV_SEED = 'MoonfinNativeTVTests/LiveTVChannelPickerTests/testSeedAppleTVStockHomeAccountViewers'
TV_UI = ('MoonfinNativeTVUITests/CompressedComicReaderUITests/'
         'testAppleTVStockJellyfinBookFavoritesKeepViewerLibraryFormatAndSiriFocus')
UI = ('MoonfinNativeUITests/CompressedComicReaderUITests/'
      'testStockJellyfinBookFavoritesAreScopedByViewerLibraryAndFormat')


def seed(origin, filler=FILLER):
    dvr = BOOKS['DVR']
    admin = dvr['Jellyfin'](origin)
    administrator = dvr['initialize_server'](admin, secrets.token_urlsafe(18))
    version = admin.request('/System/Info/Public')['Version']
    assert version.startswith('12.4'), version
    admin.add_library(BOOKS['OWNED_LIBRARY'], 'books', '/media/books')
    admin.add_library(BOOKS['PRIVATE_LIBRARY'], 'books', '/media/private')
    views = {row['Name']: row['Id'] for row in admin.request(f'/Users/{administrator}/Views')['Items']}
    owned, private = views[BOOKS['OWNED_LIBRARY']], views[BOOKS['PRIVATE_LIBRARY']]

    def ordinary(name, authorized):
        password = secrets.token_urlsafe(18)
        user = admin.request('/Users/New', 'POST', {'Name':name, 'Password':password})
        policy = user['Policy']
        policy.update(EnableAllFolders=False, EnabledFolders=authorized)
        admin.request(f'/Users/{user["Id"]}/Policy', 'POST', policy)
        client = dvr['Jellyfin'](origin)
        auth = client.request('/Users/AuthenticateByName', 'POST', {'Username':name, 'Pw':password})
        assert auth['User']['Id'] == user['Id'] and not auth['User']['Policy']['IsAdministrator']
        client.authorization += f', Token="{auth["AccessToken"]}"'
        assert {row['Id'] for row in client.request(f'/Users/{user["Id"]}/Views')['Items']} == set(authorized)
        return client, user['Id'], password

    viewer, viewer_id, password = ordinary(VIEWER, [owned])
    peer, peer_id, peer_password = ordinary(PEER_VIEWER, [owned, private])
    admin.request('/Library/Refresh', 'POST')

    def page(client, user, library, start=0, favorite=False, limit=60):
        query = dict(ParentId=library, Recursive='true', IncludeItemTypes='Book,AudioBook', Fields='Path,MediaSources',
                     EnableTotalRecordCount='true', SortBy='SortName', SortOrder='Ascending', StartIndex=start, Limit=limit)
        if favorite:
            query.update(IsFavorite='true', EnableUserData='true')
        return client.request(f'/Users/{user}/Items?{urlencode(query)}')

    names = set(filler + [BOOKS['BOOK'], BOOKS['AUDIOBOOK'], COMIC, PEER])
    for _ in range(45):
        rows = {row['Name']:row for row in page(viewer, viewer_id, owned, limit=100)['Items']}
        foreign = page(peer, peer_id, private)['Items']
        if set(rows) == names and len(foreign) == 1:
            break
        sleep(1)
    else:
        raise ValueError('Stock Jellyfin did not index the exact authored Books fixture.')
    decoy, = foreign
    assert decoy['Name'] == BOOKS['BOOK'] and decoy['Id'] != rows[BOOKS['BOOK']]['Id']
    expected_ids = {row['Id'] for name, row in rows.items() if name != PEER}
    for id in sorted(expected_ids):
        viewer.request(f'/UserFavoriteItems/{id}', 'POST')
    for id in (rows[PEER]['Id'], decoy['Id']):
        peer.request(f'/UserFavoriteItems/{id}', 'POST')

    first = page(viewer, viewer_id, owned, favorite=True)
    second = page(viewer, viewer_id, owned, start=60, favorite=True)
    observed = first['Items'] + second['Items']
    total = len(expected_ids)
    assert first['TotalRecordCount'] == second['TotalRecordCount'] == total
    assert [len(first['Items']), len(second['Items'])] == [60, 3]
    assert len(observed) == total and {row['Id'] for row in observed} == expected_ids
    assert all(row['UserData']['IsFavorite'] for row in observed)
    peer_own = page(peer, peer_id, owned, favorite=True)['Items']
    peer_foreign = page(peer, peer_id, private, favorite=True)['Items']
    assert [row['Id'] for row in peer_own] == [rows[PEER]['Id']]
    assert [row['Id'] for row in peer_foreign] == [decoy['Id']]
    try:
        assert not page(viewer, viewer_id, private, favorite=True)['Items']
    except RuntimeError as error:
        assert str(error).endswith(('HTTP 401', 'HTTP 403', 'HTTP 404')), error
    stock = dict(version=version, viewer=viewer_id, peer=peer_id, library=owned, libraryName=BOOKS['OWNED_LIBRARY'],
                 privateLibrary=private, privateLibraryName=BOOKS['PRIVATE_LIBRARY'], privateBook=decoy['Id'], peerComic=rows[PEER]['Id'])
    summary = []
    late_ids = {row['Id'] for row in second['Items']}
    for label, name, kind, suffix in (
        ('book', BOOKS['BOOK'], 'Book', '.epub'),
        ('audiobook', BOOKS['AUDIOBOOK'], 'AudioBook', '.m4b'),
        ('comic', COMIC, 'Book', '.cbz'),
    ):
        row = rows[name]
        assert row['Type'] == kind and Path(row['Path']).suffix.lower() == suffix
        stock[label] = row['Id']
        summary.append(dict(name=name, type=kind, pathExtension=suffix, id=row['Id'], favorite=True, offset=60 if row['Id'] in late_ids else 0))
    assert any(title['offset'] == 60 for title in summary), [row['Name'] for row in second['Items']]
    return stock, password, peer_password, dict(formats=summary, total=total, counts=[60, 3], peer=peer_id, privateLibrary=private,
                                 peerFavorite=peer_own[0]['Id'], foreignFavorite=peer_foreign[0]['Id'])


class Relay(BOOKS['LIBRARY']['LibraryRelay']):
    do_DELETE = BOOKS['LIBRARY']['LibraryRelay'].exchange

    def viewer_id(self, path):
        token = re.search(r'\bToken="([^"]+)"', self.headers.get('Authorization', ''))
        if not token:
            return None
        if self.server.tv:
            expected = self.server.viewer_tokens.get(token[1])
        else:
            expected = self.server.stock['viewer'] if token[1] in self.server.tokens else None
        return expected if expected and path.startswith(f'/Users/{expected}/Items') else None

    def reply(self, status, body=b'', content_type='application/json', headers=None):
        if self.server.tv and self.path == '/Users/AuthenticateByName' and status == 200:
            login = json.loads(body)
            user = login['User']
            if user['Id'] in (self.server.stock['viewer'], self.server.stock['peer']) and not user['Policy']['IsAdministrator']:
                with self.server.lock:
                    self.server.viewer_tokens[login['AccessToken']] = user['Id']
        return super().reply(status, body, content_type, headers)

    def catalog_rejection(self, path, query):
        if query.get('isfavorite') != 'true' or query.get('includeitemtypes') != 'Book,AudioBook':
            return None
        stock = self.server.stock
        viewer = self.viewer_id(path)
        library = query.get('parentid')
        authorized = (viewer is not None and (library == stock['library'] or
                      self.server.tv and viewer == stock['peer'] and library == stock['privateLibrary'])
                      and query.get('recursive') == query.get('enableuserdata') == 'true'
                      and query.get('fields') == 'Path,MediaSources' and query.get('sortby') == 'SortName'
                      and query.get('sortorder') == 'Ascending')
        with self.server.lock:
            self.server.receipt['formatPages'].append(dict(authorized=bool(authorized), offset=query.get('startindex'),
                                                          limit=query.get('limit'), fields=query['fields'],
                                                          library=library, viewerID=viewer))
        return None if authorized else 403

    def observe_response(self, path, query, body, status):
        stock = self.server.stock
        parts = path.split('/')
        leaf = parts[-1]
        titles = {stock['book'], stock['comic'], stock['audiobook'], stock['privateBook'], stock['peerComic']}
        with self.server.lock:
            if leaf in titles and 'Items' in parts and self.command == 'GET':
                viewer = self.viewer_id(path)
                self.server.receipt['details'].append(dict(id=leaf, status=status, viewer=viewer is not None, viewerID=viewer))
            if leaf.lower() in {'playbackinfo','download','file','document'} or path.startswith(('/Sessions/Playing','/Audio/','/Videos/','/Books/')):
                self.server.receipt['mediaReads'].append(path)
            if self.command not in {'GET','HEAD'} and (titles.intersection(parts) or path.startswith('/UserItems/')):
                self.server.receipt['mutations'].append(path)


def run(args):
    platform = 'tv' if args.tv else 'iphone'
    with TemporaryDirectory(prefix=f'moonfin-stock-{platform}-books-favorites-') as directory:
        root = Path(directory)
        BOOKS['prepare_media'](root / 'media')
        SERIES['write_comic'](root / 'media' / 'books', 'Field Comics', COMIC, 'Mapmakers', 1)
        fillers = TV_FILLER if args.tv else FILLER
        SERIES['write_comic'](root / 'media' / 'books', '', PEER, PEER, 1)
        if args.tv:
            write_book = BOOKS['write_book']
            original_title = write_book.__globals__['BOOK']
            try:
                for name in fillers:
                    write_book.__globals__['BOOK'] = name
                    write_book(root / 'media' / 'books' / f'{name}.epub')
            finally:
                write_book.__globals__['BOOK'] = original_title
        else:
            for name in fillers:
                SERIES['write_comic'](root / 'media' / 'books', '', name, name, 1)
        (root / 'config').mkdir()
        container = subprocess.check_output([
            'docker','run','--rm','--detach','--publish','127.0.0.1::8096','--label',f'org.moonfin.fixture={platform}-stock-books-favorites',
            '--mount',f'type=bind,source={root / "config"},target=/config',
            '--mount',f'type=bind,source={root / "media"},target=/media,readonly',IMAGE,
        ], text=True).strip()
        try:
            origin = 'http://' + subprocess.check_output(['docker','port',container,'8096/tcp'], text=True).strip()
            resources = dict(container=container, temporary=str(root), stockPort=urlsplit(origin).port)
            print('Owned Books Favorites stock resources: ' + json.dumps(resources), flush=True)
            stock, password, peer_password, probe = seed(origin, fillers)
            if args.probe_only:
                args.receipt.write_text(json.dumps({'stock':stock, 'probe':probe}, indent=2) + '\n')
                return
            with ThreadingHTTPServer(('127.0.0.1', 0), Relay) as relay:
                resources['relayPort'] = relay.server_port
                print('Owned Books Favorites resources: ' + json.dumps(resources), flush=True)
                relay.upstream = urlsplit(origin)
                relay.tv = args.tv
                relay.viewer_tokens = {}
                relay.viewer_id = stock['viewer']
                relay.stock = stock
                relay.lock = Lock()
                relay.released = Event()
                relay.tokens = set()
                relay.fixture_key = secrets.token_urlsafe(24)
                relay.receipt = dict(formatPages=[], details=[], mediaReads=[], mutations=[])
                thread = Thread(target=relay.serve_forever, daemon=True)
                thread.start()
                address = f'http://127.0.0.1:{relay.server_port}'
                env = dict(os.environ, **{'TEST_RUNNER_MOONFIN_JELLYFIN_BOOK_FAVORITES_' + key: value for key,value in {
                    'URL':address, 'USER':VIEWER, 'PASSWORD':password, 'PEER':PEER_VIEWER,
                    'KEY':relay.fixture_key, 'STOCK':json.dumps(stock),
                }.items()})
                tests = [TV_SEED, TV_UI] if args.tv else [UI]
                scheme = 'MoonfinNativeTV' if args.tv else 'MoonfinNative'
                if args.tv:
                    env.update(TEST_RUNNER_MOONFIN_TV_HOME_ACCOUNT_URL=address,
                               TEST_RUNNER_MOONFIN_TV_HOME_ACCOUNT_EAST_NAME=VIEWER,
                               TEST_RUNNER_MOONFIN_TV_HOME_ACCOUNT_EAST_PASSWORD=password,
                               TEST_RUNNER_MOONFIN_TV_HOME_ACCOUNT_WEST_NAME=PEER_VIEWER,
                               TEST_RUNNER_MOONFIN_TV_HOME_ACCOUNT_WEST_PASSWORD=peer_password)
                try:
                    subprocess.run([
                        'xcodebuild','test','-project',str(NATIVE / 'MoonfinNative.xcodeproj'),'-scheme',scheme,
                        '-destination','id=' + args.device,'-derivedDataPath',str(args.derived_data),'-jobs','3',
                        '-parallel-testing-enabled','NO','CODE_SIGN_IDENTITY=-','COMPILER_INDEX_STORE_ENABLE=NO',
                        *['-only-testing:' + test for test in tests],'-resultBundlePath',str(args.result_bundle),
                    ], env=env, check=True)
                    result = json.loads(subprocess.check_output([
                        'xcrun','xcresulttool','get','test-results','summary','--path',str(args.result_bundle),
                    ]))
                    assert (result['passedTests'],result['failedTests'],result['skippedTests']) == (len(tests),0,0)
                    pages = relay.receipt['formatPages']
                    assert all(page['authorized'] and page['limit'] == '60' for page in pages), pages
                    assert [(page['viewerID'], page['library'], page['offset']) for page in pages] == [
                        (stock['viewer'], stock['library'], '0'), (stock['viewer'], stock['library'], '60'),
                        *([(stock['peer'], stock['library'], '0'), (stock['peer'], stock['privateLibrary'], '0')] if args.tv else []),
                    ], pages
                    details = relay.receipt['details']
                    assert all(read['viewer'] and read['status'] == 200 for read in details)
                    assert {(read['viewerID'], read['id']) for read in details} == (
                        {(stock['viewer'], stock[key]) for key in ('book','audiobook','comic')} |
                        ({(stock['peer'], stock[key]) for key in ('peerComic','privateBook')} if args.tv else set())
                    ), details
                    assert not relay.receipt['mediaReads'] and not relay.receipt['mutations'], relay.receipt
                finally:
                    relay.shutdown()
                    thread.join()
                    args.receipt.write_text(json.dumps({'stock':stock, 'probe':probe, 'resources':resources, **relay.receipt}, indent=2) + '\n')
        finally:
            subprocess.run(['docker','stop',container], stdout=subprocess.DEVNULL, check=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('device', nargs='?')
    parser.add_argument('--derived-data', type=Path)
    parser.add_argument('--result-bundle', type=Path)
    parser.add_argument('--receipt', required=True, type=Path)
    parser.add_argument('--probe-only', action='store_true')
    parser.add_argument('--tv', action='store_true')
    args = parser.parse_args()
    if not args.probe_only and (not args.device or args.derived_data is None or args.result_bundle is None or args.result_bundle.exists()):
        parser.error('The signed run needs a simulator, derived data path and a new result bundle.')
    run(args)


if __name__ == '__main__':
    main()
