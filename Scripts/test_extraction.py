"""Offline checks for the player requests and verifier. No network access required."""
import contextlib
from email.message import Message
import importlib.util
import io
import json
from pathlib import Path
import subprocess
import sys
import unittest
from unittest.mock import patch
from urllib.error import HTTPError

spec = importlib.util.spec_from_file_location("verify", Path(__file__).with_name("verify-extraction.py"))
verify = importlib.util.module_from_spec(spec)
spec.loader.exec_module(verify)
CONFIG = verify.CONFIG
VIDEO = "abcDEF_123-"
ROOT = Path(__file__).resolve().parents[1]


class VerifierTests(unittest.TestCase):
    @unittest.skipUnless(sys.platform == "darwin", "Requires Swift and JavaScriptCore on macOS")
    def test_swift_python_parity(self):
        # Interpret the actual app sources without building or signing a second target.
        sources = ["Shared/VideoLink.swift", "TubeCache/Extraction/PlayerResponse.swift",
                   "TubeCache/Extraction/PlayerTransforms.swift", "TubeCache/Extraction/InnerTube.swift"]
        program = "\n".join((ROOT / file).read_text() for file in sources) + r'''
let file = URL(fileURLWithPath: "TubeCache/Extraction/Clients.json")
let profiles = try JSONDecoder().decode(Profiles.self, from: Data(contentsOf: file))
for client in profiles.clients {
    for visitor in [nil, "fixture="] as [String?] {
        let timestamp = client.player == "tcl" ? 20401001 : 20401
        let req = try profiles.request(for: "abcDEF_123-", client: client, visitorData: visitor,
                                       timestamp: visitor == nil ? nil : timestamp)
        let row: [String: Any] = ["url": req.url!.absoluteString, "method": req.httpMethod!,
                                  "headers": req.allHTTPHeaderFields!,
                                  "body": try JSONSerialization.jsonObject(with: req.httpBody!)]
        print(String(decoding: try JSONSerialization.data(withJSONObject: row), as: UTF8.self))
    }
}
'''
        output = subprocess.run(["xcrun", "swift", "-swift-version", "6", "-"], input=program, cwd=ROOT,
                                text=True, stdout=subprocess.PIPE, check=True)
        rows = [json.loads(line) for line in output.stdout.splitlines()]
        self.assertEqual(len(rows), len(CONFIG["clients"]) * 2)
        for index, row in enumerate(rows):
            profile = CONFIG["clients"][index // 2]
            timestamp = 20401001 if profile.get("player") == "tcl" else 20401
            args = ("fixture=", timestamp) if index % 2 else ()
            req = verify.request(profile, VIDEO, *args)
            row["headers"] = {k.lower(): v for k, v in row["headers"].items()}
            self.assertEqual(row, {"url": req.full_url, "method": req.method,
                                   "headers": {k.lower(): v for k, v in req.header_items()},
                                   "body": json.loads(req.data)})

    def test_requests(self):
        self.assertEqual(len(CONFIG["clients"]), 13)
        for profile in CONFIG["clients"]:
            with self.subTest(client=profile.get("variant", profile["clientName"])):
                req = verify.request(profile, VIDEO, "fixture=", 20401)
                headers = {k.lower(): v for k, v in req.header_items()}
                self.assertEqual(req.full_url, CONFIG["endpoint"])
                self.assertEqual(req.method, "POST")
                self.assertNotIn("cookie", headers)
                self.assertEqual(headers["x-goog-visitor-id"], "fixture=")
                self.assertEqual(headers["x-youtube-client-name"], profile["id"])
                self.assertEqual(headers["x-youtube-client-version"], profile["clientVersion"])
                self.assertEqual(headers["user-agent"], profile.get("userAgent", verify.WEB_AGENT))
                body = json.loads(req.data)
                fields = body["context"]["client"]
                self.assertFalse({"id", "player", "variant", "embedded"} & fields.keys())
                self.assertEqual(fields["visitorData"], "fixture=")
                self.assertEqual(fields["clientName"], profile["clientName"])
                self.assertTrue(body["contentCheckOk"] and body["racyCheckOk"])
                embedded = profile["id"] in ("56", "85")
                self.assertEqual(body["context"].get("thirdParty"),
                                 {"embedUrl": CONFIG["embedUrl"]} if embedded else None)
                content = body["playbackContext"]["contentPlaybackContext"]
                self.assertEqual(content["html5Preference"], "HTML5_PREF_WANTS")
                self.assertEqual("signatureTimestamp" in content, profile["id"] in ("1", "2", "7", "56", "85"))
                bare = verify.request(profile, VIDEO)
                self.assertNotIn(b"visitorData", bare.data)
                self.assertNotIn(b"signatureTimestamp", bare.data)

    def test_cache_and_variants(self):
        page = r'ytcfg.set({"VISITOR_DATA":"fixture\u003d","STS":20401,"PLAYER_JS_URL":"\/s\/player\/abc12345\/base.js"})'
        with patch.object(verify, "fetch_text", side_effect=[page, "signatureTimestamp:20401001"]) as get:
            watch = verify.WatchConfig(VIDEO)
            self.assertEqual(watch.visitor, "fixture=")
            for client in CONFIG["clients"]:
                expected = {"main": 20401, "tcl": 20401001}.get(client.get("player"))
                self.assertEqual(watch.timestamp(client), expected)
            self.assertEqual(get.call_count, 2)
            get.assert_called_with(CONFIG["playerBase"] + "abc12345/" + CONFIG["players"]["tcl"])
        self.assertIsNone(verify.visitor_data(r'{"VISITOR_DATA":"bad\r\nheader"}'))
        self.assertIsNone(verify.signature_timestamp("sts:123456789"))

    def test_iframe_fallback(self):
        with patch.object(verify, "fetch_text", side_effect=["", r"\/s\/player\/abc12345\/", "sts:20401"]) as get:
            watch = verify.WatchConfig(VIDEO)
            self.assertIsNone(watch.visitor)
            self.assertEqual(watch.timestamp({"player": "main"}), 20401)
            get.assert_called_with(CONFIG["playerBase"] + "abc12345/" + CONFIG["players"]["main"])

    def test_challenged_audio_is_visible_alongside_direct_video(self):
        fixture = json.loads((ROOT / "TubeCacheTests/player.json").read_text())
        adaptive = fixture["streamingData"]["adaptiveFormats"]
        for item in adaptive:
            if item["itag"] in (140, 141):
                item["url"] += "?n=fixture"
        audio, choices = verify.selection(fixture)
        self.assertEqual(verify.describe(audio), "140 (direct+n)")
        self.assertEqual(verify.describe(choices[360][0]), "18 (direct)")
        adaptive[0]["url"] = "https://example.googlevideo.com/direct"
        self.assertEqual(verify.describe(verify.selection(fixture)[0]), "141 (direct)")

    def test_matrix(self):
        fixture = json.loads((ROOT / "TubeCacheTests/player.json").read_text())
        sabr = {**fixture, "streamingData": {"serverAbrStreamingUrl": "example", "formats": [{"itag": 18}]}}

        def respond(req, timeout):
            if req.full_url.startswith("https://example.googlevideo.com/"):
                self.assertEqual(req.get_header("Range"), "bytes=0-0")
                if denied:
                    raise HTTPError(req.full_url, 403, "Forbidden", {}, None)
                response = io.BytesIO(b"x")
                response.headers = Message()
                response.headers["Content-Type"] = "audio/mp4"
                response.status = 206
                return response
            self.assertEqual(req.get_header("X-goog-visitor-id"), "test%3D")
            body = json.loads(req.data)
            result = fixture if body["context"]["client"]["clientName"] == "IOS_PRODUCER" else sabr
            return io.BytesIO(json.dumps(result).encode())

        for denied in (True, False):
            output = io.StringIO()
            with patch.object(verify, "fetch_text", return_value='{"client":{"visitorData":"test%3D"}}'), \
                    patch.object(verify.net, "urlopen", side_effect=respond) as send, \
                    patch.object(sys, "argv", ["verify", VIDEO, "--probe-audio"]), \
                    contextlib.redirect_stdout(output):
                self.assertEqual(verify.main(), int(denied))
            self.assertEqual(send.call_count, len(CONFIG["clients"]) + 1)
            self.assertIn("SABR only", output.getvalue())
            self.assertIn("Audio 140 (direct)", output.getvalue())
            self.assertNotIn("googlevideo", output.getvalue())
            self.assertNotIn("test%3D", output.getvalue())


if __name__ == "__main__":
    unittest.main()
