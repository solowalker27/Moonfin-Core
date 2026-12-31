#!/usr/bin/env python3
"""Verify typed iPhone Books Titles on a disposable stock Jellyfin library."""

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
UNIT = ('MoonfinNativeTests/LibraryBrowsingPreferencesTests/'
        'testJellyfinBookTitlesClassifiesKnownFormatsWithoutChangingSeriesScope')
UI = ('MoonfinNativeUITests/CompressedComicReaderUITests/'
      'testStockJellyfinBooksTitlesFormatsKeepTheExactSelectedTitle')


def seed(origin):
    stock, password, viewer, _ = BOOKS['seed'](origin, False)
    query = urlencode({'ParentId': stock['library'], 'Recursive': 'true', 'IncludeItemTypes': 'Book,AudioBook',
                       'Fields': 'Path,MediaSources', 'EnableTotalRecordCount': 'true', 'Limit': '60'})
    for _ in range(30):
        response = viewer.request(f'/Users/{stock["viewer"]}/Items?{query}')
        rows = {item['Name']: item for item in response['Items']}
        if BOOKS['BOOK'] in rows and BOOKS['AUDIOBOOK'] in rows and COMIC in rows:
            break
        sleep(1)
    else:
        raise ValueError('Jellyfin did not index all three authored title formats.')
    assert response['TotalRecordCount'] == len(rows) == 3
    summary = []
    for label, name, kind, suffix in (
        ('book', BOOKS['BOOK'], 'Book', '.epub'),
        ('audiobook', BOOKS['AUDIOBOOK'], 'AudioBook', '.m4b'),
        ('comic', COMIC, 'Book', '.cbz'),
    ):
        row = rows[name]
        expected_path = Path(row['Path']).suffix.lower()
        assert row['Type'] == kind and expected_path == suffix, {key: row.get(key) for key in ('Name', 'Type', 'Container')}
        assert row['Id'] != stock['privateBook']
        if label in stock:
            assert row['Id'] == stock[label]
        stock[label] = row['Id']
        summary.append(dict(name=name, type=row['Type'], pathExtension=expected_path, container=row.get('Container'),
                            sourceContainers=[source.get('Container') for source in row.get('MediaSources', [])]))
    return stock, password, summary


class Relay(BOOKS['LIBRARY']['LibraryRelay']):
    do_DELETE = BOOKS['LIBRARY']['LibraryRelay'].exchange

    def catalog_rejection(self, path, query):
        if query.get('includeitemtypes') != 'Book,AudioBook' or not {'Path','MediaSources'} <= set(query.get('fields', '').split(',')):
            return None
        stock = self.server.stock
        authorized = self.is_viewer(path) and query.get('parentid') == stock['library'] and query.get('recursive') == 'true'
        with self.server.lock:
            self.server.receipt['formatPages'].append(dict(authorized=bool(authorized), offset=query.get('startindex'),
                                                          limit=query.get('limit'), fields=query['fields']))
        return None if authorized else 403

    def observe_response(self, path, query, body, status):
        stock = self.server.stock
        parts = path.split('/')
        leaf = parts[-1]
        titles = {stock['book'], stock['comic'], stock['audiobook'], stock['privateBook']}
        with self.server.lock:
            if leaf in titles and 'Items' in parts and self.command == 'GET':
                token = re.search(r'\bToken="([^"]+)"', self.headers.get('Authorization', ''))
                current = bool(token and token[1] in self.server.tokens and path.startswith(f'/Users/{stock["viewer"]}/'))
                self.server.receipt['details'].append(dict(id=leaf, status=status, viewer=current))
            if leaf.lower() in {'playbackinfo','download','file','document'} or path.startswith(('/Sessions/Playing','/Audio/','/Videos/','/Books/')):
                self.server.receipt['mediaReads'].append(path)
            if self.command not in {'GET','HEAD'} and (titles.intersection(parts) or path.startswith('/UserItems/')):
                self.server.receipt['mutations'].append(path)


def run(args):
    with TemporaryDirectory(prefix='moonfin-stock-books-titles-') as directory:
        root = Path(directory)
        BOOKS['prepare_media'](root / 'media')
        SERIES['write_comic'](root / 'media' / 'books', 'Field Comics', COMIC, 'Mapmakers', 1)
        (root / 'config').mkdir()
        container = subprocess.check_output([
            'docker','run','--rm','--detach','--publish','127.0.0.1::8096','--label','org.moonfin.fixture=iphone-stock-books-titles',
            '--mount',f'type=bind,source={root / "config"},target=/config',
            '--mount',f'type=bind,source={root / "media"},target=/media,readonly',IMAGE,
        ], text=True).strip()
        try:
            origin = 'http://' + subprocess.check_output(['docker','port',container,'8096/tcp'], text=True).strip()
            stock, password, formats = seed(origin)
            if args.probe_only:
                args.receipt.write_text(json.dumps(dict(version=stock['version'], formats=formats, ownView=True,
                                                       deniedControl=True, total=3), indent=2) + '\n')
                return
            with ThreadingHTTPServer(('127.0.0.1', 0), Relay) as relay:
                relay.upstream = urlsplit(origin)
                relay.viewer_id = stock['viewer']
                relay.stock = stock
                relay.lock = Lock()
                relay.released = Event()
                relay.tokens = set()
                relay.fixture_key = secrets.token_urlsafe(24)
                relay.receipt = dict(formatPages=[], details=[], mediaReads=[], mutations=[])
                thread = Thread(target=relay.serve_forever, daemon=True)
                thread.start()
                env = dict(os.environ, **{'TEST_RUNNER_MOONFIN_JELLYFIN_BOOK_TITLES_' + key: value for key,value in {
                    'URL':f'http://127.0.0.1:{relay.server_port}', 'USER':VIEWER, 'PASSWORD':password,
                    'STOCK':json.dumps(stock),
                }.items()})
                tests = [UI] if args.ui_only else [UNIT, UI]
                try:
                    subprocess.run([
                        'xcodebuild','test','-project',str(NATIVE / 'MoonfinNative.xcodeproj'),'-scheme','MoonfinNative',
                        '-destination','id=' + args.device,'-derivedDataPath',str(args.derived_data),'-jobs','3',
                        '-parallel-testing-enabled','NO','CODE_SIGN_IDENTITY=-','COMPILER_INDEX_STORE_ENABLE=NO',
                        *['-only-testing:' + test for test in tests],'-resultBundlePath',str(args.result_bundle),
                    ], env=env, check=True)
                    result = json.loads(subprocess.check_output([
                        'xcrun','xcresulttool','get','test-results','summary','--path',str(args.result_bundle),
                    ]))
                    assert (result['passedTests'],result['failedTests'],result['skippedTests']) == (len(tests),0,0)
                    pages = relay.receipt['formatPages']
                    assert len(pages) == 1 and pages[0]['authorized'] and pages[0]['offset'] == '0' and pages[0]['limit'] == '60', pages
                    details = relay.receipt['details']
                    assert {read['id'] for read in details} == {stock['book'],stock['audiobook'],stock['comic']}, details
                    assert all(read['viewer'] and read['status'] == 200 for read in details)
                    assert not relay.receipt['mediaReads'] and not relay.receipt['mutations'], relay.receipt
                finally:
                    relay.shutdown()
                    thread.join()
                    args.receipt.write_text(json.dumps({'stock':stock, 'formats':formats, **relay.receipt}, indent=2) + '\n')
        finally:
            subprocess.run(['docker','stop',container], stdout=subprocess.DEVNULL, check=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('device', nargs='?')
    parser.add_argument('--derived-data', type=Path)
    parser.add_argument('--result-bundle', type=Path)
    parser.add_argument('--receipt', required=True, type=Path)
    parser.add_argument('--probe-only', action='store_true')
    parser.add_argument('--ui-only', action='store_true', help='Retain the already signed format planner result.')
    args = parser.parse_args()
    if not args.probe_only and (not args.device or args.derived_data is None or args.result_bundle is None or args.result_bundle.exists()):
        parser.error('The signed run needs a simulator, derived data path and a new result bundle.')
    run(args)


if __name__ == '__main__':
    main()
