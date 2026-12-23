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

if __name__ == "__main__":
    unittest.main()
