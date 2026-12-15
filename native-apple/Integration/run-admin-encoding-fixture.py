#!/usr/bin/env python3
"""Serve disposable named encoding settings for Jellyfin and Emby."""

import argparse
from copy import deepcopy
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
import runpy
from urllib.parse import parse_qs, urlsplit


BRANDING = runpy.run_path(str(Path(__file__).with_name("run-admin-branding-fixture.py")))
ROUTE = "/System/Configuration/encoding"


class EncodingFixture:
    encoding = {
        "AllowHevcEncoding": False,
        "EncoderPreset": "fast",
        "H264Crf": 2,
        "EncodingThreadCount": -1,
        "DeinterlaceMethod": "future-mode",
        "MaxMuxingQueueSize": 2048,
        "Future": {"generation": 1, "items": [None, True, "keep"]},
    }
    encoding_reads = 0
    encoding_posts = []
    encoding_rejections = []

    def do_GET(self):
        target = urlsplit(self.path)
        path = target.path.removeprefix(self.prefix)
        if path.startswith("/encoding-fixture/"):
            return self.encoding_control(path.rsplit("/", 1)[-1])
        if path in {"/Encoding/CodecInformation/Video", "/Encoding/FullToneMapOptions"}:
            with self.lock:
                self.encoding_rejections.append(f"Unexpected capability read {path}")
                return self.reply({}, 404)
        if path != ROUTE:
            return super().do_GET()
        with self.lock:
            if target.query or not self.is_admin() or self.revoked:
                self.encoding_rejections.append(f"Unexpected {self.command} {path}")
                return self.reply({}, 403)
            type(self).encoding_reads += 1
            return self.reply(self.encoding)

    def do_POST(self):
        target = urlsplit(self.path)
        path = target.path.removeprefix(self.prefix)
        if path != ROUTE:
            return super().do_POST()
        with self.lock:
            if (target.query or not self.is_admin() or self.revoked
                    or self.headers.get_content_type() != "application/json"):
                self.encoding_rejections.append(f"Unexpected {self.command} {path}")
                return self.reply({}, 403)
            proposed = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            self.encoding_posts.append(deepcopy(proposed))
            type(self).encoding = proposed
            self.send_response(204)
            self.end_headers()

    def encoding_control(self, command):
        with self.lock:
            if command == "state":
                return self.reply({"reads": self.encoding_reads, "posts": self.encoding_posts,
                                   "hlsAudioSeekAvailable": "HlsAudioSeekStrategy" in self.encoding,
                                   "rejected": self.encoding_rejections + self.rejected, "otherWrites": self.writes})
            if command == "concurrent":
                self.change_other_field()
                self.encoding["Future"]["generation"] = 2
            elif command == "revoke":
                type(self).revoked = True
            elif command == "restore":
                type(self).revoked = False
            else:
                return self.reply({}, 404)
            return self.reply({})


class JellyfinEncoding(EncodingFixture, BRANDING["JellyfinBrandingFixture"]):
    def change_other_field(self):
        self.encoding["MaxMuxingQueueSize"] = 4096


class JellyfinHardwareEncoding(JellyfinEncoding):
    encoding = {
        **JellyfinEncoding.encoding,
        "HardwareAccelerationType": "vaapi",
        "VaapiDevice": "/dev/dri/renderD128",
        "HardwareDecodingCodecs": ["h264", "vc1", "mpeg1video", "future-codec"],
        "EnableHardwareEncoding": False,
        "EnableIntelLowPowerH264HwEncoder": True,
        "EnableEnhancedNvdecDecoder": False,
    }

    def change_other_field(self):
        super().change_other_field()
        self.encoding["QsvDevice"] = "concurrent-device"


class JellyfinToneMapping(JellyfinHardwareEncoding):
    encoding = {
        **JellyfinHardwareEncoding.encoding,
        "HardwareAccelerationType": "qsv",
        "QsvDevice": "initial-device",
        "EnableTonemapping": False,
        "EnableVppTonemapping": True,
        "VppTonemappingBrightness": 16,
        "VppTonemappingContrast": 1.5,
        "EnableVideoToolboxTonemapping": False,
        "TonemappingAlgorithm": "future-tone",
        "TonemappingRange": "pc",
        "TonemappingMode": "rgb",
        "TonemappingPeak": 4,
        "TonemappingParam": 0.25,
    }


class JellyfinAudioEncoding(JellyfinToneMapping):
    encoding = {
        **JellyfinToneMapping.encoding,
        "EnableAudioVbr": False,
        "DownMixAudioBoost": 2,
        "DownMixStereoAlgorithm": "future-stereo",
        "HlsAudioSeekStrategy": "TrimCopiedAudio",
    }

    def change_other_field(self):
        self.encoding["HardwareAccelerationType"] = "nvenc"
        self.encoding["QsvDevice"] = "concurrent-audio-device"
        self.encoding["TonemappingPeak"] = 1000


class JellyfinLegacyAudioEncoding(JellyfinAudioEncoding):
    encoding = {key: value for key, value in JellyfinAudioEncoding.encoding.items() if key != "HlsAudioSeekStrategy"}


class JellyfinStreamingEncoding(JellyfinAudioEncoding):
    encoding = {
        **JellyfinAudioEncoding.encoding,
        "EnableSubtitleExtraction": False,
        "EnableThrottling": False,
        "EnableSegmentDeletion": False,
        "ThrottleDelaySeconds": 60,
        "SegmentKeepSeconds": 720,
        "SubtitleExtractionTimeoutMinutes": 30,
        "AllowOnDemandMetadataBasedKeyframeExtractionForExtensions": ["mkv"],
    }



class JellyfinTranscodingPaths(JellyfinStreamingEncoding):
    encoding = {
        **JellyfinStreamingEncoding.encoding,
        "EncoderAppPathDisplay": "/fixture/ffmpeg",
        "TranscodingTempPath": "/encoding/default-temp",
        "FallbackFontPath": "/encoding/default-font",
        "EnableFallbackFont": False,
    }
    folder_reads = []
    validations = []
    directories = {
        "/encoding/default-temp": [{"Name": "Writable Cache", "Path": "/encoding/default-temp/cache", "Type": "Directory"}],
        "/encoding/default-temp/cache": [],
        "/encoding/default-font": [{"Name": "Read Only Fonts", "Path": "/encoding/default-font/fonts", "Type": "Directory"}],
        "/encoding/default-font/fonts": [],
    }

    def do_GET(self):
        target = urlsplit(self.path)
        path = target.path.removeprefix(self.prefix)
        if path != "/Environment/DirectoryContents":
            return super().do_GET()
        query = parse_qs(target.query)
        directory = query.get("path", [None])[0]
        expected = {"includeFiles": ["false"], "includeDirectories": ["true"], "path": [directory]}
        with self.lock:
            if not self.is_admin() or self.revoked or query != expected or directory not in self.directories:
                self.encoding_rejections.append("Unexpected directory listing")
                return self.reply({}, 403)
            self.folder_reads.append(directory)
            return self.reply(self.directories[directory])

    def do_POST(self):
        target = urlsplit(self.path)
        path = target.path.removeprefix(self.prefix)
        if path != "/Environment/ValidatePath":
            return super().do_POST()
        with self.lock:
            if target.query or not self.is_admin() or self.revoked or self.headers.get_content_type() != "application/json":
                self.encoding_rejections.append("Unexpected path validation")
                return self.reply({}, 403)
            value = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            expected = {
                "/encoding/default-temp/cache": {"Path": "/encoding/default-temp/cache", "ValidateWritable": True, "IsFile": False},
                "/encoding/default-font/fonts": {"Path": "/encoding/default-font/fonts", "ValidateWritable": False, "IsFile": False},
            }
            proposed = expected.get(value.get("Path"))
            if proposed != value or type(value.get("ValidateWritable")) is not bool or value.get("IsFile") is not False:
                self.encoding_rejections.append("Unexpected path validation fields")
                return self.reply({}, 400)
            self.validations.append(value)
            self.send_response(204)
            self.end_headers()

    def encoding_control(self, command):
        if command != "state":
            return super().encoding_control(command)
        with self.lock:
            return self.reply({"reads": self.encoding_reads, "posts": self.encoding_posts,
                               "folderReads": self.folder_reads, "validations": self.validations,
                               "rejected": self.encoding_rejections + self.rejected, "otherWrites": self.writes})

    def change_other_field(self):
        super().change_other_field()
        self.encoding["EncoderAppPathDisplay"] = "/fixture/ffmpeg-updated"
        self.encoding["SegmentKeepSeconds"] = 330
        self.encoding["HlsAudioSeekStrategy"] = "TranscodeAudio"


class EmbyEncoding(EncodingFixture, BRANDING["EmbyBrandingFixture"]):
    encoding = {
        "EnableHevcEncoding": False,
        "AllowHevcEncoding": True,
        "EnableThrottling": False,
        "DownMixAudioBoost": 2,
        "TranscodingMaxWidth": 2560,
        "HardwareAccelerationMode": 2,
        "CodecConfigurations": [{"CodecId": "existing-encoder", "Priority": 7}],
        "Future": {"generation": 1, "items": [None, True, "keep"]},
    }

    def do_GET(self):
        target = urlsplit(self.path)
        if target.path.removeprefix(self.prefix) not in {"/Encoding/FullToneMapOptions", "/Encoding/CodecInformation/Video"}:
            return super().do_GET()
        with self.lock:
            if target.query or not self.is_admin() or self.revoked:
                self.encoding_rejections.append("Unexpected Emby capabilities lookup")
                return self.reply({}, 403)
            return self.reply({}, 404)

    def change_other_field(self):
        self.encoding["CodecConfigurations"][0]["Priority"] = 9



class EmbyTemporaryTranscodingFolder(EmbyEncoding):
    start = "/emby/cache"
    selected = "/emby/cache/working + scratch"
    read_only = "/emby/cache/read-only"
    directories = {
        start: [{"Name": "Read-Only Local Cache", "Path": read_only, "Type": "Directory"},
                {"Name": "Writable Local Cache", "Path": selected, "Type": "Directory"}],
        selected: [],
        read_only: [],
    }
    encoding = {
        **EmbyEncoding.encoding,
        "TranscodingTempPath": start,
        "FallbackFontPath": "/emby/provider-private-font",
    }
    directory_reads = []
    validations = []
    write_probe_failures = []

    def do_GET(self):
        target = urlsplit(self.path)
        path = target.path.removeprefix(self.prefix)
        if path != "/Environment/DirectoryContents":
            return super().do_GET()
        query = parse_qs(target.query)
        directory = query.get("Path", [None])[0]
        expected = {"IncludeFiles": ["false"], "IncludeDirectories": ["true"], "Path": [directory]}
        with self.lock:
            if not self.is_admin() or self.revoked or query != expected or directory not in self.directories:
                self.encoding_rejections.append("Unexpected Emby directory listing")
                return self.reply({}, 403)
            self.directory_reads.append(directory)
            return self.reply(self.directories[directory])

    def do_POST(self):
        target = urlsplit(self.path)
        path = target.path.removeprefix(self.prefix)
        if path != "/Environment/ValidatePath":
            return super().do_POST()
        with self.lock:
            if target.query or not self.is_admin() or self.revoked or self.headers.get_content_type() != "application/json":
                self.encoding_rejections.append("Unexpected Emby path validation")
                return self.reply({}, 403)
            value = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            path = value.get("Path")
            directory = {"Path": path, "ValidateWriteable": False, "IsFile": False}
            write_probe = {"Path": path, "ValidateWriteable": True}
            legacy = {**write_probe, "IsFile": False}
            if path not in {self.selected, self.read_only} or value not in (directory, write_probe, legacy):
                self.encoding_rejections.append("Unexpected Emby path validation fields")
                return self.reply({}, 400)
            self.validations.append(value)
            # Stock Emby checks the type and returns early when IsFile is supplied.
            if value == write_probe and path == self.read_only:
                self.write_probe_failures.append(path)
                return self.reply({}, 500)
            self.send_response(204)
            self.end_headers()

    def encoding_control(self, command):
        if command != "state":
            return super().encoding_control(command)
        with self.lock:
            return self.reply({"reads": self.encoding_reads, "posts": self.encoding_posts,
                               "folderReads": self.directory_reads, "validations": self.validations,
                               "writeProbeFailures": self.write_probe_failures, "rejected": self.encoding_rejections + self.rejected, "otherWrites": self.writes})

    def change_other_field(self):
        super().change_other_field()
        self.encoding["DownMixAudioBoost"] = 1.25
        self.encoding["HardwareAccelerationMode"] = 1



class EmbyToneMapping(EmbyEncoding):
    hardware_only = False
    active = False
    capabilities = 0
    premiere_reads = 0
    test_reference = "fixture-entitlement-reference"
    encoding = {
        **EmbyEncoding.encoding,
        "EnableSoftwareToneMapping": False,
        "EnableHardwareToneMapping": True,
        "TranscodingTempPath": "/emby/cache",
    }

    def do_GET(self):
        target = urlsplit(self.path)
        path = target.path.removeprefix(self.prefix)
        if path not in {"/Encoding/FullToneMapOptions", "/Plugins/SecurityInfo"}:
            return super().do_GET()
        with self.lock:
            if target.query or not self.is_admin() or self.revoked:
                self.encoding_rejections.append("Unexpected protected Emby tone mapping lookup")
                return self.reply({}, 403)
            if path == "/Plugins/SecurityInfo":
                if self.headers.get("Cache-Control") != "no-store":
                    self.encoding_rejections.append("Premiere status requested without no-store")
                    return self.reply({}, 400)
                type(self).premiere_reads += 1
                return self.reply({"IsMBSupporter": self.active, "SupporterKey": self.test_reference})
            type(self).capabilities += 1
            return self.reply({"Object": {
                "OptionsVisibility": {"IsSoftwareToneMappingAvailable": not self.hardware_only,
                                      "IsAnyHardwareToneMappingAvailable": self.hardware_only},
                "FeatureRequiresPremiere": True,
            }})

    def encoding_control(self, command):
        if command == "activate":
            with self.lock:
                type(self).active = True
                return self.reply({})
        if command != "state":
            return super().encoding_control(command)
        with self.lock:
            return self.reply({"reads": self.encoding_reads, "posts": self.encoding_posts,
                               "capabilities": self.capabilities, "premiere": self.premiere_reads,
                               "hardwareOnly": self.hardware_only,
                               "keyEchoed": any(self.test_reference in json.dumps(post) for post in self.encoding_posts),
                               "rejected": self.encoding_rejections + self.rejected, "otherWrites": self.writes})

    def change_other_field(self):
        super().change_other_field()
        self.encoding["DownMixAudioBoost"] = 1.25
        self.encoding["HardwareAccelerationMode"] = 1
        self.encoding["TranscodingTempPath"] = "/emby/concurrent-cache"


class EmbyHardwareToneMapping(EmbyToneMapping):
    hardware_only = True
    encoding = {
        **EmbyToneMapping.encoding,
        "EnableSoftwareToneMapping": True,
        "EnableHardwareToneMapping": False,
    }



class EmbyHardwareAcceleration(EmbyEncoding):
    codec_reads = 0
    premiere_reads = 0
    encoding = {
        **EmbyEncoding.encoding,
        "HardwareAccelerationMode": 0,
        "CodecConfigurations": [],
        "EnableSoftwareToneMapping": True,
        "EnableHardwareToneMapping": False,
        "TranscodingTempPath": "/emby/cache",
    }
    codecs = [
        {"Id": "qsv-h264-dec", "Name": "Quick Sync H.264", "Direction": "Decoder", "MediaTypeName": "H.264",
         "IsHardwareCodec": True, "DefaultPriority": 90, "IsEnabledByDefault": True},
        {"Id": "vaapi-h264-dec", "Name": "VA-API H.264", "Direction": "Decoder", "MediaTypeName": "H.264",
         "IsHardwareCodec": True, "DefaultPriority": 80, "IsEnabledByDefault": False},
        {"Id": "libx264", "Name": "libx264", "Direction": "Encoder", "MediaTypeName": "H.264",
         "IsHardwareCodec": False, "DefaultPriority": 60, "IsEnabledByDefault": True},
    ]

    def do_GET(self):
        target = urlsplit(self.path)
        path = target.path.removeprefix(self.prefix)
        if path not in {"/System/Info", "/Encoding/CodecInformation/Video", "/Plugins/SecurityInfo"}:
            return super().do_GET()
        with self.lock:
            if target.query or not self.is_admin() or self.revoked:
                self.encoding_rejections.append("Unexpected protected Emby hardware request")
                return self.reply({}, 403)
            if path == "/System/Info":
                return self.reply({"Id": "fixture-emby", "ServerName": "Emby fixture", "Version": "4.10.0.4",
                                   "OperatingSystem": "Linux", "HardwareAccelerationRequiresPremiere": True})
            if path == "/Plugins/SecurityInfo":
                if self.headers.get("Cache-Control") != "no-store":
                    self.encoding_rejections.append("Premiere status requested without no-store")
                    return self.reply({}, 400)
                type(self).premiere_reads += 1
                return self.reply({"IsMBSupporter": False, "SupporterKey": "fixture-entitlement-reference"})
            type(self).codec_reads += 1
            return self.reply(self.codecs)

    def encoding_control(self, command):
        if command != "state":
            return super().encoding_control(command)
        with self.lock:
            return self.reply({"reads": self.encoding_reads, "posts": self.encoding_posts,
                               "codecReads": self.codec_reads, "premiere": self.premiere_reads,
                               "rejected": self.encoding_rejections + self.rejected, "otherWrites": self.writes})

    def change_other_field(self):
        self.encoding["DownMixAudioBoost"] = 1.25
        self.encoding["TranscodingTempPath"] = "/emby/concurrent-cache"
        self.encoding["EnableHardwareToneMapping"] = True



class EmbyAdvancedCodecs(EmbyHardwareAcceleration):
    encoding = {
        **EmbyHardwareAcceleration.encoding,
        "HardwareAccelerationMode": 2,
        "CodecConfigurations": [
            {"CodecId": "qsv-h264-dec", "Priority": 90, "IsEnabled": True, "Vendor": {"Note": "decoder detail"}},
            {"CodecId": "vaapi-h264-dec", "Priority": 80, "IsEnabled": False},
            {"CodecId": "qsv-h264-enc", "Priority": 50, "IsEnabled": False},
            {"CodecId": "hevc-dec", "Priority": 200, "IsEnabled": True},
            {"CodecId": "future-private", "Priority": 777, "Vendor": {"Note": "keep"}},
        ],
    }
    codecs = [
        *EmbyHardwareAcceleration.codecs,
        {"Id": "qsv-h264-enc", "Name": "Quick Sync H.264 encoder", "Direction": "Encoder", "MediaTypeName": "H.264",
         "IsHardwareCodec": True, "DefaultPriority": 50, "IsEnabledByDefault": False},
        {"Id": "hevc-dec", "Name": "HEVC decoder", "Direction": "Decoder", "MediaTypeName": "HEVC",
         "IsHardwareCodec": True, "DefaultPriority": 70, "IsEnabledByDefault": True},
        {"Id": "av1-dec", "Name": "AV1 decoder", "Direction": "Decoder", "MediaTypeName": "AV1",
         "IsHardwareCodec": True, "DefaultPriority": 60, "IsEnabledByDefault": True},
    ]

    def encoding_control(self, command):
        if command != "codec-conflict":
            return super().encoding_control(command)
        with self.lock:
            self.encoding["CodecConfigurations"][0]["Priority"] = 51
            return self.reply({})

    def change_other_field(self):
        self.encoding["DownMixAudioBoost"] = 1.5


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    provider = parser.add_mutually_exclusive_group()
    provider.add_argument("--emby", action="store_true")
    provider.add_argument("--emby-temp", action="store_true")
    provider.add_argument("--emby-tonemap", action="store_true")
    provider.add_argument("--emby-hardware-tonemap", action="store_true")
    provider.add_argument("--emby-acceleration", action="store_true")
    provider.add_argument("--emby-advanced-codecs", action="store_true")
    provider.add_argument("--hardware", action="store_true")
    provider.add_argument("--tone-mapping", action="store_true")
    provider.add_argument("--audio", action="store_true")
    provider.add_argument("--legacy-audio", action="store_true")
    provider.add_argument("--streaming", action="store_true")
    provider.add_argument("--paths", action="store_true")
    args = parser.parse_args()
    if args.emby:
        fixture = EmbyEncoding
    elif args.emby_tonemap:
        fixture = EmbyToneMapping
    elif args.emby_advanced_codecs:
        fixture = EmbyAdvancedCodecs
    elif args.emby_acceleration:
        fixture = EmbyHardwareAcceleration
    elif args.emby_hardware_tonemap:
        fixture = EmbyHardwareToneMapping
    elif args.emby_temp:
        fixture = EmbyTemporaryTranscodingFolder
    elif args.paths:
        fixture = JellyfinTranscodingPaths
    elif args.streaming:
        fixture = JellyfinStreamingEncoding
    elif args.audio:
        fixture = JellyfinAudioEncoding
    elif args.legacy_audio:
        fixture = JellyfinLegacyAudioEncoding
    elif args.tone_mapping:
        fixture = JellyfinToneMapping
    elif args.hardware:
        fixture = JellyfinHardwareEncoding
    else:
        fixture = JellyfinEncoding
    with ThreadingHTTPServer(("127.0.0.1", 0), fixture) as server:
        print(f"MOONFIN_ADMIN_ENCODING_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}{fixture.prefix}", flush=True)
        server.serve_forever()
