import unittest
from media_resolver import supported_page, select_result, resolve

def sample(**changes):
    data = {"url": "https://example.org/allowed.mp4", "protocol": "https", "ext": "mp4",
            "vcodec": "avc1.64001f", "acodec": "mp4a.40.2", "title": "Test"}
    data.update(changes)
    return data

class ResolverTests(unittest.TestCase):
    def test_failure_reasons(self):
        from media_resolver import failure_message
        for message, code in [
            ("ERROR: [youtube] test: Sign in to confirm you’re not a bot. Use cookies for authentication", "BOT"),
            ("Sign in to confirm your age", "AGE"),
            ("Private video. Sign in", "PRIVATE"),
            ("not available in your country", "REGION"),
            ("HTTP Error 403: Forbidden", "403"),
            ("HTTP Error 401: Unauthorized", "401"),
            ("HTTP Error 429: Too Many Requests", "429"),
            ("HTTP Error 503: Service Unavailable", "503"),
            ("Sign in to watch", "LOGIN"),
            ("[youtube] Geo401403ab: Requested format is not available", "FORMAT"),
            ("[youtube] abc: Read timed out", "TIMEOUT"),
            ("[youtube] abc: This video has been removed", "UNAVAILABLE"),
        ]:
            with self.subTest(message=message):
                result = failure_message(message + " https://example.org/?secret=hidden", False)
                self.assertIn("（" + code + "）", result)
                self.assertNotIn("hidden", result)
        self.assertIn("（JS）", failure_message("Requested format is not available", True))

    def test_mobile_resolver(self):
        import sys
        from unittest.mock import MagicMock, patch
        engine = MagicMock()
        client = engine.YoutubeDL.return_value.__enter__.return_value
        client.extract_info.side_effect = [TimeoutError("Read timed out"), sample(duration=3012.5),
                                           Exception("Sign in to confirm you're not a bot")]
        with patch.dict(sys.modules, {"yt_dlp": engine}):
            url = "https://m.youtube.com/watch?v=abcdefghijk"
            resolved = resolve(url)
            self.assertEqual(resolved["url"], sample()["url"])
            self.assertEqual(resolved["duration"], 3012.5)
            self.assertEqual(client.extract_info.call_count, 2)
            self.assertIn("（BOT）", resolve(url, compact=True)["error"])
            self.assertEqual(client.extract_info.call_count, 3)

    def test_source_duration(self):
        from media_resolver import source_duration
        prefix = "https://media.googlevideo.com/videoplayback?dur="
        pair = {"url": prefix + "1657.623", "audioURL": prefix + "1657.648"}
        self.assertEqual(source_duration({"duration": 1658}, pair), 1657.648)
        self.assertEqual(source_duration({"duration": 1657.6}, pair), 1657.6)
        self.assertEqual(source_duration({}, pair), 1657.648)
        self.assertEqual(source_duration({"duration": 120}, pair), 120)
        self.assertEqual(source_duration({"duration": 1658}, dict(pair, audioURL=prefix+"700")), 1658)
        for invalid in ("nan", "inf", "-5", "0", "3&dur=2", ""):
            self.assertIsNone(source_duration({}, {"url": prefix + invalid}))
        self.assertIsNone(source_duration({}, {"url": "https://example.org/file?dur=5"}))

    def test_hosts(self):
        for url in ("https://www.youtube.com/watch?v=example", "https://youtu.be/example", "https://x.com/test/status/1",
                    "https://vm.tiktok.com/example", "https://www.instagram.com/reel/example"):
            self.assertTrue(supported_page(url))
        for url in ("http://youtube.com/example", "https://youtube.com.evil.org", "https://user@youtube.com/watch", "https://example.org"):
            self.assertFalse(supported_page(url))
            self.assertIn("error", resolve(url))
    def test_chunk_hints(self):
        opts = {"http_chunk_size": 10 << 20}
        self.assertEqual(select_result(sample(downloader_options=opts))["chunk"], 10 << 20)
        for size in (0, True, "10M", -1):
            self.assertIsNone(select_result(sample(downloader_options={"http_chunk_size": size}))["chunk"])
        video = sample(acodec="none", downloader_options=opts)
        audio = sample(ext="m4a", vcodec="none", downloader_options={"http_chunk_size": 1048576})
        result = select_result(sample(requested_formats=[video, audio]))
        self.assertEqual((result["chunk"], result["audioChunk"]), (10 << 20, 1048576))

    def test_progressive(self):
        self.assertEqual(select_result(sample())["url"], "https://example.org/allowed.mp4")
    def test_reject_unsupported(self):
        for changes in ({"has_drm": True}, {"is_live": True}, {"requested_formats": [{}]}, {"acodec": "none"},
                        {"ext": "webm"}, {"protocol": "m3u8_native"}, {"url": "http://example.org/x"},
                        {"_type": "playlist", "entries": []}):
            self.assertIn("error", select_result(sample(**changes)))
    def test_split(self):
        video = sample(acodec="none")
        audio = sample(url="https://example.org/sound.m4a", ext="m4a", vcodec="none",
                       http_headers={"Cookie": "secret", "User-Agent": "media"})
        result = select_result(sample(requested_formats=[video, audio]))
        self.assertEqual(result["url"], video["url"])
        self.assertEqual(result["audioURL"], audio["url"])
        self.assertEqual(result["audioHeaders"], {"User-Agent": "media"})
        for change in ({"url": "http://example.org/a"}, {"has_drm": True}, {"acodec": "opus"},
                       {"is_live": True}, {"fragments": [{}]}, {"protocol": "m3u8_native"}):
            self.assertIn("error", select_result(sample(requested_formats=[video, dict(audio, **change)])))

    def test_headers(self):
        r = select_result(sample(http_headers={"User-Agent": "test", "Cookie": "secret",
                                               "Authorization": "secret", "Referer": "evil\nheader"}))
        self.assertEqual(r["headers"], {"User-Agent": "test"})

    def test_speed_choice_with_bundled_selector(self):
        import sys
        from pathlib import Path
        vendor = Path(__file__).resolve().parents[1] / "Vendor" / "app"
        if not (vendor / "yt_dlp").exists():
            self.skipTest("Run prepare-python.sh first")
        sys.path.insert(0, str(vendor))
        self.addCleanup(sys.path.pop, 0)
        from yt_dlp import YoutubeDL
        from yt_dlp.extractor.youtube import YoutubeIE
        self.assertEqual(YoutubeIE.extract_id("https://m.youtube.com/watch?v=abcdefghijk&pp=ugUEEgJqYQ%3D%3D"), "abcdefghijk")
        from media_resolver import FORMAT, FAST_FORMAT
        audio = sample(format_id="a", ext="m4a", vcodec="none", abr=128)
        low = sample(format_id="360", height=360, acodec="none", filesize=20000000)
        mid = sample(format_id="480", height=480, acodec="none")
        high = sample(format_id="1080", height=1080, acodec="none", filesize=81600000)
        combined = sample(format_id="combined", height=360)
        with YoutubeDL({"quiet": True, "cachedir": False}) as ydl:
            def pick(selector, formats):
                select = ydl.build_format_selector(selector)
                result = next(iter(select(dict(formats=formats, incomplete_formats=False, has_merged_format=False))))
                return result["format_id"]
            self.assertEqual(pick(FORMAT, [audio, low, high]), "1080+a")
            self.assertEqual(pick(FAST_FORMAT, [audio, low, high]), "360+a")
            self.assertEqual(pick(FAST_FORMAT, [audio, mid, high]), "480+a")
            self.assertEqual(pick(FAST_FORMAT, [audio, high]), "1080+a")
            self.assertEqual(pick(FAST_FORMAT, [audio, combined, low, high]), "combined")

if __name__ == "__main__":
    unittest.main()
