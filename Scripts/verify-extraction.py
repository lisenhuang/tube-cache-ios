#!/usr/bin/env python3
"""Print the anonymous player response matrix without logging media URLs."""
import argparse
import json
from pathlib import Path
import re
import sys
import urllib.error
import urllib.parse as url
import urllib.request as net

CONFIG = json.loads((Path(__file__).resolve().parents[1] / "TubeCache/Extraction/Clients.json").read_text())

ORIGIN = "https://" + ".".join(CONFIG["hostLabels"])
for key in ("endpoint", "watch", "iframe", "playerBase"):
    CONFIG[key] = ORIGIN + CONFIG[key + "Path"]
CONFIG["headers"].update({"Origin": ORIGIN, "Referer": ORIGIN + "/"})
SHORT_HOST = ".".join(("youtu", "be"))
WEB_HOST = ".".join(CONFIG["hostLabels"][1:])
EMBED_HOST = ".".join(("youtube-nocookie", "com"))


def video_id(value):
    valid = r"[A-Za-z0-9_-]{11}"
    if re.fullmatch(valid, value):
        return value
    parts = url.urlsplit(value if "://" in value else "https://" + value)
    path = parts.path.strip("/").split("/")
    found = ""
    if parts.scheme in ("https", "http") and not parts.username and parts.port is None:
        if parts.hostname in (SHORT_HOST, "www." + SHORT_HOST) and len(path) == 1:
            found = path[0]
        elif parts.hostname in (WEB_HOST, "www." + WEB_HOST, "m." + WEB_HOST,
                                "music." + WEB_HOST, EMBED_HOST, "www." + EMBED_HOST):
            if path == ["watch"]:
                found = url.parse_qs(parts.query).get("v", [""])[0]
            elif len(path) == 2 and path[0] in ("shorts", "live", "embed"):
                found = path[1]
    if not re.fullmatch(valid, found):
        raise argparse.ArgumentTypeError("Expected a video URL or 11-character ID")
    return found


# Client definitions, player variants and request fields:
# https://github.com/yt-dlp/yt-dlp/blob/master/yt_dlp/extractor/youtube/_base.py
# https://github.com/yt-dlp/yt-dlp/blob/master/yt_dlp/extractor/youtube/_video.py
# Legacy TV embedded and Music profiles (marked REQUIRE_AUTH):
# https://github.com/yt-dlp/yt-dlp/blob/2025.01.26/yt_dlp/extractor/youtube.py
WEB_AGENT = next(c["userAgent"] for c in CONFIG["clients"] if c["clientName"] == "WEB")


def fetch_text(address):
    headers = {"User-Agent": WEB_AGENT, "Accept": "*/*", "Accept-Encoding": "identity"}
    try:
        with net.urlopen(net.Request(address, headers=headers), timeout=15) as response:
            raw = response.read(8_000_001)
            if response.status == 200 and len(raw) <= 8_000_000:
                return raw.decode("utf-8", "replace")
    except urllib.error.HTTPError as exc:
        if exc.code == 429:
            raise
    except OSError:
        pass
    return ""


def visitor_data(page):
    match = re.search(r'"(?:VISITOR_DATA|visitorData)"\s*:\s*("(?:[^"\\]|\\.){1,4096}")', page)
    if match:
        try:
            value = json.loads(match[1])
            if re.fullmatch(r"[!-~]+", value):
                return value
        except ValueError:
            pass
    return None


def player_version(page):
    match = re.search(r"/player/([a-zA-Z0-9_-]{6,32})/", page.replace("\\/", "/"))
    return match[1] if match else None


def signature_timestamp(source):
    match = re.search(r"""\b(?:STS|signatureTimestamp|sts)["']?\s*:\s*["']?([0-9]{5,8})\b""", source)
    return int(match[1]) if match else None


class WatchConfig:
    """Cache the anonymous visitor and player timestamps for this run only."""

    def __init__(self, identifier):
        page = fetch_text(CONFIG["watch"] + identifier)
        self.visitor = visitor_data(page)
        self.version = player_version(page)
        self.timestamps = {}
        sts = signature_timestamp(page)
        if sts:
            self.timestamps["main"] = sts

    def timestamp(self, client):
        variant = client.get("player")
        if not variant:
            return None
        if variant not in self.timestamps:
            if self.version is None:
                self.version = player_version(fetch_text(CONFIG["iframe"])) or ""
            source = ""
            if self.version:
                source = fetch_text(CONFIG["playerBase"] + self.version + "/" + CONFIG["players"][variant])
            self.timestamps[variant] = signature_timestamp(source)
        return self.timestamps[variant]


def request(client, identifier, visitor=None, timestamp=None):
    fields = {k: v for k, v in client.items() if k not in ("id", "variant", "player", "embedded")}
    fields.update(hl="en", gl="US")
    headers = dict(CONFIG["headers"])
    headers.update({"X-YouTube-Client-Name": client["id"],
                    "X-YouTube-Client-Version": client["clientVersion"],
                    "User-Agent": client.get("userAgent", WEB_AGENT)})
    if visitor:
        fields["visitorData"] = visitor
        headers["X-Goog-Visitor-Id"] = visitor
    context = {"client": fields}
    if client.get("embedded"):
        context["thirdParty"] = {"embedUrl": CONFIG["embedUrl"]}
    playback = {"html5Preference": "HTML5_PREF_WANTS"}
    if client.get("player") and timestamp is not None:
        playback["signatureTimestamp"] = timestamp
    body = {"context": context, "videoId": identifier, "contentCheckOk": True, "racyCheckOk": True,
            "playbackContext": {"contentPlaybackContext": playback}}
    return net.Request(CONFIG["endpoint"], json.dumps(body, sort_keys=True, separators=(",", ":")).encode(),
                       headers=headers, method="POST")


def source(item):
    link = item.get("url")
    if not link:
        return "cipher" if item.get("signatureCipher") or item.get("cipher") else "missing"
    parts = url.urlsplit(link)
    if (parts.scheme != "https" or not (parts.hostname or "").endswith(".googlevideo.com")
            or parts.username is not None or parts.password is not None or parts.port is not None):
        return "missing"
    return "direct+n" if "n" in url.parse_qs(parts.query, keep_blank_values=True) else "direct"


def selection(data):
    streams = data.get("streamingData") or {}

    def eligible(items, prefix, codec):
        return [i for i in items if (i.get("mimeType") or "").startswith(prefix) and codec in i["mimeType"]
                and not (i.get("drmFamilies") or i.get("drmTrackType") or i.get("licenseInfos"))
                and source(i) != "missing"]

    adaptive = streams.get("adaptiveFormats") or []
    audio = eligible(adaptive, "audio/mp4", "mp4a")
    muxed = eligible(streams.get("formats") or [], "video/mp4", "avc1")
    video = eligible(adaptive, "video/mp4", "avc1")
    # Still report challenged audio when the only direct candidate is a muxed video.
    track = max(audio, key=lambda i: (source(i) == "direct", i["itag"] == 140,
                                      (i.get("audioTrack") or {}).get("audioIsDefault", False),
                                      i.get("bitrate", 0)), default=None)
    by_height = {}
    for direct in (True, False):
        for group in (muxed, video if track else []):
            for item in sorted(group, key=lambda x: (x["itag"] in (18, 22), x.get("bitrate", 0)), reverse=True):
                ready = source(item) == "direct" and (group is muxed or source(track) == "direct")
                if ready == direct and item.get("height", 0) > 0:
                    by_height.setdefault(item["height"], (item, group is video))
    return track, by_height


def describe(item):
    return f"{item['itag']} ({source(item)})" if item else "none"


def probe_audio(item, client):
    headers = {"User-Agent": client.get("userAgent", WEB_AGENT), "Accept-Encoding": "identity",
               "Range": "bytes=0-0"}
    with net.urlopen(net.Request(item["url"], headers=headers), timeout=15) as response:
        media_type = response.headers.get_content_type()
        ok = (response.status in (200, 206) and
              (media_type.startswith("audio/") or media_type == "application/octet-stream") and
              bool(response.read(1)))
        print(f"  Audio probe HTTP {response.status} | {media_type} | {'OK' if ok else 'failed'}")
        return ok


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("video", type=video_id)
    parser.add_argument("--probe-audio", action="store_true",
                        help="Also request one byte per direct audio candidate. Require one success for exit 0.")
    args = parser.parse_args()
    identifier = args.video
    try:
        watch = WatchConfig(identifier)
    except urllib.error.HTTPError as exc:
        print("Watch HTTP", exc.code)
        return 1
    print("Visitor data", "available" if watch.visitor else "missing")
    usable = False
    for client in CONFIG["clients"]:
        print(client.get("variant", client["clientName"]), client["clientVersion"], flush=True)
        try:
            timestamp = watch.timestamp(client)
            if client.get("player"):
                print("  Player timestamp", timestamp or "missing")
            with net.urlopen(request(client, identifier, watch.visitor, timestamp), timeout=15) as response:
                result = json.load(response)
            status = result.get("playabilityStatus", {}).get("status", "UNKNOWN")
            info = result.get("videoDetails") or {}
            print(f"  {status} | {info.get('title', '—')} | {info.get('lengthSeconds', '—')} s")
            streams = result.get("streamingData") or {}
            if status != "OK" or info.get("isLive") or info.get("isPrivate") or streams.get("licenseInfos"):
                continue
            items = (streams.get("formats") or []) + (streams.get("adaptiveFormats") or [])
            if streams.get("serverAbrStreamingUrl") is not None and not any(
                    i.get("url") or i.get("signatureCipher") or i.get("cipher") for i in items):
                print("  SABR only | no format URLs")
                continue
            if info.get("videoId", identifier) != identifier or not 1 <= int(info.get("lengthSeconds", 0)) <= 604800:
                print("  Invalid video metadata")
                continue
            audio, choices = selection(result)
            print("  Audio", describe(audio))
            for height, (item, merge) in sorted(choices.items()):
                print(f"  {height}p", describe(item), "+ " + describe(audio) if merge else "")
            if args.probe_audio:
                if audio and source(audio) == "direct":
                    usable |= probe_audio(audio, client)
            else:
                usable |= bool(audio and source(audio) == "direct") or any(
                    not merge and source(item) == "direct" for item, merge in choices.values())
        except urllib.error.HTTPError as exc:
            print("  HTTP", exc.code)
            if exc.code == 429:
                break
        except (OSError, ValueError, KeyError, TypeError) as exc:
            print(" ", type(exc).__name__)
    return 0 if usable else 1


if __name__ == "__main__":
    sys.exit(main())
