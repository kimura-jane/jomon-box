"""Resolve permissioned public media using yt-dlp's normal extractors.
No cookies, credentials, DRM decryption, remote JS scripts or subprocesses.
"""
import json
from urllib.parse import urlsplit

HOSTS = ("youtube.com", "youtu.be", "x.com", "twitter.com", "tiktok.com", "instagram.com")
FORMAT = "best[ext=mp4][protocol=https][vcodec^=avc1][acodec^=mp4a]/bestvideo[ext=mp4][protocol=https][vcodec^=avc1]+bestaudio[ext=m4a][protocol=https][acodec^=mp4a]/best[ext=mp4][protocol=https]"

# Try smaller compatible streams first. Fall back to the original selection
# when the provider has no low-resolution HTTPS MP4.
def compact_formats(height):
    video = f"[ext=mp4][protocol=https][vcodec^=avc1][height<={height}]"
    audio = "bestaudio[ext=m4a][protocol=https][acodec^=mp4a]"
    return f"best{video}[acodec^=mp4a]/bestvideo{video}+{audio}"

FAST_FORMAT = "/".join((compact_formats(360), compact_formats(480), FORMAT))

def is_https(value):
    if not isinstance(value, str):
        return False
    try:
        p = urlsplit(value)
        return p.scheme == "https" and bool(p.hostname) and p.username is None and p.password is None
    except ValueError:
        return False

def supported_page(value):
    if not is_https(value):
        return False
    host = urlsplit(value).hostname.lower().rstrip(".")
    return any(host == suffix or host.endswith("." + suffix) for suffix in HOSTS)

class QuietLogger:
    def debug(self, message):
        pass
    needs_js = False
    def warning(self, message):
        if any(s in str(message).lower() for s in ("javascript runtime", "challenge solving failed", "signature extraction failed")):
            self.needs_js = True
    def error(self, message):
        pass

def chunk_size(info):
    options = info.get("downloader_options")
    size = options.get("http_chunk_size") if isinstance(options, dict) else None
    return min(size, 10 << 20) if type(size) is int and size >= 65536 else None

def safe_headers(info):
    headers = {}
    for key, value in (info.get("http_headers") or {}).items():
        if (isinstance(key, str) and key.lower() in ("user-agent", "referer", "origin", "accept", "accept-language")
                and isinstance(value, str) and "\r" not in value and "\n" not in value):
            headers[key] = value
    return headers

def select_result(info):
    if not isinstance(info, dict) or info.get("_type") in ("playlist", "multi_video") or info.get("entries") is not None:
        return {"error": "複数の動画を含む投稿には未対応です。"}
    if info.get("is_live") or info.get("live_status") in ("is_live", "is_upcoming") or info.get("has_drm"):
        return {"error": "ライブ配信・保護された動画には対応していません。"}
    parts = info.get("requested_formats")
    if isinstance(parts, list) and len(parts) == 2 and all(isinstance(part, dict) for part in parts):
        video, audio = parts
        if (all(part.get("protocol") == "https" and is_https(part.get("url"))
                and not any(part.get(k) for k in ("has_drm", "is_live", "fragments")) for part in parts)
                and video.get("ext") == "mp4" and str(video.get("vcodec")).startswith("avc1")
                and video.get("acodec") == "none" and audio.get("vcodec") == "none"
                and audio.get("ext") == "m4a" and str(audio.get("acodec")).startswith("mp4a")):
            return {"url": video["url"], "headers": safe_headers(video),
                    "chunk": chunk_size(video), "audioChunk": chunk_size(audio),
                    "audioURL": audio["url"], "audioHeaders": safe_headers(audio),
                    "title": str(info.get("title") or "動画")[:120]}
    if (parts or info.get("ext") != "mp4"
            or info.get("protocol") != "https" or not is_https(info.get("url"))
            or info.get("vcodec") in (None, "none") or info.get("acodec") in (None, "none")):
        return {"error": "対応する映像・音声の組み合わせがありません（形式）。"}
    headers = safe_headers(info)
    return {"url": info["url"], "headers": headers, "chunk": chunk_size(info), "title": str(info.get("title") or "動画")[:120]}

def resolve(url, compact=False):
    if not supported_page(url):
        return {"error": "対応する投稿URLを入力してください。"}
    logger = QuietLogger()
    try:
        import yt_dlp
        with yt_dlp.YoutubeDL({
            "format": FAST_FORMAT if compact else FORMAT, "noplaylist": True, "quiet": True,
            "cachedir": False, "logger": logger, "socket_timeout": 20,
            "extractor_retries": 1, "retries": 1, "skip_download": True,
            "nocheckcertificate": False, "js_runtimes": {}, "remote_components": set(),
            "allow_unplayable_formats": False,
        }) as ydl:
            return select_result(ydl.extract_info(url, download=False))
    except Exception as exc:
        # Do not expose temporary signed URLs, tokens, or raw server responses.
        message = str(exc).lower()
        if any(s in message for s in ("sign in", "login", "private", "authentication", "403", "401", "geo")):
            return {"error": "公開・保存が許可された動画を使用してください。アクセスが制限されています。"}
        if any(s in message for s in ("javascript", "challenge", "signature")) or (logger.needs_js and "format" in message):
            return {"error": "サイトのJavaScript処理に対応できませんでした（JS）。"}
        if "format" in message:
            return {"error": "対応するMP4または映像・音声の組み合わせがありません（形式）。"}
        if "certificate" in message or "ssl" in message:
            return {"error": "HTTPS証明書を確認できませんでした。"}
        return {"error": "動画情報を取得できませんでした。URL・通信・サイトの対応状況を確認してください。"}

def resolve_json(url):
    return json.dumps(resolve(url), ensure_ascii=False)

def resolve_compact_json(url):
    return json.dumps(resolve(url, compact=True), ensure_ascii=False)
