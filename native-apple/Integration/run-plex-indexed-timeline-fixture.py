"""Serve generated video previews from a disposable loopback Plex Media Server."""
import argparse
import os
import signal
from urllib.parse import urlsplit
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
from threading import Thread, Lock
import re
import shutil
import subprocess
import tempfile
import time
import uuid
from urllib.parse import urlencode

IMAGE = 'sha256:a19e49b18432058b13fef630ae2d42357da3b82f03db692246c236323c35cd95'
TITLE = 'Moonfin Indexed Preview Fixtures'
MOVIE = 'Moonfin Indexed Preview Fixture'
DEVICE = 'moonfin-stock-indexed-preview-fixture'


def run(*args):
    return subprocess.check_output(args, stderr=subprocess.PIPE)


def create_stack(scratch, direct, moving_marker):
    movies = scratch / 'movies'
    stem = f'{MOVIE} (2026)'
    folder = movies / stem
    folder.mkdir(parents=True)
    clips = [('navy', 'cyan', 90), ('maroon', 'yellow', 48)]
    for index, (before, after, duration) in enumerate(clips, 1):
        extension = 'mp4' if direct else 'mkv'
        output = folder / f'{stem} - pt{index}.{extension}'
        filters = [f"drawbox=x=0:y=0:w=iw:h=ih:color={after}:t=fill:enable='gte(t,10)'"]
        if moving_marker:
            for bit, x in enumerate((0.13, 0.149, 0.184, 0.251)):
                width = 0.015 * (1 << bit)
                filters.append(f"drawbox=x=iw*{x}:y=ih*0.74:w=iw*{width}:h=ih*0.13:color=white:t=fill:enable='bitand(floor(t*8),{1 << bit})'")
        run('ffmpeg', '-nostdin', '-v', 'error', '-f', 'lavfi', '-i', f'color=c={before}:s=960x540:r=24',
            '-f', 'lavfi', '-i', 'sine=frequency=440:sample_rate=48000', '-t', str(duration),
            '-vf', ','.join(filters),
            '-c:v', 'libx264', '-preset', 'ultrafast', '-g', '48', '-pix_fmt', 'yuv420p',
            '-c:a', 'aac', *(['-movflags', '+faststart'] if direct else []), str(output))
    return movies


def main():
    arguments = argparse.ArgumentParser(description=__doc__)
    arguments.add_argument('scratch', type=Path, help='Existing empty disposable directory')
    arguments.add_argument('device', help='iPhone simulator UUID')
    options = arguments.parse_args()
    scratch = options.scratch.resolve()
    device = options.device
    if not re.fullmatch(r"[A-Fa-f0-9-]{36}", device) or not scratch.is_dir() or any(scratch.iterdir()):
        arguments.error('Use an empty disposable directory and an iPhone simulator UUID.')
    direct = os.environ.get('MOONFIN_STOCK_PLEX_TIMELINE_DIRECT') == 'YES'
    filmstrip = os.environ.get('MOONFIN_STOCK_PLEX_TIMELINE_FILMSTRIP') == 'YES'
    full_screen = os.environ.get('MOONFIN_STOCK_PLEX_TIMELINE_FULL_SCREEN') == 'YES'
    moving_marker = os.environ.get('MOONFIN_STOCK_PLEX_TIMELINE_SCRUB_PAUSE') in ('on', 'off')
    movies = create_stack(scratch, direct, moving_marker)
    print('Generated fixtures:', movies, flush=True)

    with tempfile.TemporaryDirectory(prefix='owned-plex-config-', dir=scratch) as temp:
        config = Path(temp)
        support = config / 'Library' / 'Application Support' / 'Plex Media Server'
        support.mkdir(parents=True)
        (support / 'Preferences.xml').write_text(
            '<?xml version="1.0" encoding="utf-8"?><Preferences AcceptedEULA="1" GenerateBIFBehavior="asap" GenerateBIFFrameInterval="2" FriendlyName="Moonfin Indexed Preview Fixture" '
            'allowedNetworks="127.0.0.0/255.0.0.0,172.16.0.0/255.240.0.0,192.168.0.0/255.255.0.0" />')
        network = f'moonfin-plex-indexed-preview-fixture-{uuid.uuid4().hex[:12]}'
        container = f'{network}-server'
        creating_resources = True
        network_created = False
        container_created = False
        pending_stop = None

        def stop(sig, _):
            nonlocal pending_stop
            if creating_resources:
                # Docker may finish creating a resource after the client receives a signal.
                pending_stop = sig
            else:
                raise SystemExit(128 + sig)

        def remove_owned(*args):
            result = subprocess.run(('docker', *args), capture_output=True, text=True)
            detail = result.stderr.strip()
            if result.returncode and 'no such' not in detail.lower() and 'not found' not in detail.lower():
                print(f'Disposable Plex cleanup failed for {args[-1]}: {detail}', flush=True)

        signal.signal(signal.SIGTERM, stop)
        try:
            run('docker', 'network', 'create', network)
            network_created = True
            if pending_stop is not None:
                raise SystemExit(128 + pending_stop)
            run('docker', 'run', '--detach', '--rm', '--name', container, '--pull', 'never', '--network', network,
                '--publish', '127.0.0.1::32400', '--mount', f'type=bind,source={config},target=/config',
                '--mount', f'type=bind,source={movies},target=/movies,readonly', IMAGE)
            container_created = True
            creating_resources = False
            if pending_stop is not None:
                raise SystemExit(128 + pending_stop)
            host = run('docker', 'port', container, '32400/tcp').decode().strip()
            assert re.fullmatch(r'127\.0\.0\.1:\d+', host), host

            def api(path, query=None, method='GET'):
                full = 'http://127.0.0.1:32400' + path + ('?' + urlencode(query) if query else '')
                raw = run('docker', 'exec', container, 'curl', '-sS', '--max-time', '20', '-w', '\n%{http_code}', '-X', method,
                          '-H', 'Accept: application/json', '-H', f'X-Plex-Client-Identifier: {DEVICE}', full)
                data, status = raw.rsplit(b'\n', 1)
                assert int(status) < 400, (method, path, status, data[:120])
                return int(status), json.loads(data) if data.startswith(b'{') else data

            for _ in range(55):
                try:
                    identity = api('/identity')[1]['MediaContainer']
                    assert not identity['claimed']
                    print('Plex version', identity['version'], 'claimed', identity['claimed'], flush=True)
                    break
                except (subprocess.CalledProcessError, AssertionError, TypeError):
                    time.sleep(1)
            else:
                raise RuntimeError('Disposable Plex never started')

            api('/library/sections', {'name': TITLE, 'type': 'movie', 'agent': 'tv.plex.agents.movie',
                 'scanner': 'Plex Movie', 'language': 'en-US', 'location': '/movies', 'prefs[enableBIFGeneration]': 1}, 'POST')
            section = next(row['key'] for row in api('/library/sections')[1]['MediaContainer']['Directory'] if row['title'] == TITLE)
            api(f'/library/sections/{section}/refresh')
            for _ in range(65):
                entries = api(f'/library/sections/{section}/all')[1]['MediaContainer'].get('Metadata', [])
                keyed = {entry['title']: entry['ratingKey'] for entry in entries}
                if MOVIE in keyed:
                    movie = api(f'/library/metadata/{keyed[MOVIE]}')[1]['MediaContainer']['Metadata'][0]
                    versions = movie['Media']
                    if len(versions) == 1 and len(versions[0]['Part']) == 2:
                        if all(len(part.get('Stream', [])) >= 2 for part in versions[0]['Part']):
                            break
                time.sleep(1)
            else:
                raise RuntimeError(f'Stock could not recognize the split file fixtures: {keyed}')

            def entry(item):
                return api(f'/library/metadata/{item}')[1]['MediaContainer']['Metadata'][0]

            def details(item):
                movie = entry(item)
                assert len(movie['Media']) == 1
                return movie['Media'][0]['Part']

            def timeline(item, logical, position, duration, state):
                fields = {'ratingKey': item, 'key': f'/library/metadata/{item}', 'state': state,
                          'time': position, 'duration': duration, 'X-Plex-Session-Identifier': logical}
                status, _ = api('/:/timeline', fields)
                print('Logical timeline', item, logical, state, position, duration, status, flush=True)
                assert status == 200

            item = keyed[MOVIE]
            mark = 63_000
            assert api(f'/library/metadata/{item}/index', {'force': 1}, 'PUT')[0] == 200
            for _ in range(100):
                parts = details(item)
                if all(part.get('indexes') == 'sd' for part in parts):
                    break
                time.sleep(0.5)
            else:
                raise RuntimeError('Stock Plex never generated the indexed preview JPEGs.')
            duration = sum(part['duration'] for part in parts)
            logical = uuid.uuid4().hex
            timeline(item, logical, mark, duration, 'playing')
            timeline(item, logical, mark, duration, 'stopped')
            assert int(entry(item).get('viewOffset', -1)) == mark
            print('Indexed timeline fixture title', item, [(part['id'], part['duration'], part['indexes']) for part in parts], flush=True)
            trace = support / 'Logs' / 'Plex Media Server.log'
            baseline = trace.stat().st_size
            lock = Lock()
            denied = {'redirectTarget': 0}
            arms = {}
            armed_offsets = {}
            expected_parts = {'forward': int(parts[1]['id']), 'backward': int(parts[0]['id'])}

            def preview_requests(start):
                log = trace.read_bytes()[start:].decode('utf-8', errors='replace')
                return [(int(part), int(ms)) for part, ms in re.findall(r'Completed: [^\n]+? 200 GET /library/parts/(\d+)/indexes/sd/(\d+)(?=[\s?])', log)]

            def capture(phase, start):
                expected_part = expected_parts[phase]
                end = time.monotonic() + 16
                while time.monotonic() < end:
                    requests = preview_requests(start)
                    matches = [value for value in requests if value[0] == expected_part and (filmstrip or full_screen or moving_marker or value[1] >= 10_000)]
                    if filmstrip:
                        earlier = [ms for part, ms in requests if part == int(parts[0]['id']) and ms >= 10_000]
                        later = [ms for part, ms in requests if part == int(parts[1]['id'])]
                        has_adjacent = any(abs(parts[0]['duration'] + right - left - 60_000) <= 1
                                           for left in earlier for right in later)
                    else:
                        has_adjacent = True
                    if matches and has_adjacent:
                        time.sleep(0.65)
                        frame = scratch / f'{phase}-held-preview.png'
                        run('xcrun', 'simctl', 'io', device, 'screenshot', '--type=png', str(frame))
                        print('Captured held stock preview for', phase, matches[-1], flush=True)
                        if moving_marker:
                            for index, delay in enumerate((0.31, 0.43, 0.51), 1):
                                time.sleep(delay)
                                sample = scratch / f'{phase}-held-motion-{index}.png'
                                run('xcrun', 'simctl', 'io', device, 'screenshot', '--type=png', str(sample))
                        return
                    time.sleep(0.05)

            class UIAudit(BaseHTTPRequestHandler):
                def body(self, data, kind='application/json', status=200):
                    self.send_response(status)
                    self.send_header('Content-Type', kind)
                    self.send_header('Content-Length', str(len(data)))
                    self.end_headers()
                    self.wfile.write(data)

                def do_GET(self):
                    incoming = urlsplit(self.path)
                    if incoming.path == '/fixture/redirect':
                        self.send_response(302)
                        self.send_header('Location', '/fixture/redirect-target')
                        self.send_header('Content-Length', '0')
                        self.end_headers()
                        return
                    if incoming.path == '/fixture/redirect-target':
                        with lock:
                            denied['redirectTarget'] += 1
                        return self.body(b'unexpected redirect target', 'text/plain')
                    if incoming.path == '/fixture/unauthorized':
                        return self.body(b'not a preview', 'image/jpeg', 401)
                    if incoming.path == '/fixture/denied-receipt':
                        return self.body(json.dumps(denied).encode())
                    if incoming.path == '/fixture/title':
                        return self.body(json.dumps({'item': str(item), 'parts': [part['id'] for part in parts],
                                                     'offset': parts[0]['duration'], 'duration': duration}).encode())
                    if incoming.path == '/fixture/preview-requests':
                        return self.body(json.dumps(preview_requests(baseline)).encode())
                    if incoming.path.startswith('/fixture/preview-requests/'):
                        phase = incoming.path.rsplit('/', 1)[-1]
                        if phase not in armed_offsets:
                            return self.send_error(404)
                        return self.body(json.dumps(preview_requests(armed_offsets[phase])).encode())
                    if moving_marker and incoming.path.startswith('/fixture/motion/'):
                        motion = re.fullmatch(r'/fixture/motion/(forward|backward)/([1-3])', incoming.path)
                        if not motion:
                            return self.send_error(400)
                        frame = scratch / f'{motion[1]}-held-motion-{motion[2]}.png'
                        if not frame.exists():
                            return self.send_error(404)
                        return self.body(frame.read_bytes(), 'image/png')
                    if incoming.path.startswith('/fixture/capture/'):
                        phase = incoming.path.rsplit('/', 1)[-1]
                        if phase not in expected_parts:
                            return self.send_error(400)
                        frame = scratch / f'{phase}-held-preview.png'
                        if not frame.exists():
                            return self.send_error(404)
                        return self.body(frame.read_bytes(), 'image/png')
                    self.send_error(404)

                def do_POST(self):
                    incoming = urlsplit(self.path)
                    phase = incoming.path.rsplit('/', 1)[-1]
                    if not incoming.path.startswith('/fixture/arm/') or phase not in expected_parts or phase in arms:
                        return self.send_error(400)
                    start = trace.stat().st_size
                    armed_offsets[phase] = start
                    arms[phase] = Thread(target=capture, args=(phase, start), daemon=True)
                    arms[phase].start()
                    self.body(b'{}', status=202)

            with ThreadingHTTPServer(('127.0.0.1', 0), UIAudit) as audit:
                print(f'MOONFIN_STOCK_PLEX_TIMELINE_URL=http://{host}', flush=True)
                print(f'MOONFIN_STOCK_PLEX_TIMELINE_INSPECTOR=http://127.0.0.1:{audit.server_port}', flush=True)
                audit.serve_forever()
        finally:
            signal.signal(signal.SIGTERM, signal.SIG_IGN)
            try:
                log_folder = support / 'Logs'
                if log_folder.exists():
                    for log in log_folder.iterdir():
                        if log.is_file() and log.suffix == '.log':
                            shutil.copyfile(log, scratch / log.name)
            finally:
                if container_created:
                    remove_owned('rm', '--force', container)
                if network_created:
                    remove_owned('network', 'rm', network)


if __name__ == '__main__':
    main()
