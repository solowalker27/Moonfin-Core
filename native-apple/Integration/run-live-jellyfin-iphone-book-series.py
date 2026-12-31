#!/usr/bin/env python3
"""Verify Books Series against authored books on a disposable stock Jellyfin."""

import argparse
from base64 import b64decode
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
from urllib.parse import parse_qs, urlencode, urlsplit
from xml.sax.saxutils import escape
from zipfile import ZipFile

NATIVE = Path(__file__).resolve().parents[1]
LIBRARY = runpy.run_path(str(NATIVE / 'Integration/run-live-jellyfin-library-browse-search.py'))
DVR = LIBRARY['DVR']
IMAGE = 'ghcr.io/jellyfin/jellyfin:12.4'
VIEWER = 'ordinary-series-books'
OWN = 'Ordinary Books'
PRIVATE = 'Private Book Archives'
TEST = ('MoonfinNativeUITests/CompressedComicReaderUITests/'
        'testStockJellyfinBooksSeriesAndAuthorizedFolderGrouping')
UNIT = ('MoonfinNativeTests/LibraryBrowsingPreferencesTests/'
        'testJellyfinBookSeriesUsesAuthorizedFoldersAndOrdersExactMembers')
PIXEL = b64decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+9sB8AAAAASUVORK5CYII=')
PAPER = ['Zulu Metadata Chapter', 'Alpha Metadata Chapter', 'Metadata Afterword']
HARBOR = ['Zulu Harbor Issue', 'Alpha Harbor Issue']
FOOTNOTES = ['First Footnote', 'Second Footnote']
DENIED = 'Withheld Paper Skies Chapter'
STANDALONE = [f'Middle Standalone Book {position:02}' for position in range(1, 56)]


def write_comic(root, folder, title, series, number):
    path = root / folder / (title + '.cbz')
    path.parent.mkdir(parents=True, exist_ok=True)
    number_tag = f'<Number>{number}</Number>' if number is not None else ''
    metadata = f'<ComicInfo><Title>{escape(title)}</Title><Series>{escape(series)}</Series>{number_tag}</ComicInfo>'
    with ZipFile(path, 'w') as archive:
        archive.writestr('0001.png', PIXEL)
        archive.writestr('ComicInfo.xml', metadata)


def prepare_media(root):
    owned = root / 'books'
    for name, number in zip(PAPER, (2, 10, None)):
        write_comic(owned, '', name, 'Paper Skies', number)
    for name, series, number in zip(HARBOR, ('Harbor East', 'Harbor West'), (2, 10)):
        write_comic(owned, 'Fiction/Harbor Cases', name, series, number)
    for name, series, number in zip(FOOTNOTES, ('Notes East', 'Notes West'), (1, 2)):
        write_comic(owned, 'Fiction/Harbor Cases/Footnotes', name, series, number)
    write_comic(owned, '', 'Loose One', 'Loose East', 1)
    write_comic(owned, '', 'Loose Two', 'Loose West', 2)
    for name in STANDALONE:
        write_comic(owned, '', name, name, 1)
    write_comic(root / 'private', 'Protected Comics', DENIED, 'Paper Skies', 1)


def seed(origin):
    admin = DVR['Jellyfin'](origin)
    admin_id = DVR['initialize_server'](admin, secrets.token_urlsafe(18))
    version = admin.request('/System/Info/Public')['Version']
    assert version.startswith('12.4'), version
    admin.add_library(OWN, 'books', '/media/books')
    admin.add_library(PRIVATE, 'books', '/media/private')
    libraries = {row['Name']: row['Id'] for row in admin.request(f'/Users/{admin_id}/Views')['Items']}
    owner, other = libraries[OWN], libraries[PRIVATE]
    password = secrets.token_urlsafe(18)
    account = admin.request('/Users/New', 'POST', {'Name': VIEWER, 'Password': password})
    policy = account['Policy']
    policy.update(EnableAllFolders=False, EnabledFolders=[owner])
    admin.request(f'/Users/{account["Id"]}/Policy', 'POST', policy)
    client = DVR['Jellyfin'](origin)
    login = client.request('/Users/AuthenticateByName', 'POST', {'Username': VIEWER, 'Pw': password})
    user = login['User']['Id']
    assert not login['User']['Policy']['IsAdministrator']
    client.authorization += f', Token="{login["AccessToken"]}"'
    admin.request('/Library/Refresh', 'POST')

    def page(server, viewer, library, types):
        query = urlencode({'ParentId': library, 'Recursive': 'true', 'IncludeItemTypes': types,
                           'Fields': 'SeriesName,ParentId', 'Limit': '100', 'EnableTotalRecordCount': 'true'})
        return server.request(f'/Users/{viewer}/Items?{query}')

    expected = {*PAPER, *HARBOR, *FOOTNOTES, *STANDALONE, 'Loose One', 'Loose Two'}
    for _ in range(45):
        owned = {item['Name']: item for item in page(client, user, owner, 'Book,AudioBook')['Items']}
        private = page(admin, admin_id, other, 'Book,AudioBook')['Items']
        if (set(owned) == expected and len(private) == 1
                and [owned[name].get('SeriesName') for name in PAPER] == ['Paper Skies'] * 3
                and [owned[name].get('IndexNumber') for name in PAPER] == [2, 10, None]
                and [owned[name].get('SeriesName') for name in HARBOR] == ['Harbor East', 'Harbor West']
                and private[0].get('SeriesName') == 'Paper Skies'):
            break
        sleep(1)
    else:
        pending = {name: (item.get('SeriesName'), item.get('IndexNumber')) for name, item in owned.items()
                   if name in {*PAPER, *HARBOR}}
        raise ValueError(f'Stock did not finish indexing the authored metadata: {pending}')

    folder = {item['Name']: item for item in page(client, user, owner, 'Folder')['Items']}
    assert all(owned[name]['ParentId'] == folder['Harbor Cases']['Id'] for name in HARBOR)
    assert all(owned[name]['ParentId'] == folder['Footnotes']['Id'] for name in FOOTNOTES)
    assert folder['Footnotes']['ParentId'] == folder['Harbor Cases']['Id']
    assert owned['Loose One']['ParentId'] == folder['books']['Id']
    assert [owned[name]['SeriesName'] for name in PAPER] == ['Paper Skies'] * 3
    assert [owned[name].get('IndexNumber') for name in PAPER] == [2, 10, None]
    assert [owned[name]['SeriesName'] for name in HARBOR] == ['Harbor East', 'Harbor West']
    assert private[0]['Name'] == DENIED and private[0]['SeriesName'] == 'Paper Skies'
    assert {row['Id'] for row in client.request(f'/Users/{user}/Views?IncludeHidden=true')['Items']} == {owner}
    try:
        outside = page(client, user, other, 'Book,AudioBook')['Items']
    except RuntimeError as error:
        assert str(error).endswith((' 401', ' 403', ' 404')), error
    else:
        assert not outside
    stock = dict(version=version, viewer=user, library=owner, other=other, denied=private[0]['Id'],
                 paper=[owned[name]['Id'] for name in PAPER], harbor=[owned[name]['Id'] for name in HARBOR],
                 footnotes=[owned[name]['Id'] for name in FOOTNOTES], loose=owned['Loose One']['Id'])
    return stock, password


class Relay(LIBRARY['LibraryRelay']):
    def exchange(self):
        route = urlsplit(self.path)
        if route.path == '/fixture/book-series/folders-unavailable':
            if self.command != 'POST' or self.headers.get('X-Moonfin-Fixture-Key') != self.server.fixture_key:
                return self.reply(404)
            self.server.folders_unavailable.set()
            return self.reply(204)
        if self.server.folders_unavailable.is_set():
            query = {key.lower(): value[0] for key, value in parse_qs(route.query).items()}
            if route.path.endswith('/Items') and query.get('includeitemtypes') == 'Folder' and 'ParentId' in query.get('fields', '').split(','):
                allowed = self.record_series_read(route.path, query, incomplete=True)
                return self.reply(200, b'{"Items":[],"TotalRecordCount":1}') if allowed else self.reply(403)
        return super().exchange()

    def catalog_rejection(self, path, query):
        fields = set(query.get('fields', '').split(','))
        kinds = query.get('includeitemtypes', '')
        series_query = path.endswith('/Items') and fields.intersection(('SeriesName', 'ParentId')) and kinds in {'Book,AudioBook', 'Folder'}
        if not series_query:
            return None
        return None if self.record_series_read(path, query) else 403

    def record_series_read(self, path, query, incomplete=False):
        allowed = self.is_viewer(path) and query.get('parentid') == self.server.stock['library'] and query.get('recursive') == 'true'
        with self.server.lock:
            self.server.receipt['seriesReads'].append(dict(kinds=query['includeitemtypes'], allowed=bool(allowed),
                                                          incomplete=incomplete, offset=int(query.get('startindex', '0')),
                                                          limit=int(query.get('limit', '0'))))
        return bool(allowed)

    def observe_response(self, path, query, body, status):
        parts = path.split('/')
        stock = self.server.stock
        leaf = parts[-1]
        exact = {*stock['paper'], *stock['harbor'], *stock['footnotes'], stock['denied'], stock['loose']}
        with self.server.lock:
            if self.command == 'GET' and leaf in exact and 'Items' in parts:
                token = re.search(r'\bToken="([^"]+)"', self.headers.get('Authorization', ''))
                self.server.receipt['details'].append(dict(id=leaf, status=status,
                                                           viewer=bool(token and token[1] in self.server.tokens)))
            if leaf == 'PlaybackInfo' or path.startswith('/Sessions/Playing') or leaf == 'Download':
                self.server.receipt['transport'].append(path)
            if self.command not in ('GET', 'HEAD') and (any(title in parts for title in exact) or path.startswith('/UserItems/')):
                self.server.receipt['bookMutations'].append(path)

    do_GET = exchange
    do_POST = exchange
    do_DELETE = exchange


def run(args):
    with TemporaryDirectory(prefix='moonfin-stock-books-series-') as directory:
        root = Path(directory)
        prepare_media(root / 'media')
        (root / 'config').mkdir()
        container = subprocess.check_output([
            'docker', 'run', '--rm', '--detach', '--publish', '127.0.0.1::8096',
            '--label', 'org.moonfin.fixture=iphone-stock-books-series',
            '--mount', f'type=bind,source={root / "config"},target=/config',
            '--mount', f'type=bind,source={root / "media"},target=/media,readonly', IMAGE,
        ], text=True).strip()
        try:
            origin = 'http://' + subprocess.check_output(['docker', 'port', container,'8096/tcp'], text=True).strip()
            stock, password = seed(origin)
            with ThreadingHTTPServer(('127.0.0.1', 0), Relay) as relay:
                relay.upstream = urlsplit(origin)
                relay.viewer_id = stock['viewer']
                relay.stock = stock
                relay.lock = Lock()
                relay.released = Event()
                relay.folders_unavailable = Event()
                relay.tokens = set()
                relay.fixture_key = secrets.token_urlsafe(24)
                relay.receipt = dict(seriesReads=[], details=[], transport=[], bookMutations=[])
                thread = Thread(target=relay.serve_forever, daemon=True)
                thread.start()
                env = dict(os.environ, **{'TEST_RUNNER_MOONFIN_JELLYFIN_BOOK_SERIES_' + key: value for key, value in {
                    'URL': f'http://127.0.0.1:{relay.server_port}', 'USER': VIEWER, 'PASSWORD': password,
                    'KEY': relay.fixture_key, 'STOCK': json.dumps(stock),
                }.items()})
                tests = [TEST] if args.ui_only else [UNIT, TEST]
                try:
                    subprocess.run([
                        'xcodebuild', 'test', '-project', str(NATIVE / 'MoonfinNative.xcodeproj'), '-scheme', 'MoonfinNative',
                        '-destination', 'id=' + args.device, '-derivedDataPath', str(args.derived_data), '-jobs', '3',
                        '-parallel-testing-enabled', 'NO', 'CODE_SIGN_IDENTITY=-', 'COMPILER_INDEX_STORE_ENABLE=NO',
                        *['-only-testing:' + test for test in tests], '-resultBundlePath', str(args.result_bundle),
                    ], env=env, check=True)
                    result = json.loads(subprocess.check_output([
                        'xcrun', 'xcresulttool', 'get', 'test-results', 'summary', '--path', str(args.result_bundle),
                    ]))
                    assert (result['passedTests'], result['failedTests'], result['skippedTests']) == (len(tests), 0, 0)
                    reads = relay.receipt['seriesReads']
                    assert reads and all(read['allowed'] and read['limit'] == 60 for read in reads)
                    assert {read['offset'] for read in reads if read['kinds'] == 'Book,AudioBook'} == {0, 60}
                    assert any(read['kinds'] == 'Folder' and not read['incomplete'] for read in reads)
                    assert any(read['kinds'] == 'Folder' and read['incomplete'] for read in reads)
                    details = relay.receipt['details']
                    assert {read['id'] for read in details} == {stock['paper'][0], stock['harbor'][0]}
                    assert all(read['viewer'] and read['status'] == 200 for read in details)
                    assert not relay.receipt['transport'] and not relay.receipt['bookMutations']
                finally:
                    relay.shutdown()
                    thread.join()
                    args.receipt.write_text(json.dumps({'stock': stock, **relay.receipt}, indent=2) + '\n')
        finally:
            subprocess.run(['docker', 'stop', container], stdout=subprocess.DEVNULL, check=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('device')
    parser.add_argument('--derived-data', required=True, type=Path)
    parser.add_argument('--result-bundle', required=True, type=Path)
    parser.add_argument('--receipt', required=True, type=Path)
    parser.add_argument('--ui-only', action='store_true', help='Retain an existing signed grouping planner result.')
    args = parser.parse_args()
    if args.result_bundle.exists():
        parser.error('Use a new signed bundle.')
    run(args)


if __name__ == '__main__':
    main()
