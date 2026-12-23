import unittest
from media_resolver import supported_page, select_result, resolve

def sample(**changes):
    data = {"url": "https://example.org/allowed.mp4", "protocol": "https", "ext": "mp4",
            "vcodec": "avc1.64001f", "acodec": "mp4a.40.2", "title": "Test"}
    data.update(changes)
    return data

class ResolverTests(unittest.TestCase):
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
