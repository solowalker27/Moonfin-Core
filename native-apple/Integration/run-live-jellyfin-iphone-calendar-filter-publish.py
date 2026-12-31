#!/usr/bin/env python3
"""Verify one reviewed Calendar filter merge on installed Moonbase and stock Jellyfin."""

import argparse
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import runpy
import secrets
import subprocess
from threading import Event, Lock, Thread
from urllib.parse import urlsplit

NATIVE = Path(__file__).resolve().parents[1]
IMPORT = runpy.run_path(str(NATIVE/'Integration/run-live-jellyfin-iphone-calendar-filter-import.py'))
RAW, RESOLVED = IMPORT['SETTINGS'], IMPORT['RESOLVED']
MOBILE = RAW+'/Profile/mobile'
CONTROL = '/fixture/calendar-publish/'
LABEL = 'org.moonfin.fixture=iphone-calendar-filter-publish'
EXPECTED = {'calendarShowEpisodes':True,'calendarLibraryIds':[]}
UNIT = 'MoonfinNativeTests/ReleaseCalendarAppearanceTests/testCalendarPublishShipsOnlyReviewedDifferencesAndExplicitAllLibraries'
UI = 'MoonfinNativeUITests/ReleaseCalendarPreferencesUITests/testSignedIPhonePublishesOnlyReviewedMobileCalendarFilters'

save = IMPORT['save']


def initial_profiles(owner, peer, stock):
    ids = stock['libraries']
    save(owner, 'global', {'calendarShowEpisodes':True,'calendarShowMovies':True,'calendarShowSpecials':False,
                           'calendarLibraryIds':[ids['films']],'mediaBarItemCount':7})
    save(owner, 'mobile', {'calendarShowEpisodes':False,'calendarLibraryIds':[ids['shows']],
                           'calendarShowBadges':False,'mediaBarItemCount':6})
    save(owner, 'tv', {'calendarShowEpisodes':False,'calendarLibraryIds':[ids['other']],'mediaBarItemCount':8})
    save(peer, 'mobile', {'calendarShowEpisodes':False,'calendarLibraryIds':[ids['private']],
                          'calendarShowBadges':True,'mediaBarItemCount':3})


def probe(owner, peer, stock):
    initial_profiles(owner,peer,stock)
    before = owner.request(RAW)
    peer_before = peer.request(RAW)
    assert before['lastUpdated']>0 and before['mobile']['calendarLibraryIds']==[stock['libraries']['shows']]
    save(owner,'mobile',EXPECTED)
    after = owner.request(RAW)
    resolved = owner.request(RESOLVED)
    assert after['mobile']==before['mobile'] | EXPECTED
    assert all(after.get(profile)==before.get(profile) for profile in ('global','desktop','tv'))
    assert all(resolved.get(key)==value for key,value in EXPECTED.items())
    assert resolved['calendarShowMovies'] is True and resolved['calendarShowSpecials'] is False
    assert peer.request(RAW)==peer_before
    return dict(stock=stock, exactPatch=EXPECTED, revised=after['lastUpdated']!=before['lastUpdated'],
                unrelatedMobilePreserved=True, globalAndTVPreserved=True, peerUnchanged=True)


class CalendarPublishRelay(IMPORT['CalendarImportRelay']):
    def exchange(self):
        route = urlsplit(self.path)
        if route.path.startswith(CONTROL):
            if self.headers.get('X-Moonfin-Fixture-Key')!=self.server.fixture_key:
                return self.reply(404)
            command = route.path.removeprefix(CONTROL)
            if self.command=='POST' and command=='revise':
                save(self.server.owner,'mobile',{'mediaBarItemCount':9})
                with self.server.lock:
                    self.server.receipt['revised']=True
            elif self.command!='GET' or command!='state':
                return self.reply(404)
            return self.reply(200,json.dumps(self.server.state()).encode())
        return super().exchange()

    do_GET = exchange
    do_POST = exchange
    do_DELETE = exchange

    def request_rejection(self,path,query,body):
        if self.command=='POST' and path==MOBILE:
            with self.server.lock:
                self.server.receipt['attempts']+=1
                if not self.is_viewer(f'/Users/{self.server.viewer_id}/Items'):
                    self.server.receipt['wrongViewer']+=1
                    return 403
                if query or json.loads(body or b'null')!={'profile':EXPECTED,'clientId':'moonfin-native-apple'}:
                    self.server.receipt['unexpectedWrites']+=1
                    return 422
                if self.server.receipt['attempts']!=1:
                    self.server.receipt['unexpectedWrites']+=1
                    return 409
            return None
        return super().request_rejection(path,query,body)

    def observe_response(self,path,query,body,status):
        super().observe_response(path,query,body,status)
        if self.command=='POST' and path==MOBILE and status==200:
            with self.server.lock:
                self.server.receipt['accepted']+=1
        if self.command=='GET' and path in {RAW,RESOLVED}:
            with self.server.lock:
                if self.server.receipt['lostAcknowledgement']:
                    self.server.receipt['readsAfterLoss'].append(path)

    def reply(self,status,body=b'',content_type='application/json',headers=None):
        if self.command=='POST' and urlsplit(self.path).path==MOBILE and status==200:
            with self.server.lock:
                self.server.receipt['lostAcknowledgement']=True
            return super().reply(503)
        return super().reply(status,body,content_type,headers)


def signed_run(args,origin,owner,peer,password,stock):
    stock_probe=probe(owner,peer,stock)
    initial_profiles(owner,peer,stock)
    initial=owner.request(RAW)
    peer_initial=peer.request(RAW)
    with ThreadingHTTPServer(('127.0.0.1',0),CalendarPublishRelay) as relay:
        relay.upstream=urlsplit(origin)
        relay.owner, relay.viewer_id, relay.stock=owner,stock['viewer'],stock
        relay.tokens,relay.lock=set(),Lock()
        relay.fixture_key,relay.released=secrets.token_urlsafe(24),Event()
        relay.arm_race=False
        relay.receipt=dict(appWrites=0,wrongViewer=0,unauthenticatedPings=0,raceCount=0,authoredCalendarReads=0,
                           capabilityReads=[],backgroundSettingsReads=[],refusedScopePaths=[],reads=[],phases=[],
                           attempts=0,accepted=0,unexpectedWrites=0,readsAfterLoss=[],revised=False,lostAcknowledgement=False)

        def state():
            saved=owner.request(RAW)
            resolved=owner.request(RESOLVED)
            with relay.lock:
                receipt=dict(relay.receipt)
                receipt['readsAfterLoss']=list(receipt['readsAfterLoss'])
            expected=initial['mobile'] | ({'mediaBarItemCount':9} if receipt['revised'] else {})
            if receipt['accepted']:
                expected |= EXPECTED
            return receipt | dict(unrelatedPreserved=saved['mobile']==expected,
                                  globalAndTVPreserved=all(saved.get(profile)==initial.get(profile)
                                                           for profile in ('global','desktop','tv')),
                                  peerUnchanged=peer.request(RAW)==peer_initial,
                                  exactMobileValues=all(saved['mobile'].get(k)==v for k,v in EXPECTED.items()),
                                  exactResolvedValues=all(resolved.get(k)==v for k,v in EXPECTED.items()))

        relay.state=state
        thread=Thread(target=relay.serve_forever,daemon=True)
        thread.start()
        env=dict(os.environ,TEST_RUNNER_MOONFIN_CALENDAR_PUBLISH_URL=f'http://127.0.0.1:{relay.server_port}',
                 TEST_RUNNER_MOONFIN_CALENDAR_PUBLISH_USER=IMPORT['VIEWER'],
                 TEST_RUNNER_MOONFIN_CALENDAR_PUBLISH_PASSWORD=password,
                 TEST_RUNNER_MOONFIN_CALENDAR_PUBLISH_KEY=relay.fixture_key)
        selectors=[UI] if args.ui_only else [UNIT,UI]
        try:
            subprocess.run(['xcodebuild','test','-project',str(NATIVE/'MoonfinNative.xcodeproj'),'-scheme','MoonfinNative',
                            '-destination','id='+args.device,'-derivedDataPath',str(args.derived_data),'-jobs','3',
                            '-parallel-testing-enabled','NO','CODE_SIGN_IDENTITY=-','COMPILER_INDEX_STORE_ENABLE=NO',
                            *['-only-testing:'+test for test in selectors],'-resultBundlePath',str(args.result_bundle)],
                           check=True,env=env)
        finally:
            relay.shutdown()
            thread.join()
            final=state()
            args.receipt.write_text(json.dumps({'stockProbe':stock_probe,**final},indent=2)+'\n')
        result=json.loads(subprocess.check_output(['xcrun','xcresulttool','get','test-results','summary',
                                                   '--path',str(args.result_bundle)]))
        assert (result['passedTests'],result['failedTests'],result['skippedTests'])==(len(selectors),0,0)
        assert final['attempts']==final['accepted']==1 and final['lostAcknowledgement'] and final['revised']
        assert final['wrongViewer']==final['unexpectedWrites']==final['appWrites']==0
        assert all(final[key] for key in ('unrelatedPreserved','globalAndTVPreserved','peerUnchanged',
                                         'exactMobileValues','exactResolvedValues'))
        assert RAW in final['readsAfterLoss'] and RESOLVED in final['readsAfterLoss']


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('plugin_archive',type=Path)
    parser.add_argument('device',nargs='?')
    parser.add_argument('--derived-data',type=Path)
    parser.add_argument('--result-bundle',type=Path)
    parser.add_argument('--ui-only',action='store_true')
    parser.add_argument('--receipt',required=True,type=Path)
    args=parser.parse_args()
    if args.device and (args.derived_data is None or args.result_bundle is None or args.result_bundle.exists()):
        parser.error('Supply derived data and a fresh result bundle for the signed iPhone workflow.')
    with IMPORT['stock_server'](args.plugin_archive,fixture_label=LABEL) as origin:
        owner,peer,password,_,stock=IMPORT['setup'](origin)
        if args.device:
            signed_run(args,origin,owner,peer,password,stock)
        else:
            args.receipt.write_text(json.dumps(probe(owner,peer,stock),indent=2)+'\n')


if __name__=='__main__':
    main()
