#!/usr/bin/env python3
"""Exercise authenticated Moonfin Jellyfin achievements on a disposable server."""

import argparse
import base64
from datetime import datetime, timedelta, timezone
from email import policy
from email.parser import BytesParser
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from threading import Event, Lock
from urllib.parse import parse_qs, urlsplit


USER_PATH = "/Plugins/AchievementBadges/users/viewer"
FRIENDS_PATH = USER_PATH + "/friends"
PRIVACY_PATH = USER_PATH + "/preferences"
THREADS_PATH = USER_PATH + "/messages/threads"
CONVERSATIONS_PATH = USER_PATH + "/conversations/"
DIRECT_THREAD, GROUP_THREAD, BLOCKED_THREAD, HIDDEN_THREAD = (value * 32 for value in "1234")
GRACE_ID, ADA_ID, HIDDEN_ID, BLOCKED_ID = (value * 32 for value in "dac8")
REMAINING_PATH = f"/Plugins/AchievementBadges/users/{ADA_ID}"
CREATED_DM = "5" * 32
CREATED_GROUP = "6" * 32
GROUP_MODES = ("groupnew", "grouplost")
GROUP_INFO_MODES = ("groupinfo", "grouprenamelost")
GROUP_ADD_MODES = ("groupadd", "groupaddlost")
GROUP_REMOVE_MODES = ("groupremove", "groupdissolve")
GROUP_LEAVE_MODES = ("groupleave", "groupleavelost")
DIRECT_BLOCK_MODES = ("directblocklost",)
PHOTO_PATH = "/Plugins/AchievementBadges/attachments/"
PHOTO_UPLOAD_PATH = USER_PATH + "/attachments"
PHOTO_UPLOAD_ID = "e" * 32
PHOTO_COMPOSE_PNG = base64.b64decode("iVBORw0KGgoAAAANSUhEUgAAAEAAAAAvCAIAAADcqVsGAAAASElEQVR4nO3PMQ0AMAgAMLxwo2Tq5gWBqICrSQ00st+qrr8qBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBM4CA3w/JmIGlFJRAAAAAElFTkSuQmCC")
PHOTO_PNG = base64.b64decode("iVBORw0KGgoAAAANSUhEUgAAAAQAAAADCAIAAAA7ljmRAAAAGElEQVR4nGPYIhcVsM9IKmrfrzsiDDg5ADwyEJlmVNqeAAAAAElFTkSuQmCC")
PHOTO_ANIMATED_GIF = base64.b64decode(
    "R0lGODlhIAAYAPcfMQAAACQAAEgAAGwAAJAAALQAANgAAPwAAAAkACQkAEgkAGwkAJAkALQkANgkAPwkAABIACRIAEhIAGxIAJBI"
    "ALRIANhIAPxIAABsACRsAEhsAGxsAJBsALRsANhsAPxsAACQACSQAEiQAGyQAJCQALSQANiQAPyQAAC0ACS0AEi0AGy0AJC0ALS0"
    "ANi0APy0AADYACTYAEjYAGzYAJDYALTYANjYAPzYAAD8ACT8AEj8AGz8AJD8ALT8ANj8APz8AAAAVSQAVUgAVWwAVZAAVbQAVdgA"
    "VfwAVQAkVSQkVUgkVWwkVZAkVbQkVdgkVfwkVQBIVSRIVUhIVWxIVZBIVbRIVdhIVfxIVQBsVSRsVUhsVWxsVZBsVbRsVdhsVfxs"
    "VQCQVSSQVUiQVWyQVZCQVbSQVdiQVfyQVQC0VSS0VUi0VWy0VZC0VbS0Vdi0Vfy0VQDYVSTYVUjYVWzYVZDYVbTYVdjYVfzYVQD8"
    "VST8VUj8VWz8VZD8VbT8Vdj8Vfz8VQAAqiQAqkgAqmwAqpAAqrQAqtgAqvwAqgAkqiQkqkgkqmwkqpAkqrQkqtgkqvwkqgBIqiRI"
    "qkhIqmxIqpBIqrRIqthIqvxIqgBsqiRsqkhsqmxsqpBsqrRsqthsqvxsqgCQqiSQqkiQqmyQqpCQqrSQqtiQqvyQqgC0qiS0qki0"
    "qmy0qpC0qrS0qti0qvy0qgDYqiTYqkjYqmzYqpDYqrTYqtjYqvzYqgD8qiT8qkj8qmz8qpD8qrT8qtj8qvz8qgAA/yQA/0gA/2wA"
    "/5AA/7QA/9gA//wA/wAk/yQk/0gk/2wk/5Ak/7Qk/9gk//wk/wBI/yRI/0hI/2xI/5BI/7RI/9hI//xI/wBs/yRs/0hs/2xs/5Bs"
    "/7Rs/9hs//xs/wCQ/ySQ/0iQ/2yQ/5CQ/7SQ/9iQ//yQ/wC0/yS0/0i0/2y0/5C0/7S0/9i0//y0/wDY/yTY/0jY/2zY/5DY/7TY"
    "/9jY//zY/wD8/yT8/0j8/2z8/5D8/7T8/9j8//z8/yH/C05FVFNDQVBFMi4wAwEAAAAh+QQEMgAfACwAAAAAIAAYAAAITAAPCBxI"
    "sKDBgwgTKlzIsGFBAwchGpT40KHFixgzakRIkWDHgR8FhtxIsqTJiCgnpjzJsqVLkCs9xnxJsybHmSJx2tzJs6LKnz4PBAQAIfkE"
    "BTIAAAAsHwAXAAEAAQAACAQAAQQEACH5BAUyAAAALAAAAAAgABgAAAhKAAEBG0gQmMCCAw8iVIiwocOHECNKnEixIkSGBDEmdKjR"
    "osePIEM+7EiSo8iTKFOeLNmQpcqXMFG6LDgzps2bIWtubImzp8+GAQEAIfkEBTIAAAAsHwAXAAEAAQAACAQAAQQEADs="
)
PHOTO_ANIMATED_WEBP = base64.b64decode(
    "UklGRtgAAABXRUJQVlA4WAoAAAACAAAAHwAAFwAAQU5JTQYAAAAAAAD/AABBTk1GUgAAAAAAAAAAAB8AABcAAPQBAAJWUDggOgAA"
    "ABADAJ0BKiAAGAAARwiFhYiZhIgCAgJ1qgP4A/oCCFkukHD+/W7z/+Rv4+dG/8jj//xKnuOJ4//8RoBBTk1GUgAAAAAAAAAAAB8A"
    "ABcAAPQBAAJWUDggOgAAANACAJ0BKiAAGAAARwiFhYiZhIgCAgJ1qgP4AgghKZ5w/v9NEv/8SqfxKp/Eqn/xKp/9GH8MP4Yf3hA="
)
THREAD_PEOPLE = {DIRECT_THREAD: [GRACE_ID], GROUP_THREAD: [GRACE_ID, ADA_ID],
                 BLOCKED_THREAD: [BLOCKED_ID], HIDDEN_THREAD: [HIDDEN_ID]}
BLOCKED_PATH = USER_PATH + "/blocked"
HIDDEN_BLOCKED = "8" * 32
VISIBLE_BLOCKED = "d" * 32
BLOCK_PATHS = {USER_PATH + "/block/" + person: person for person in (VISIBLE_BLOCKED, HIDDEN_BLOCKED)}
VISIBILITY_FIELDS = ("AppearOffline", "HideNowPlaying", "HideLastWatched")
PRIVACY_PREFS = {
    "AppearOffline": False, "HideNowPlaying": False, "HideLastWatched": True,
    "MessageNotifications": False, "HideFromLeaderboard": True, "Language": "en",
    "ServerOnlyLayout": {"Visible": ["progress", None], "Rank": 2},
}
ACCEPT_PATH = FRIENDS_PATH + "/margaret/accept"
DIRECTORY_PATH = USER_PATH + "/directory"
CARD_ROOT = "/Plugins/AchievementBadges/profiles/"
CARD_IDS = {"grace": "d" * 32, "ada": "a" * 32, "private": "c" * 32, "delayed": "6" * 32}
CARD_PATHS = {CARD_ROOT + user_id + "/summary": name for name, user_id in CARD_IDS.items()}
CARD_ITEM = "7" * 32
CARD_ITEM_PATH = "/Users/viewer/Items/" + CARD_ITEM
MANAGE_IDS = {**CARD_IDS, "margaret": "e" * 32, "katherine": "f" * 32}
MANAGE_PATHS = {FRIENDS_PATH + "/" + MANAGE_IDS[name]: MANAGE_IDS[name]
                for name in ("grace", "margaret", "katherine")}
BARBARA = "b" * 32
SEND_PATH = FRIENDS_PATH + "/" + BARBARA
DIRECTORY_IDS = {"ada": "a" * 32, "grace": "d" * 32, "margaret": "e" * 32, "katherine": "f" * 32}
DIRECTORY = [{"Id": "viewer", "Name": "Fixture Viewer"}, *[
    {"Id": user_id, "Name": name.title()} for name, user_id in DIRECTORY_IDS.items()
], {"Id": BARBARA, "Name": "Barbara"}]
FRIENDS = {
    "Friends": [
        {"UserId": "grace", "UserName": "Grace", "Online": True,
         "NowPlaying": {"Id": "episode", "Name": "Pilot", "SeriesName": "Severance"}},
        {"UserId": "ada", "UserName": "Ada", "Online": False,
         "LastWatched": {"Id": "film", "Name": "Heat"}},
        {"UserId": "private", "UserName": "Private Friend", "Online": False},
    ],
    "Incoming": [{"UserId": "margaret", "UserName": "Margaret"}],
    "Outgoing": [{"UserId": "katherine", "UserName": "Katherine"}],
}
RECAPS = {
    "week": {"MoviesWatched": 1, "TopGenres": [{"Name": "Stale Week", "Count": 1}]},
    "month": {
        "MoviesWatched": 4,
        "EpisodesWatched": 9,
        "DaysWatched": 6,
        "BadgesUnlocked": 2,
        "TopGenres": [{"Name": "Monthly Drama", "Count": 7}],
        "TopDirectors": [{"Name": "Monthly Director", "Count": 3}],
        "TopActors": [{"Name": "Monthly Lead", "Count": 5}],
    },
    "year": {"MoviesWatched": 26, "TopGenres": [{"Name": "Yearly Comedy", "Count": 9}]},
}
QUESTS = {
    "Daily": [{
        "Id": "daily-watch", "Title": "Watch two stories", "Description": "Finish four items today.",
        "Icon": "play_circle", "Reward": 25, "Target": 4, "Current": 2, "Completed": False,
    }],
    "Weekly": [{
        "Id": "weekly-series", "Title": "Try a weekly series", "Description": "Finish three episodes this week.",
        "Icon": "tv", "Reward": 100, "Target": 3, "Current": 3, "Completed": True,
    }],
}
STALE_QUESTS = {"Daily": [{**QUESTS["Daily"][0], "Title": "Stale daily quest"}], "Weekly": []}
FRESH_DAILY = [{
    "Id": "daily-fresh", "Title": "A fresh day", "Description": "Complete two new stories.",
    "Icon": "refresh", "Reward": 30, "Target": 2, "Current": 0, "Completed": False,
}]
REROLL_PATHS = {
    USER_PATH + "/quests/daily/reroll": "daily",
    USER_PATH + "/quests/weekly/reroll": "weekly",
}
STAT_PATHS = {
    USER_PATH + "/records": "records",
    USER_PATH + "/watch-clock": "watch-clock",
    "/Plugins/AchievementBadges/server/stats": "server/stats",
}
RECORDS = {
    "TotalItemsWatched": 412, "MoviesWatched": 88, "TotalHoursWatched": 433,
    "TotalMinutesWatched": 25980, "BestWatchStreak": 21, "LongestItemMinutes": 201,
    "WeekendSessions": 96, "UniqueLanguagesWatched": 5, "ReservedCounter": 9999,
}
WATCH_CLOCK = {"0": 1, "6": 3, "21": 40, "25": 999, "note": "fixture"}
SERVER_STATS = {
    "TotalUsers": 6, "TotalBadgesUnlocked": 143, "TotalItemsWatched": 2100,
    "TotalMoviesWatched": 300, "TotalSeriesCompleted": 41,
    "MostCommonBadge": "First Contact", "TotalAchievementScore": 5400,
}
SHOP_PATHS = {"/Plugins/AchievementBadges/shop/catalog": "catalog", USER_PATH + "/powerups": "powerups"}
POWER_UP_TYPES = ("XpBoost", "DoubleCredit", "StreakFreeze")
ACTIVATION_PATHS = {USER_PATH + "/powerups/use/" + kind: kind for kind in POWER_UP_TYPES}
SHOP_CATALOG = {
    "PowerUps": [
        {"Id": "pu-xp-boost-1", "Type": "XpBoost", "BundleSize": 1, "PriceScore": 50},
        {"Id": "pu-xp-boost-3", "Type": "XpBoost", "BundleSize": 3, "PriceScore": 130},
        {"Id": "pu-double-credit-1", "Type": "DoubleCredit", "BundleSize": 1, "PriceScore": 75},
        {"Id": "pu-streak-freeze-1", "Type": "StreakFreeze", "BundleSize": 1, "PriceScore": 100},
    ],
    "Cosmetics": [{"Id": "avatar-crown", "Kind": "Avatar", "DisplayName": "Fixture Crown", "PriceScore": 80}],
}


class Fixture(BaseHTTPRequestHandler):
    lock = Lock()
    week_release = Event()
    week_finished = Event()
    quest_release = Event()
    quest_finished = Event()
    reroll_release = Event()
    daily_used = Event()
    weekly_used = Event()
    stats_release = Event()
    stats_finished = Event()
    shop_release = Event()
    shop_purchased = Event()
    activation_release = Event()
    reads = []
    quest_reads = []
    stats_reads = []
    shop_reads = []
    shop_purchases = []
    power_up_uses = []
    friend_reads = []
    friend_accepts = []
    directory_reads = []
    friend_sends = []
    generic_user_reads = []
    card_reads = []
    friend_removals = []
    removed_friends = set()
    privacy_reads = []
    privacy_posts = []
    notification_trace = []
    block_reads = []
    block_writes = []
    inbox_reads = []
    thread_reads = []
    message_reads = []
    history_limits = []
    message_posts = []
    direct_requests = []
    group_posts = []
    group_renames = []
    group_adds = []
    group_removals = []
    group_leaves = []
    photo_reads = []
    photo_redirect_follows = []
    photo_uploads = []
    photo_sends = []
    photo_write_order = []
    message_edits = []
    message_deletes = []
    deleted_message_photos = []
    conversation_clears = []
    cleared_messages = []
    cleared_photos = []
    thread_release = Event()
    thread_finished = Event()
    card_media_reads = []
    card_release = Event()
    card_finished = Event()
    writes = []

    def reply(self, payload, status=200):
        body = json.dumps(payload).encode()
        try:
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def authorized(self):
        return 'Token="fixture-viewer"' in self.headers.get("Authorization", "")

    def do_POST(self):
        route = urlsplit(self.path)
        path = route.path
        if path == "/fixture/notification-phase" and self.server.friends_mode == "notifications":
            phase = parse_qs(route.query).get("phase", [""])[0]
            if phase not in {"fresh", "ignored", "open", "muted", "resumed",
                             "banner-group", "banner-dismiss", "banner-refuse"}:
                return self.reply({}, 400)
            with self.lock:
                self.server.notification_phase = phase
                self.notification_trace.append("phase:" + phase)
            return self.reply({})
        if path == "/fixture/notification-open-block" and self.server.friends_mode == "notifications":
            action = parse_qs(route.query).get("action", [""])[0]
            if action == "arm":
                with self.lock:
                    self.server.banner_block_armed = True
                return self.reply({})
            if action == "release":
                with self.lock:
                    self.server.blocked_users = [*self.server.blocked_users, GRACE_ID]
                    self.server.banner_block_release.set()
                return self.reply({})
            return self.reply({}, 400)
        if path == "/fixture/publish-message" and self.server.friends_mode == "messagepoll":
            return self.publish_message(route.query)
        if path == "/Users/AuthenticateByName":
            body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))))
            if body == {"Username": "viewer", "Pw": ""}:
                self.reply({"User": {"Id": "viewer", "Name": "Fixture Viewer"}, "AccessToken": "fixture-viewer"})
            elif body == {"Username": "peer", "Pw": ""} and self.server.friends_mode == "notifications":
                with self.lock:
                    self.notification_trace.append("login:peer")
                self.reply({"User": {"Id": "peer", "Name": "Fixture Peer"}, "AccessToken": "fixture-peer"})
            else:
                self.reply({}, 401)
        elif path == USER_PATH + "/login-ping" and self.authorized():
            self.reply({})
        elif path in REROLL_PATHS and self.server.quests_mode in ("reroll", "reroll404"):
            self.reroll(path, route.query)
        elif path == USER_PATH + "/shop/purchase" and self.server.shop_mode:
            self.purchase(path, route.query)
        elif path in ACTIVATION_PATHS and self.server.shop_mode == "activation":
            self.activate(path, route.query)
        elif path == ACCEPT_PATH and self.server.friends_mode == "ready":
            self.accept_friend(route.query)
        elif path == SEND_PATH and self.server.friends_mode == "directory":
            self.send_friend(route.query)
        elif path == PRIVACY_PATH and self.server.friends_mode in ("privacy", "notifications"):
            self.save_privacy(route.query)
        elif path in BLOCK_PATHS and self.server.friends_mode in ("blocking", *DIRECT_BLOCK_MODES):
            self.change_block(path, route.query)
        elif path == CONVERSATIONS_PATH + GROUP_THREAD + "/members/" + BARBARA and self.server.friends_mode in GROUP_ADD_MODES:
            self.add_group_member(route.query)
        elif path == CONVERSATIONS_PATH + GROUP_THREAD + "/rename" and self.server.friends_mode in GROUP_INFO_MODES:
            self.rename_group(route.query)
        elif path == CONVERSATIONS_PATH.rstrip("/") and self.server.friends_mode in GROUP_MODES:
            self.create_group(route.query)
        elif path == CONVERSATIONS_PATH + DIRECT_THREAD + "/messages" and self.server.friends_mode == "sending":
            self.send_text(route.query)
        elif path == PHOTO_UPLOAD_PATH and self.server.friends_mode == "photosend":
            self.upload_photo(route.query)
        elif path == CONVERSATIONS_PATH + GROUP_THREAD + "/messages" and self.server.friends_mode == "photosend":
            self.send_photo(route.query)
        else:
            self.record_write()

    def record_write(self):
        with self.lock:
            self.writes.append(f"{self.command} {urlsplit(self.path).path}")
        self.reply({}, 404)

    do_PUT = record_write
    do_PATCH = record_write
    def do_PATCH(self):
        url = urlsplit(self.path)
        if url.path != USER_PATH + "/messages/" + "7" * 32 or self.server.friends_mode != "messageedit":
            return self.record_write()
        if url.query or not self.authorized():
            return self.record_write()
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))))
        with self.lock:
            self.message_edits.append({"path": url.path, **body})
            message = self.server.message_fixture[-1]
            if body != {"Text": "Updated fixture caption"} or len(self.message_edits) != 1:
                return self.reply({"Success": False})
            message["text"] = body["Text"]
            message["editedAt"] = datetime.now(timezone.utc).isoformat()
            self.reply({"Success": True, "Updated": message})

    def do_DELETE(self):
        url = urlsplit(self.path)
        if self.server.friends_mode == "messageclear" and url.path.startswith(CONVERSATIONS_PATH):
            return self.clear_conversation(url)
        if self.server.friends_mode == "messagedelete" and url.path.startswith(USER_PATH + "/messages/by-id/"):
            return self.delete_message(url)
        if self.server.friends_mode in GROUP_LEAVE_MODES and url.path == CONVERSATIONS_PATH + GROUP_THREAD + "/members/viewer":
            return self.leave_group(url.query)
        target = ADA_ID if self.server.friends_mode == "groupdissolve" else GRACE_ID
        if self.server.friends_mode in GROUP_REMOVE_MODES and url.path == CONVERSATIONS_PATH + GROUP_THREAD + "/members/" + target:
            return self.remove_group_member(target, url.query)
        if url.path in BLOCK_PATHS and self.server.friends_mode == "blocking":
            return self.change_block(url.path, url.query)
        target = MANAGE_PATHS.get(url.path)
        if (self.server.friends_mode != "manage" or target is None or url.query or not self.authorized()
                or int(self.headers.get("Content-Length", "0")) != 0):
            return self.record_write()
        with self.lock:
            changed = target not in self.removed_friends
            self.removed_friends.add(target)
            self.friend_removals.append(f"DELETE {url.path}")
            self.reply({"Success": changed, "Message": "Removed."})

    def do_GET(self):
        url = urlsplit(self.path)
        if url.path == "/fixture/state":
            with self.lock:
                self.reply({"reads": self.reads, "writes": self.writes, "weekFinished": self.week_finished.is_set(),
                            "questReads": self.quest_reads, "questFinished": self.quest_finished.is_set(),
                            "statsReads": self.stats_reads, "statsFinished": self.stats_finished.is_set(),
                            "shopReads": self.shop_reads, "shopPurchases": self.shop_purchases,
                            "powerUpUses": self.power_up_uses, "friendReads": self.friend_reads,
                            "friendAccepts": self.friend_accepts, "directoryReads": self.directory_reads,
                            "friendSends": self.friend_sends, "genericUserReads": self.generic_user_reads,
                            "cardReads": self.card_reads, "cardMediaReads": self.card_media_reads,
                            "cardFinished": self.card_finished.is_set(), "friendRemovals": self.friend_removals,

                            "privacyReads": self.privacy_reads, "privacyPosts": self.privacy_posts,
                            "notificationTrace": self.notification_trace,
                            "notificationPreferences": self.server.privacy_prefs if self.server.friends_mode == "notifications" else {},
                            "blockReads": self.block_reads, "blockWrites": self.block_writes,
                            "inboxReads": self.inbox_reads, "threadReads": self.thread_reads, "messageReads": self.message_reads,
                            "threadFinished": self.thread_finished.is_set(), "historyLimits": self.history_limits,
                            "messagePosts": self.message_posts, "directRequests": self.direct_requests,
                            "groupPosts": self.group_posts, "groupRenames": self.group_renames,
                            "groupAdds": self.group_adds, "groupRemovals": self.group_removals,
                            "groupLeaves": self.group_leaves, "photoReads": self.photo_reads,
                            "photoRedirectFollows": self.photo_redirect_follows, "photoUploads": self.photo_uploads,
                            "photoSends": self.photo_sends, "photoWriteOrder": self.photo_write_order,
                            "messageEdits": self.message_edits, "messageDeletes": self.message_deletes,
                            "deletedMessagePhotos": self.deleted_message_photos,
                            "conversationClears": self.conversation_clears, "clearedMessages": self.cleared_messages,
                            "clearedPhotos": self.cleared_photos,
                            "groupHistoryCount": len(self.server.group_history_messages)})
        elif url.path == "/fixture/redirect-photo" and self.server.friends_mode == "photos":
            with self.lock:
                self.photo_redirect_follows.append(bool(self.headers.get("Authorization")))
            self.reply({})
        elif url.path == "/fixture/redirect-animated-photo" and self.server.friends_mode == "photoanimation":
            with self.lock:
                self.photo_redirect_follows.append(bool(self.headers.get("Authorization")))
            self.photo_response(PHOTO_ANIMATED_GIF, "image/gif")
        elif url.path == "/fixture/release-thread":
            self.thread_release.set()
            self.reply({})
        elif url.path == "/fixture/release-card":
            self.card_release.set()
            self.reply({})
        elif url.path == "/fixture/release-week":
            self.week_release.set()
            self.reply({})
        elif url.path == "/fixture/release-quest":
            self.quest_release.set()
            self.reply({})
        elif url.path == "/fixture/release-reroll":
            self.reroll_release.set()
            self.reply({})
        elif url.path == "/fixture/release-stats":
            self.stats_release.set()
            self.reply({})
        elif url.path == "/fixture/release-shop":
            self.shop_release.set()
            self.reply({})
        elif url.path == "/fixture/release-activation":
            self.activation_release.set()
            self.reply({})
        elif url.path == "/System/Info/Public":
            self.reply({"ServerName": "Achievement Recap Fixture", "Version": "12.4.0"})
        elif self.server.friends_mode in GROUP_LEAVE_MODES and url.path.startswith(REMAINING_PATH + "/"):
            self.remaining_group(url.path, url.query)
        elif self.server.friends_mode == "notifications" and 'Token="fixture-peer"' in self.headers.get("Authorization", ""):
            return self.notification_peer(url.path)
        elif not self.authorized():
            self.reply({}, 401)
        elif url.path == "/Plugins/AchievementBadges/public-config":
            self.reply({"LeaderboardEnabled": False, "ForcePrivacyMode": self.server.stats_mode not in ("ready", "held", "empty")
                        and self.server.friends_mode not in ("cards", "manage", "blocking", "dmnew", "dmexisting"),
                        "QuestsEnabled": self.server.quests_mode != "disabled",
                        "FriendsEnabled": self.server.friends_mode != "off",
                        "FriendsDisabledForMe": self.server.friends_mode == "restricted", "FriendsSimpleMode": False})
        elif url.path == USER_PATH + "/summary":
            self.reply({"Score": 12, "Unlocked": 1, "Total": 5})
        elif url.path == USER_PATH:
            self.reply([])
        elif url.path == USER_PATH + "/recap":
            self.recap(parse_qs(url.query))
        elif url.path == USER_PATH + "/quests":
            self.quests(url.query)
        elif url.path in STAT_PATHS:
            self.stats(STAT_PATHS[url.path], url.query)
        elif url.path == FRIENDS_PATH:
            self.friends(url.query)
        elif url.path == PRIVACY_PATH:
            self.privacy(url.query)
        elif url.path == BLOCKED_PATH:
            self.blocked_users(url.query)
        elif url.path == THREADS_PATH:
            self.inbox(url.query)
        elif self.server.friends_mode in ("photos", "photoanimation") and url.path.startswith(PHOTO_PATH):
            self.photo(url.path.removeprefix(PHOTO_PATH), url.query)
        elif url.path == USER_PATH + "/messages/" + GRACE_ID and self.server.friends_mode in ("dmnew", "dmexisting"):
            self.resolve_direct(url.query)
        elif url.path.startswith(CONVERSATIONS_PATH) or url.path.startswith(USER_PATH + "/messages/"):
            tail = url.path.removeprefix(CONVERSATIONS_PATH)
            if tail == CREATED_GROUP and self.server.group_created:
                self.created_group(url.query)
            elif tail in THREAD_PEOPLE and self.server.friends_mode in ("inbox", "inboxheld", "history", "sending", "dmnew", "dmexisting", *GROUP_MODES, *GROUP_INFO_MODES, *GROUP_ADD_MODES, *GROUP_REMOVE_MODES, *GROUP_LEAVE_MODES, *DIRECT_BLOCK_MODES, "photos", "photosend", "messageedit", "messagedelete", "messagereceipts", "messageclear", "photoanimation", "messagepoll", "notifications"):
                self.thread(tail, url.query)
            elif tail == GROUP_THREAD + "/messages" and self.server.friends_mode == "history":
                self.history(url.query)
            elif tail == GROUP_THREAD + "/messages" and self.server.friends_mode == "photos":
                self.photo_history(url.query)
            elif tail == GROUP_THREAD + "/messages" and self.server.friends_mode == "photoanimation":
                self.animated_photo_history(url.query)
            elif tail == GROUP_THREAD + "/messages" and self.server.friends_mode == "photosend":
                self.photo_send_history(url.query)
            elif tail == GROUP_THREAD + "/messages" and self.server.friends_mode in ("messageedit", "messagedelete", "messagereceipts", "messageclear", "photoanimation", "messagepoll", "notifications"):
                self.message_fixture_history(url.query)
            elif tail == GROUP_THREAD + "/messages" and self.server.friends_mode in (*GROUP_ADD_MODES, *GROUP_REMOVE_MODES, *GROUP_LEAVE_MODES, *DIRECT_BLOCK_MODES, "photos", "photosend"):
                self.group_add_history(url.query)
            elif tail == DIRECT_THREAD + "/messages" and self.server.friends_mode in ("sending", *DIRECT_BLOCK_MODES):
                self.sent_history(url.query)
            elif tail == CREATED_DM and self.server.direct_created:
                self.created_direct(url.query)
            elif tail == CREATED_DM + "/messages" and self.server.direct_created:
                self.empty_direct_history(url.query)
            else:
                with self.lock:
                    self.message_reads.append(url.path)
                self.reply({}, 404)
        elif url.path == DIRECTORY_PATH:
            self.directory(url.query)
        elif self.server.friends_mode in ("cards", "manage", "blocking", "dmnew", "dmexisting") and url.path in CARD_PATHS:
            self.card(CARD_PATHS[url.path], url.query)
        elif self.server.friends_mode == "cards" and url.path == CARD_ITEM_PATH:
            with self.lock:
                self.card_media_reads.append(url.path)
            self.reply({"Id": CARD_ITEM, "Name": "Pilot", "Type": "Episode", "SeriesName": "Severance"})
        elif url.path == "/Users":
            with self.lock:
                self.generic_user_reads.append(url.path)
            self.reply([{"Id": "c" * 32, "Name": "Hidden Profile"}])
        elif url.path in SHOP_PATHS:
            self.shop(SHOP_PATHS[url.path], url.query)
        elif url.path == "/Users/Me":
            self.reply({"Id": "viewer", "Name": "Fixture Viewer", "Policy": {"IsAdministrator": False}})
        elif url.path.startswith(("/Users/viewer/Items", "/Users/viewer/Views", "/UserItems/Resume", "/Items", "/Shows")):
            self.reply({"Items": [], "TotalRecordCount": 0})
        else:
            self.reply({}, 404)

    def friends(self, query):
        with self.lock:
            self.friend_reads.append(f"GET {FRIENDS_PATH}")
            if query or self.server.friends_mode not in ("ready", "simple", "directory", "directory404", "cards", "manage", "privacy",
                                                        "privacy404", "blocking", "inbox", "inboxheld", "history", "sending", "dmnew", "dmexisting", *GROUP_MODES, *GROUP_INFO_MODES, *GROUP_ADD_MODES, *GROUP_REMOVE_MODES, *GROUP_LEAVE_MODES, *DIRECT_BLOCK_MODES, "photos", "photosend", "messageedit", "messagedelete", "messagereceipts", "messageclear", "photoanimation", "messagepoll", "notifications"):
                return self.reply({}, 404)
            payload = {**FRIENDS, "SimpleMode": self.server.friends_mode == "simple"}
            if self.friend_accepts:
                payload["Incoming"] = []
                payload["Friends"] = [*FRIENDS["Friends"],
                                      {"UserId": "margaret", "UserName": "Margaret", "Online": False}]
            if self.server.friends_mode in ("directory", "directory404"):
                for group in ("Friends", "Incoming", "Outgoing"):
                    payload[group] = [{**row, "UserId": DIRECTORY_IDS.get(row["UserId"], row["UserId"])}
                                      for row in payload[group]]
            if self.server.friends_mode in ("cards", "blocking", "sending", "dmnew", "dmexisting"):
                payload["Friends"] = [{**row, "UserId": CARD_IDS[row["UserId"]]} for row in FRIENDS["Friends"]]
                payload["Friends"][0]["NowPlaying"] = {**payload["Friends"][0]["NowPlaying"], "Id": CARD_ITEM}
                payload["Friends"].append({"UserId": CARD_IDS["delayed"], "UserName": "Delayed Friend", "Online": False})
            if self.server.friends_mode in (*GROUP_MODES, *GROUP_ADD_MODES, *GROUP_REMOVE_MODES, *GROUP_LEAVE_MODES, *DIRECT_BLOCK_MODES, "photos", "photosend", "messageedit", "messagedelete", "messagereceipts", "messageclear", "photoanimation", "messagepoll", "notifications"):
                payload["Friends"] = [{**row, "UserId": CARD_IDS[row["UserId"]]} for row in FRIENDS["Friends"]]
                payload["Friends"].append({"UserId": BLOCKED_ID, "UserName": "Blocked Identity", "Online": False})
            if self.server.friends_mode in GROUP_ADD_MODES:
                payload["Friends"].append({"UserId": BARBARA, "UserName": "Barbara", "Online": True})
            if self.server.friends_mode == "manage":
                for group in ("Friends", "Incoming", "Outgoing"):
                    payload[group] = [{**row, "UserId": MANAGE_IDS[row["UserId"]]} for row in FRIENDS[group]
                                      if MANAGE_IDS[row["UserId"]] not in self.removed_friends]
            if self.friend_sends:
                payload["Outgoing"].append({"UserId": BARBARA, "UserName": "Barbara"})
            self.reply(payload)

    def notification_peer(self, path):
        if path == "/Users/Me":
            return self.reply({"Id": "peer", "Name": "Fixture Peer", "Policy": {"IsAdministrator": False}})
        if path == "/Plugins/AchievementBadges/public-config":
            return self.reply({"FriendsEnabled": True, "FriendsDisabledForMe": True, "ForcePrivacyMode": True})
        if path.startswith(("/Users/peer/Items", "/Users/peer/Views", "/UserItems/Resume", "/Items", "/Shows")):
            return self.reply({"Items": [], "TotalRecordCount": 0})
        with self.lock:
            if "preferences" in path or "messages/threads" in path:
                self.notification_trace.append("unexpected-peer-social-read:" + path)
        return self.reply({}, 404)

    def notification_rows(self):
        phase = self.server.notification_phase
        self.notification_trace.append("threads:" + phase)
        dates = {name: index for index, name in enumerate(("baseline", "fresh", "ignored", "open", "muted", "resumed",
                                                    "banner-group", "banner-dismiss", "banner-refuse"), 1)}
        direct_text = {
            "baseline": "Historical fixture message", "fresh": "Verified incoming fixture message",
            "ignored": "Own fixture message", "open": "Read while open fixture message",
            "muted": "Muted fixture message", "resumed": "Re-enabled incoming fixture message",
            "banner-group": "Older direct fixture message", "banner-dismiss": "Dismiss fixture message",
            "banner-refuse": "Held permission fixture message",
        }
        rows = [
            (DIRECT_THREAD, GRACE_ID, direct_text[phase], phase == "ignored",
             0 if phase in {"ignored", "banner-group"} else dates[phase]),
            (BLOCKED_THREAD, BLOCKED_ID, "Blocked preview only", False, dates[phase]),
            (HIDDEN_THREAD, HIDDEN_ID, "Undisclosed preview only", False, dates[phase]),
        ]
        threads = [
            {"conversationId": identifier, "type": "dm", "otherUserId": user,
             "participants": [{"userId": user}], "lastAt": f"2026-12-0{dates[phase]}T00:00:00Z",
             "lastMessage": message, "lastFromMe": own, "unreadCount": count}
            for identifier, user, message, own, count in rows
        ]
        if phase == "banner-group":
            threads.append({"conversationId": GROUP_THREAD, "type": "group", "title": self.server.group_title,
                            "participants": [{"userId": user} for user in THREAD_PEOPLE[GROUP_THREAD]],
                            "lastAt": "2026-12-07T00:00:01Z", "lastMessage": "Group fixture message",
                            "lastFromMe": False, "unreadCount": 1})
        return {"Threads": threads}

    def inbox(self, query):
        with self.lock:
            self.inbox_reads.append(f"GET {THREADS_PATH}")
            if not query and self.server.friends_mode == "notifications":
                return self.reply(self.notification_rows())
            if query or self.server.friends_mode not in ("inbox", "inboxheld", "history", "sending", "dmnew", "dmexisting", *GROUP_MODES, *GROUP_INFO_MODES, *GROUP_ADD_MODES, *GROUP_REMOVE_MODES, *GROUP_LEAVE_MODES, *DIRECT_BLOCK_MODES, "photos", "photosend", "messageedit", "messagedelete", "messagereceipts", "messageclear", "photoanimation", "messagepoll", "notifications"):
                return self.reply({}, 404)
            names = {GRACE_ID: "Untrusted Grace Name", ADA_ID: "Untrusted Ada Name",
                     BLOCKED_ID: "Blocked Identity", HIDDEN_ID: "Hidden Identity", BARBARA: "Untrusted Barbara Name"}
            snippets = {DIRECT_THREAD: "Bring popcorn", GROUP_THREAD: "[image]", BLOCKED_THREAD: "Blocked preview",
                        HIDDEN_THREAD: "Hidden preview"}
            summaries = []
            for index, (identifier, people) in enumerate(THREAD_PEOPLE.items()):
                if identifier == DIRECT_THREAD and self.server.friends_mode == "dmnew":
                    continue
                is_group = identifier == GROUP_THREAD
                if is_group and ((self.server.friends_mode == "groupdissolve" and self.server.group_member_removed)
                                 or self.server.group_viewer_left):
                    continue
                if is_group and self.server.friends_mode in ("history", *GROUP_INFO_MODES, *GROUP_ADD_MODES, *GROUP_REMOVE_MODES, *GROUP_LEAVE_MODES, *DIRECT_BLOCK_MODES, "photos", "photosend", "messageedit", "messagedelete", "messagereceipts", "messageclear", "photoanimation", "messagepoll", "notifications"):
                    people = self.group_roster(people)
                unread = 2 if identifier == DIRECT_THREAD else 0
                if is_group and self.server.friends_mode == "history":
                    unread = 1 if self.history_limits else 4
                last_text = "Visible recent fixture message" if is_group and self.server.friends_mode == "history" else snippets[identifier]
                sent = identifier == DIRECT_THREAD and self.server.friends_mode == "sending" and self.server.sent_messages
                if sent:
                    last_text = self.server.sent_messages[-1]["text"]
                    unread = 0
                if is_group and self.server.friends_mode == "photosend" and self.server.sent_photo:
                    last_text = self.server.sent_photo["text"]
                    unread = 0
                summaries.append({"conversationId": identifier, "type": "group" if is_group else "dm",
                                  "title": self.server.group_title if is_group else None,
                                  "otherUserId": people[0], "otherUserName": names[people[0]],
                                  "participants": [{"userId": person, "userName": names[person]} for person in people],
                                  "lastMessage": last_text,
                                  "lastFromMe": bool(sent or (is_group and self.server.friends_mode != "history")),
                                  "hasAttachment": is_group and self.server.friends_mode != "history",
                                  "unreadCount": unread,
                                  "lastAt": f"2026-12-10T00:00:0{len(THREAD_PEOPLE) - index}.0000000Z"})
            if self.server.group_created:
                summaries.append({"conversationId": CREATED_GROUP, "type": "group", "title": "Movie Crew",
                                  "participants": [{"userId": person} for person in (ADA_ID, GRACE_ID)],
                                  "lastMessage": "", "unreadCount": 0})
            self.reply({"Threads": summaries})

    def thread(self, identifier, query):
        with self.lock:
            self.thread_reads.append(f"GET {CONVERSATIONS_PATH}{identifier}")
        held = self.server.friends_mode == "inboxheld" and identifier == GROUP_THREAD
        if held:
            self.thread_release.wait(timeout=30)
        if query:
            return self.reply({"Success": False}, 404)
        people = THREAD_PEOPLE[identifier]
        if identifier == GROUP_THREAD and ((self.server.friends_mode == "groupdissolve" and self.server.group_member_removed)
                                          or self.server.group_viewer_left):
            return self.reply({"Success": False, "Message": "Not found or not a participant."})
        if self.server.friends_mode in ("history", *GROUP_INFO_MODES, *GROUP_ADD_MODES, *GROUP_REMOVE_MODES, *GROUP_LEAVE_MODES, *DIRECT_BLOCK_MODES, "photos", "photosend", "messageedit", "messagedelete", "messagereceipts", "messageclear", "photoanimation", "messagepoll") and identifier == GROUP_THREAD:
            people = self.group_roster(people)
        is_removal = identifier == GROUP_THREAD and self.server.friends_mode in GROUP_REMOVE_MODES
        admins = [GRACE_ID] if is_removal and GRACE_ID in people else [] if is_removal else [ADA_ID]
        owner = "viewer" if is_removal else GRACE_ID
        if identifier == GROUP_THREAD and self.server.friends_mode in GROUP_LEAVE_MODES:
            owner = "viewer" if self.server.friends_mode == "groupleave" else ADA_ID
            admins = [GRACE_ID] if self.server.friends_mode == "groupleave" else ["viewer"]
        self.reply({"Success": True, "Conversation": {"id": identifier,
                    "type": "group" if identifier == GROUP_THREAD else "dm",
                    "title": "Late thread" if held else self.server.group_title if identifier == GROUP_THREAD else None,
                    "participantIds": ["viewer", *people],
                    "createdByUserId": owner, "adminIds": admins}})
        if held:
            self.thread_finished.set()

    def delete_message(self, url):
        expected = USER_PATH + "/messages/by-id/" + "7" * 32
        if url.path != expected or url.query or not self.authorized() or int(self.headers.get("Content-Length", "0")):
            return self.record_write()
        with self.lock:
            self.message_deletes.append(f"DELETE {url.path}")
            message = next((row for row in self.server.message_fixture if row["id"] == "7" * 32), None)
            if message is None or message["fromUserId"] != "viewer":
                return self.reply({"Success": False})
            self.server.message_fixture.remove(message)
            self.deleted_message_photos.append(message["attachmentId"])
            self.reply({"Message": "Synthetic receipt loss after deleting."}, status=503)

    def clear_conversation(self, url):
        expected = CONVERSATIONS_PATH + GROUP_THREAD + "/clear"
        if url.path != expected or url.query or not self.authorized() or int(self.headers.get("Content-Length", "0")):
            return self.record_write()
        with self.lock:
            self.conversation_clears.append(f"DELETE {url.path}")
            self.cleared_messages.extend(row["id"] for row in self.server.message_fixture)
            self.cleared_photos.extend(row["attachmentId"] for row in self.server.message_fixture if "attachmentId" in row)
            self.server.message_fixture.clear()
            self.reply({"Message": "Synthetic receipt loss after clearing."}, status=503)

    def publish_message(self, query):
        phase = parse_qs(query).get("phase", [])
        entries = {"foreground": ("6", "Foreground fixture arrived"),
                   "background": ("7", "Background fixture waits"),
                   "dismissed": ("8", "Dismissed fixture waits")}
        if len(phase) != 1 or phase[0] not in entries:
            return self.reply({}, 400)
        digit, text = entries[phase[0]]
        with self.lock:
            self.server.message_fixture.append({"id": digit * 32, "conversationId": GROUP_THREAD,
                                                "fromUserId": GRACE_ID, "text": text})
            self.reply({"Success": True})

    def message_fixture_history(self, query):
        if parse_qs(query) != {"limit": ["200"]}:
            return self.reply({}, 400)
        with self.lock:
            self.history_limits.append(200)
            self.reply({"Messages": self.server.message_fixture})

    def upload_photo(self, query):
        with self.lock:
            self.photo_write_order.append("upload")
        size = int(self.headers.get("Content-Length", "0"))
        content_type = self.headers.get("Content-Type", "")
        if query or not self.authorized() or not 0 < size < 1024 * 1024 or not content_type.startswith("multipart/form-data;"):
            return self.record_write()
        envelope = f"Content-Type: {content_type}\r\nMIME-Version: 1.0\r\n\r\n".encode() + self.rfile.read(size)
        message = BytesParser(policy=policy.default).parsebytes(envelope)
        parts = list(message.iter_parts())
        if not message.is_multipart() or len(parts) != 1:
            return self.reply({"Success": False})
        photo = parts[0]
        data = photo.get_payload(decode=True)
        mime = photo.get_content_type()
        if photo.get_param("name", header="content-disposition") != "file" or mime != "image/png" or data != PHOTO_COMPOSE_PNG:
            return self.reply({"Success": False})
        with self.lock:
            self.photo_uploads.append({"field": "file", "mime": mime, "bytes": len(data)})
        self.reply({"Success": True, "Attachment": {"id": PHOTO_UPLOAD_ID, "uploadedBy": "viewer",
                                                     "mimeType": mime, "sizeBytes": len(data)}})

    def send_photo(self, query):
        with self.lock:
            self.photo_write_order.append("send")
        if query or not self.authorized():
            return self.record_write()
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))))
        with self.lock:
            if not self.photo_uploads or body != {"Text": "Fixture caption", "AttachmentId": PHOTO_UPLOAD_ID}:
                return self.reply({"Success": False})
            self.photo_sends.append(body)
            self.server.sent_photo = {"id": "7" * 32, "conversationId": GROUP_THREAD, "fromUserId": "viewer",
                                      "text": body["Text"], "attachmentId": PHOTO_UPLOAD_ID}
            self.reply({"Success": True, "Sent": self.server.sent_photo})

    def photo_send_history(self, query):
        if parse_qs(query) != {"limit": ["200"]}:
            return self.reply({}, 400)
        with self.lock:
            self.history_limits.append(200)
            self.reply({"Messages": [self.server.sent_photo] if self.server.sent_photo else []})

    def photo_history(self, query):
        if parse_qs(query) != {"limit": ["200"]}:
            return self.reply({}, 400)
        with self.lock:
            self.history_limits.append(200)
        entries = [("1", GRACE_ID, "photo-good", "Photo from Grace"),
                   ("2", "viewer", "photo-redirect", ""),
                   ("3", "viewer", "photo-oversized", ""),
                   ("4", ADA_ID, "photo-mismatch", ""),
                   ("5", BLOCKED_ID, "photo-blocked", "Blocked caption"),
                   ("6", HIDDEN_ID, "photo-unknown", "Unknown caption")]
        self.reply({"Messages": [{"id": digit * 32, "conversationId": GROUP_THREAD,
                                  "fromUserId": sender, "attachmentId": identifier, "text": text}
                                 for digit, sender, identifier, text in entries]})

    def animated_photo_history(self, query):
        if parse_qs(query) != {"limit": ["200"]}:
            return self.reply({}, 400)
        with self.lock:
            self.history_limits.append(200)
        entries = [("1", GRACE_ID, "animation-gif"), ("2", ADA_ID, "animation-webp"),
                   ("3", "viewer", "animation-mismatch"), ("4", "viewer", "animation-redirect")]
        self.reply({"Messages": [{"id": digit * 32, "conversationId": GROUP_THREAD,
                                  "fromUserId": sender, "attachmentId": identifier, "text": ""}
                                 for digit, sender, identifier in entries]})

    def photo_response(self, payload, mime):
        self.send_response(200)
        self.send_header("Content-Type", mime)
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def photo(self, identifier, query):
        if query:
            return self.reply({}, 400)
        with self.lock:
            self.photo_reads.append(f"GET {PHOTO_PATH}{identifier}")
        if identifier in ("photo-redirect", "animation-redirect"):
            endpoint = "redirect-animated-photo" if identifier == "animation-redirect" else "redirect-photo"
            self.send_response(302)
            self.send_header("Location", f"http://localhost:{self.server.server_address[1]}/fixture/{endpoint}")
            self.end_headers()
            return
        if identifier == "animation-gif":
            return self.photo_response(PHOTO_ANIMATED_GIF, "image/gif")
        if identifier == "animation-webp":
            return self.photo_response(PHOTO_ANIMATED_WEBP, "image/webp")
        if identifier == "animation-mismatch":
            return self.photo_response(PHOTO_ANIMATED_GIF, "image/png")
        if identifier not in ("photo-good", "photo-oversized", "photo-mismatch"):
            return self.reply({}, 404)
        self.send_response(200)
        self.send_header("Content-Type", "image/jpeg" if identifier == "photo-mismatch" else "image/png")
        count = 8 * 1024 * 1024 + 1 if identifier == "photo-oversized" else len(PHOTO_PNG)
        self.send_header("Content-Length", str(count))
        self.end_headers()
        if identifier != "photo-oversized":
            self.wfile.write(PHOTO_PNG)

    def group_roster(self, people):
        if self.server.friends_mode == "groupleave":
            return [GRACE_ID, ADA_ID]
        if self.server.friends_mode == "groupleavelost":
            return [ADA_ID]
        if self.server.friends_mode == "groupdissolve":
            return [] if self.server.group_member_removed else [ADA_ID]
        roster = [*people, HIDDEN_ID, BLOCKED_ID, *([BARBARA] if self.server.group_member_added else [])]
        return [person for person in roster if person != self.server.group_member_removed]

    def leave_group(self, query):
        if query or not self.authorized() or int(self.headers.get("Content-Length", "0")) != 0:
            return self.record_write()
        with self.lock:
            self.group_leaves.append(f"DELETE {CONVERSATIONS_PATH}{GROUP_THREAD}/members/viewer")
            self.server.group_viewer_left = True
            if self.server.friends_mode == "groupleavelost":
                self.server.group_history_messages.clear()
                return self.reply({}, 503)
        self.reply({"Success": True})

    def remaining_group(self, path, query):
        if 'Token="fixture-remaining"' not in self.headers.get("Authorization", ""):
            return self.reply({}, 401)
        with self.lock:
            if not self.server.group_viewer_left:
                return self.reply({}, 409)
            survives = self.server.friends_mode == "groupleave"
            if path == REMAINING_PATH + "/messages/threads" and not query:
                return self.reply({"Threads": [{"conversationId": GROUP_THREAD, "title": "Film Club"}] if survives else []})
            if path == REMAINING_PATH + "/conversations/" + GROUP_THREAD and not query:
                if not survives:
                    return self.reply({"Success": False, "Message": "Not found or not a participant."})
                return self.reply({"Success": True, "Conversation": {"id": GROUP_THREAD, "type": "group",
                                  "title": "Film Club", "createdByUserId": "viewer",
                                  "participantIds": [GRACE_ID, ADA_ID], "adminIds": [GRACE_ID]}})
            if path == REMAINING_PATH + "/conversations/" + GROUP_THREAD + "/messages" and parse_qs(query) == {"limit": ["200"]}:
                return self.reply({"Messages": self.server.group_history_messages})
        self.reply({}, 404)

    def remove_group_member(self, target, query):
        if query or not self.authorized() or int(self.headers.get("Content-Length", "0")) != 0:
            return self.record_write()
        with self.lock:
            self.group_removals.append(f"DELETE {CONVERSATIONS_PATH}{GROUP_THREAD}/members/{target}")
            self.server.group_member_removed = target
            if self.server.friends_mode == "groupdissolve":
                self.server.group_history_messages.clear()
                return self.reply({}, 503)
        self.reply({"Success": True})

    def add_group_member(self, query):
        if query or not self.authorized() or int(self.headers.get("Content-Length", "0")) != 0:
            return self.record_write()
        with self.lock:
            self.group_adds.append(f"POST {CONVERSATIONS_PATH}{GROUP_THREAD}/members/{BARBARA}")
            self.server.group_member_added = True
            if self.server.friends_mode == "groupaddlost":
                return self.reply({}, 503)
        self.reply({"Success": True})

    def group_add_history(self, query):
        if parse_qs(query) != {"limit": ["200"]}:
            return self.reply({}, 400)
        with self.lock:
            self.history_limits.append(200)
        self.reply({"Messages": self.server.group_history_messages})

    def rename_group(self, query):
        if query or not self.authorized():
            return self.record_write()
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))))
        with self.lock:
            self.group_renames.append(body)
            if body != {"Title": "Weekend Club"}:
                return self.reply({"Success": False})
            self.server.group_title = body["Title"]
            if self.server.friends_mode == "grouprenamelost":
                return self.reply({}, 503)
        self.reply({"Success": True})

    def create_group(self, query):
        if query or not self.authorized():
            return self.record_write()
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))))
        with self.lock:
            self.group_posts.append(body)
            if body != {"Title": "Movie Crew", "ParticipantIds": [ADA_ID, GRACE_ID]}:
                return self.reply({"Success": False})
            self.server.group_created = True
            if self.server.friends_mode == "grouplost":
                return self.reply({}, 503)
        self.reply({"Success": True, "Conversation": self.group_metadata()})

    def group_metadata(self):
        return {"id": CREATED_GROUP, "type": "group", "title": "Movie Crew",
                "participantIds": ["viewer", ADA_ID, GRACE_ID], "createdByUserId": "viewer"}

    def created_group(self, query):
        with self.lock:
            self.thread_reads.append(f"GET {CONVERSATIONS_PATH}{CREATED_GROUP}")
        self.reply({"Success": True, "Conversation": self.group_metadata()} if not query else {}, 400 if query else 200)

    def resolve_direct(self, query):
        with self.lock:
            self.direct_requests.append(f"GET {USER_PATH}/messages/{GRACE_ID}?{query}")
            if parse_qs(query) != {"limit": ["1"]} or self.server.friends_mode != "dmnew":
                return self.reply({}, 400)
            self.server.direct_created = True
            self.reply({"Messages": [], "ConversationId": CREATED_DM})

    def created_direct(self, query):
        with self.lock:
            self.thread_reads.append(f"GET {CONVERSATIONS_PATH}{CREATED_DM}")
            if query:
                return self.reply({}, 400)
            self.reply({"Success": True, "Conversation": {"id": CREATED_DM, "type": "dm", "participantIds": ["viewer", GRACE_ID]}})

    def empty_direct_history(self, query):
        with self.lock:
            if parse_qs(query) != {"limit": ["200"]}:
                return self.reply({}, 400)
            self.history_limits.append(200)
            self.reply({"Messages": []})

    def sent_history(self, query):
        if parse_qs(query) != {"limit": ["200"]}:
            return self.reply({}, 400)
        with self.lock:
            self.history_limits.append(200)
            initial = {"id": "6" * 32, "conversationId": DIRECT_THREAD, "fromUserId": GRACE_ID,
                       "fromUserName": "Untrusted sender", "text": "Bring popcorn", "sentAt": "2026-12-11T01:00:00Z"}
            self.reply({"Messages": [initial, *self.server.sent_messages]})

    def send_text(self, query):
        if (query or not self.authorized() or not self.headers.get("Content-Type", "").startswith("application/json")):
            return self.record_write()
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))))
        if not isinstance(body, dict) or set(body) != {"Text"} or body["Text"] not in ("Synthetic hello", "Uncertain message"):
            return self.record_write()
        with self.lock:
            self.message_posts.append(body["Text"])
            identifier = f"{len(self.message_posts):032x}"
            message = {"id": identifier, "conversationId": DIRECT_THREAD, "fromUserId": "viewer", "text": body["Text"],
                       "sentAt": "2026-12-11T01:05:00Z"}
            self.server.sent_messages.append(message)
            if body["Text"] == "Uncertain message":
                return self.reply({"Success": True})
            self.reply({"Success": True, "Sent": message})

    def history(self, query):
        params = parse_qs(query)
        if params not in ({"limit": ["200"]}, {"limit": ["300"]}):
            with self.lock:
                self.message_reads.append(CONVERSATIONS_PATH + GROUP_THREAD + "/messages invalid query")
            return self.reply({}, 400)
        limit = int(params["limit"][0])
        with self.lock:
            self.history_limits.append(limit)
        messages = []
        special = {0: (ADA_ID, "Earlier fixture message"),
                   198: (HIDDEN_ID, "Hidden fixture body"),
                   199: (BLOCKED_ID, "Blocked fixture body"),
                   200: (GRACE_ID, "Visible recent fixture message")}
        for index in range(201):
            sender, text = special.get(index, ("viewer", f"Synthetic message {index}"))
            messages.append({"id": f"{index + 1:032x}", "conversationId": GROUP_THREAD,
                             "fromUserId": sender, "fromUserName": "Untrusted sender name", "text": text,
                             "sentAt": (datetime(2026, 12, 10, tzinfo=timezone.utc) + timedelta(minutes=index)).isoformat()})
        self.reply({"Messages": messages[-limit:]})

    def blocked_users(self, query):
        with self.lock:
            self.block_reads.append(f"GET {BLOCKED_PATH}")
            if query or self.server.friends_mode not in ("blocking", "inbox", "inboxheld", "history", "sending", "dmnew", "dmexisting", *GROUP_MODES, *GROUP_INFO_MODES, *GROUP_ADD_MODES, *GROUP_REMOVE_MODES, *GROUP_LEAVE_MODES, *DIRECT_BLOCK_MODES, "photos", "photosend", "messageedit", "messagedelete", "messagereceipts", "messageclear", "photoanimation", "messagepoll", "notifications"):
                return self.reply({}, 404)
            if self.server.direct_block_readback_held:
                self.server.direct_block_readback_held = False
                return self.reply({}, 503)
            hold_banner = self.server.friends_mode == "notifications" and self.server.banner_block_armed
            if hold_banner:
                self.server.banner_block_armed = False
                self.notification_trace.append("open-block:held")
        if hold_banner:
            self.server.banner_block_release.wait(timeout=15)
        with self.lock:
            self.reply({"Blocked": self.server.blocked_users})
            if hold_banner:
                self.notification_trace.append("open-block:released")

    def change_block(self, path, query):
        if query or not self.authorized() or int(self.headers.get("Content-Length", "0")) != 0:
            return self.record_write()
        target = BLOCK_PATHS[path]
        with self.lock:
            self.block_writes.append(f"{self.command} {path}")
            if self.command == "POST" and target not in self.server.blocked_users:
                self.server.blocked_users.append(target)
                if self.server.friends_mode == "directblocklost":
                    self.server.direct_block_readback_held = True
                    return self.reply({}, 503)
                return self.reply({"Success": True})
            if self.command == "DELETE" and target in self.server.blocked_users:
                self.server.blocked_users.remove(target)
                return self.reply({"Success": True})
            self.reply({"Success": False})

    def privacy(self, query):
        with self.lock:
            self.privacy_reads.append(f"GET {PRIVACY_PATH}")
            if query or self.server.friends_mode not in ("privacy", "blocking", "notifications"):
                return self.reply({}, 404)
            if self.server.friends_mode == "notifications":
                self.notification_trace.append("preferences:" + str(self.server.privacy_prefs["MessageNotifications"]).lower())
            if self.server.friends_mode != "notifications" and len(self.privacy_reads) == 2:
                # Another client changed these after the UI first loaded.
                self.server.privacy_prefs["MessageNotifications"] = True
                self.server.privacy_prefs["ServerOnlyLayout"] = {"Visible": ["streaks", None], "Rank": 9}
            self.reply(self.server.privacy_prefs)

    def save_privacy(self, query):
        if (query or not self.authorized() or not self.headers.get("Content-Type", "").startswith("application/json")):
            return self.record_write()
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))))
        with self.lock:
            current = self.server.privacy_prefs
            keys_match = isinstance(body, dict) and body.keys() == current.keys()
            changed = [field for field in current if keys_match and body[field] != current[field]]
            allowed = ("MessageNotifications",) if self.server.friends_mode == "notifications" else VISIBILITY_FIELDS
            if not keys_match or len(changed) != 1 or changed[0] not in allowed or type(body[changed[0]]) is not bool:
                self.writes.append(f"POST {PRIVACY_PATH} unexpected preferences payload")
                return self.reply({"Success": False}, 400)
            self.privacy_posts.append(changed[0])
            self.server.privacy_prefs = body
            self.reply({"Success": True})

    def card(self, name, query):
        with self.lock:
            self.card_reads.append(f"GET {CARD_ROOT}{CARD_IDS[name]}/summary")
        if query:
            return self.reply({}, 400)
        if name in ("ada", "private"):
            return self.reply({}, 404)
        delayed = name == "delayed"
        if delayed:
            self.card_release.wait(timeout=30)
        self.reply({"UserId": CARD_IDS[name], "UserName": "Delayed Friend" if delayed else "Grace",
                    "CustomTitle": "Late Profile" if delayed else "Cinephile",
                    "Unlocked": 40, "Total": 200, "Percentage": 20.0, "Score": 900, "BestWatchStreak": 14,
                    "Equipped": [{"Icon": "movie", "Title": "Opening Night", "Rarity": "Rare"},
                                 {"Icon": "stars", "Title": "Award Season", "Rarity": "Epic"}]})
        if delayed:
            self.card_finished.set()

    def directory(self, query):
        with self.lock:
            self.directory_reads.append(f"GET {DIRECTORY_PATH}")
            if query or self.server.friends_mode not in ("directory", "blocking", "inbox", "inboxheld", "history", "sending", "dmnew", "dmexisting", *GROUP_MODES, *GROUP_INFO_MODES, *GROUP_ADD_MODES, *GROUP_REMOVE_MODES, *GROUP_LEAVE_MODES, *DIRECT_BLOCK_MODES, "photos", "photosend", "messageedit", "messagedelete", "messagereceipts", "messageclear", "photoanimation", "messagepoll", "notifications"):
                return self.reply({}, 404)
            self.reply(DIRECTORY)

    def send_friend(self, query):
        if query or not self.authorized() or int(self.headers.get("Content-Length", "0")) != 0:
            return self.record_write()
        with self.lock:
            self.friend_sends.append(f"POST {SEND_PATH}")
            self.reply({"Success": len(self.friend_sends) == 1, "Message": "Request sent."})

    def accept_friend(self, query):
        if query or not self.authorized() or int(self.headers.get("Content-Length", "0")) != 0:
            return self.record_write()
        with self.lock:
            self.friend_accepts.append(f"POST {ACCEPT_PATH}")
            self.reply({"Success": len(self.friend_accepts) == 1})

    def recap(self, query):
        period = query.get("period", [])
        if len(query) != 1 or len(period) != 1 or period[0] not in RECAPS:
            self.reply({}, 422)
            return
        period = period[0]
        with self.lock:
            self.reads.append({"profile": "viewer", "period": period})
        if period == "week":
            self.week_release.wait(timeout=15)
        try:
            self.reply({"Period": period, **RECAPS[period]})
        finally:
            if period == "week":
                self.week_finished.set()

    def quests(self, query):
        if query:
            self.reply({}, 422)
            return
        with self.lock:
            self.quest_reads.append({"profile": "viewer", "method": self.command})
            held = self.server.quests_mode == "held" and len(self.quest_reads) == 1
        if held:
            self.quest_release.wait(timeout=20)
            self.reply(STALE_QUESTS)
            self.quest_finished.set()
        elif self.server.quests_mode in ("ready", "held"):
            self.reply(QUESTS)
        elif self.server.quests_mode in ("reroll", "reroll404"):
            self.reply({**QUESTS, "Daily": FRESH_DAILY if self.daily_used.is_set() else QUESTS["Daily"],
                        "DailyRerollsRemaining": int(not self.daily_used.is_set()),
                        "WeeklyRerollsRemaining": int(not self.weekly_used.is_set())})
        else:
            self.reply({}, 404)

    def reroll(self, path, query):
        with self.lock:
            self.writes.append(f"{self.command} {path}")
            count = self.writes.count(f"{self.command} {path}")
        if not self.authorized() or query or int(self.headers.get("Content-Length", "0")):
            self.reply({}, 403)
        elif self.server.quests_mode == "reroll404":
            self.reply({}, 404)
        elif REROLL_PATHS[path] == "weekly" or count > 1:
            if REROLL_PATHS[path] == "weekly":
                self.weekly_used.set()
            self.reply({"Message": "Already used."}, 429)
        elif self.reroll_release.wait(timeout=12):
            self.daily_used.set()
            self.reply({"Quests": FRESH_DAILY, "RerollsRemaining": 0})
        else:
            self.reply({}, 503)

    def stats(self, route, query):
        if query:
            self.reply({}, 422)
            return
        mode = self.server.stats_mode
        with self.lock:
            held = mode == "held" and route == "records" and not any(r["route"] == route for r in self.stats_reads)
            self.stats_reads.append({"profile": "viewer", "route": route, "method": self.command})
        if held:
            self.stats_release.wait(timeout=20)
            self.reply({"BestWatchStreak": 777})
            self.stats_finished.set()
        elif mode == "empty":
            if route == "watch-clock":
                self.reply({"0": 0, "15": 0})
            else:
                self.reply({}, 404)
        elif mode == "privacy" and route == "watch-clock":
            self.reply({}, 404)
        elif mode:
            self.reply({"records": RECORDS, "watch-clock": WATCH_CLOCK, "server/stats": SERVER_STATS}[route])
        else:
            self.reply({}, 404)

    def shop(self, route, query):
        if query:
            self.reply({}, 422)
            return
        with self.lock:
            self.shop_reads.append({"profile": "viewer", "route": route, "method": self.command})
        if route == "catalog" and self.server.shop_mode == "ready":
            self.reply(SHOP_CATALOG)
        elif route == "powerups" and self.server.shop_mode == "activation":
            self.reply({**self.activation_inventory(), "ScoreBank": 160, "StreakFreezesBanked": 1})
        elif route == "powerups" and self.server.shop_mode:
            bought = self.shop_purchased.is_set()
            self.reply({"ScoreBank": 30 if bought else 160, "Inventory": [
                {"Type": "XpBoost", "Icon": "bolt", "Count": 5 if bought else 2, "Active": False},
                {"Type": "DoubleCredit", "Icon": "filter_2", "Count": 20, "Active": False},
                {"Type": "StreakFreeze", "Icon": "ac_unit", "Count": 1, "Active": True},
            ]})
        else:
            self.reply({}, 404)

    def purchase(self, path, query):
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))) or b"{}")
        with self.lock:
            self.writes.append(f"{self.command} {path}")
            self.shop_purchases.append(body)
            count = len(self.shop_purchases)
        if not self.authorized() or query or self.headers.get("Content-Type") != "application/json":
            self.reply({}, 403)
        elif self.server.shop_mode != "ready":
            self.reply({}, 404)
        elif body != {"ItemId": "pu-xp-boost-3"} or count != 1:
            self.reply({"Message": "Not enough score."}, 400)
        elif self.shop_release.wait(timeout=13):
            self.shop_purchased.set()
            self.reply({"Success": True, "ScoreBalanceAfter": 30, "PowerUpInventoryAfter": 5})
        else:
            self.reply({}, 503)

    def activation_inventory(self):
        now = datetime.now(timezone.utc)
        with self.lock:
            expiry = self.server.xp_boost_until
            pending = self.server.double_credit_pending
            stock = dict(self.server.activation_stock)
        expires = expiry.isoformat() if expiry else None
        return {"Inventory": [
            {"Type": "XpBoost", "Count": stock["XpBoost"], "Active": expiry is not None and expiry > now,
             "ActiveUntil": expires},
            {"Type": "DoubleCredit", "Count": stock["DoubleCredit"], "Active": pending},
            {"Type": "StreakFreeze", "Count": stock["StreakFreeze"], "Active": True},
        ], "ActiveXpBoostUntil": expires, "DoubleCreditPending": pending}

    def activate(self, route, query):
        kind = ACTIVATION_PATHS[route]
        with self.lock:
            self.writes.append(f"{self.command} {route}")
            self.power_up_uses.append({"profile": "viewer", "type": kind})
        if not self.authorized() or query or int(self.headers.get("Content-Length", "0")):
            self.reply({}, 403)
            return
        if kind == "XpBoost" and not self.activation_release.wait(timeout=13):
            self.reply({}, 503)
            return
        with self.lock:
            if kind == "StreakFreeze" or not self.server.activation_stock[kind]:
                self.reply({"Message": "This power-up cannot be used now."}, 400)
                return
            if kind == "DoubleCredit" and self.server.double_credit_pending:
                self.reply({"Message": "You already have a Double Credit primed."}, 400)
                return
            self.server.activation_stock[kind] -= 1
            if kind == "XpBoost":
                self.server.xp_boost_until = datetime.now(timezone.utc) + timedelta(seconds=11)
            else:
                self.server.double_credit_pending = True
        self.reply({**self.activation_inventory(), "Message": f"{kind} activated."})


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    scenario = parser.add_mutually_exclusive_group()
    scenario.add_argument("--quests", choices=("ready", "held", "disabled", "reroll", "reroll404"))
    scenario.add_argument("--stats", choices=("ready", "held", "privacy", "empty"))
    scenario.add_argument("--shop", choices=("ready", "missing", "activation"))
    scenario.add_argument("--friends", choices=("ready", "simple", "restricted", "off", "directory", "directory404", "cards", "manage", "privacy", "privacy404", "blocking", "inbox", "inboxheld", "history", "sending", "dmnew", "dmexisting", *GROUP_MODES, *GROUP_INFO_MODES, *GROUP_ADD_MODES, *GROUP_REMOVE_MODES, *GROUP_LEAVE_MODES, *DIRECT_BLOCK_MODES, "photos", "photosend", "messageedit", "messagedelete", "messagereceipts", "messageclear", "photoanimation", "messagepoll", "notifications"))
    args = parser.parse_args()
    with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
        server.quests_mode = args.quests
        server.stats_mode = args.stats
        server.shop_mode = args.shop
        server.friends_mode = args.friends
        server.privacy_prefs = dict(PRIVACY_PREFS)
        server.notification_phase = "baseline"
        server.banner_block_armed = False
        server.banner_block_release = Event()
        if args.friends == "notifications":
            server.privacy_prefs.update(MessageNotifications=True)
        server.blocked_users = [HIDDEN_BLOCKED]
        server.direct_block_readback_held = False
        server.sent_messages = []
        server.sent_photo = None
        if args.friends in ("messageedit", "messagedelete"):
            now = datetime.now(timezone.utc)
            age = timedelta(hours=26) if args.friends == "messagedelete" else timedelta(minutes=5)
            server.message_fixture = [
                {"id": "8" * 32, "conversationId": GROUP_THREAD, "fromUserId": "viewer",
                 "text": "Expired own message", "sentAt": (now - timedelta(hours=25)).isoformat()},
                {"id": "9" * 32, "conversationId": GROUP_THREAD, "fromUserId": ADA_ID,
                 "text": "Someone else's message", "sentAt": (now - timedelta(minutes=10)).isoformat()},
                {"id": "7" * 32, "conversationId": GROUP_THREAD, "fromUserId": "viewer",
                 "text": "Original fixture caption", "sentAt": (now - age).isoformat(),
                 "attachmentId": PHOTO_UPLOAD_ID},
            ]
        elif args.friends == "messagereceipts":
            sent = (datetime.now(timezone.utc) - timedelta(minutes=4)).isoformat()
            seen = (datetime.now(timezone.utc) - timedelta(minutes=1)).isoformat()
            server.message_fixture = [
                {"id": "6" * 32, "conversationId": GROUP_THREAD, "fromUserId": "viewer",
                 "text": "Legacy seen fixture", "sentAt": sent, "readAt": seen},
                {"id": "7" * 32, "conversationId": GROUP_THREAD, "fromUserId": "viewer",
                 "text": "Mapped seen fixture", "sentAt": sent, "readBy": {"undisclosed-receipt-reader": seen}},
                {"id": "8" * 32, "conversationId": GROUP_THREAD, "fromUserId": "viewer",
                 "text": "Sent fixture", "sentAt": sent, "readBy": {"VIEWER": seen}},
                {"id": "9" * 32, "conversationId": GROUP_THREAD, "fromUserId": ADA_ID,
                 "text": "Incoming fixture", "sentAt": sent, "readAt": seen},
            ]
        elif args.friends == "messageclear":
            sent = (datetime.now(timezone.utc) - timedelta(minutes=3)).isoformat()
            server.message_fixture = [
                {"id": "6" * 32, "conversationId": GROUP_THREAD, "fromUserId": "viewer",
                 "text": "My fixture photo", "sentAt": sent, "attachmentId": "e" * 32},
                {"id": "7" * 32, "conversationId": GROUP_THREAD, "fromUserId": ADA_ID,
                 "text": "Ada fixture photo", "sentAt": sent, "attachmentId": "f" * 32},
                {"id": "8" * 32, "conversationId": GROUP_THREAD, "fromUserId": GRACE_ID,
                 "text": "Grace fixture message", "sentAt": sent},
            ]
        elif args.friends == "messagepoll":
            server.message_fixture = [{"id": "5" * 32, "conversationId": GROUP_THREAD,
                                       "fromUserId": GRACE_ID, "text": "Initial fixture history"}]
        server.direct_created = False
        server.group_created = False
        server.group_title = "Film Club"
        server.group_member_added = False
        server.group_member_removed = None
        server.group_viewer_left = False
        server.group_history_messages = []
        if args.friends in (*GROUP_REMOVE_MODES, *GROUP_LEAVE_MODES, *DIRECT_BLOCK_MODES, "photos", "photosend"):
            server.group_history_messages = [{"id": "9" * 32, "conversationId": GROUP_THREAD,
                                              "fromUserId": ADA_ID, "text": "Kept group fixture history"}]
        server.activation_stock = {"XpBoost": 2, "DoubleCredit": 2, "StreakFreeze": 1}
        server.xp_boost_until = None
        server.double_credit_pending = False
        suffix = f"QUESTS_{args.quests.upper()}" if args.quests else "RECAP"
        if args.stats:
            suffix = f"STATS_{args.stats.upper()}"
        if args.shop:
            suffix = f"SHOP_{args.shop.upper()}"
        if args.friends:
            suffix = f"FRIENDS_{args.friends.upper()}"
        print(f"MOONFIN_ACHIEVEMENT_{suffix}_FIXTURE_URL=http://127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()
