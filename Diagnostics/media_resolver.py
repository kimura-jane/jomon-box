"""Resolve permissioned public media using yt-dlp's normal extractors.
No cookies, credentials, DRM decryption, remote JS scripts or subprocesses.
"""
import json
import math
import re
from urllib.parse import parse_qs, urlsplit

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

def failure_message(error, needs_js):
    # Never include a server response, video ID, or signed URL in the UI.
    text = re.sub(r'https?://\S+|\[youtube\]\s+[\w-]{11}:', '', str(error), flags=re.I).lower()
    if "not a bot" in text or "unusual traffic" in text:
        return "配信元が本人確認を求めています（BOT）。"
    if "confirm your age" in text or "age-restricted" in text:
        return "年齢確認が必要な動画です（AGE）。"
    if "private video" in text or "video is private" in text:
        return "非公開の動画です（PRIVATE）。"
    if "members-only" in text or "members only" in text or "join this channel" in text:
        return "メンバー限定の動画です（MEMBERS）。"
    if "in your country" in text or "geo-restricted" in text or "not available in your region" in text:
        return "視聴地域に制限があります（REGION）。"
    http = re.search(r'\bhttp(?: error| status)?[: ]+([45]\d\d)\b', text)
    if http:
        code = http.group(1)
        reason = {"401": "配信元の認証が必要です", "403": "配信元が動画情報の取得を拒否しました",
                  "429": "配信元のリクエスト上限です。時間をおいてください"}.get(code, "配信元からエラーが返されました")
        return f"{reason}（{code}）。"
    if any(s in text for s in ("sign in", "login", "authentication", "log in")):
        return "配信元でログインが必要です。ブラウザのログイン情報は使用しません（LOGIN）。"
    if "video unavailable" in text or "video has been removed" in text:
        return "配信元で動画を利用できません（UNAVAILABLE）。"
    if "certificate" in text or "ssl" in text:
        return "HTTPS証明書を確認できませんでした（TLS）。"
    if isinstance(error, TimeoutError) or "timed out" in text or "timeout" in text:
        return "動画情報の取得がタイムアウトしました（TIMEOUT）。"
    if any(s in text for s in ("javascript", "challenge", "signature")) or (needs_js and "format" in text):
        return "サイトのJavaScript処理に対応できませんでした（JS）。"
    if "format" in text:
        return "対応する映像・音声の組み合わせがありません（FORMAT）。"
    return "動画情報を取得できませんでした（INFO）。"

def source_duration(info, result):
    """Prefer fractional source timing. Never expose query strings in diagnostics."""
    value = info.get("duration")
    page = value if type(value) in (int, float) and math.isfinite(value) and value > 0 else None
    if page is not None and not float(page).is_integer():
        return page
    durations = []
    for key in ("url", "audioURL"):
        if key not in result:
            continue
        try:
            url = urlsplit(result[key])
            if not (url.hostname or "").endswith(".googlevideo.com"):
                return page
            values = parse_qs(url.query, max_num_fields=256).get("dur", [])
            if len(values) != 1:
                return page
            seconds = float(values[0])
            if not math.isfinite(seconds) or seconds <= 0:
                return page
            durations.append(seconds)
        except (TypeError, ValueError):
            return page
    if not durations or max(durations) - min(durations) > 0.25:
        return page
    precise = max(durations)
    if page is not None and abs(precise - page) >= 1:
        return page
    return precise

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
            try:
                info = ydl.extract_info(url, download=False)
            except Exception as exc:
                # Retry a transient network timeout once, never an access denial.
                if "（TIMEOUT）" not in failure_message(exc, logger.needs_js):
                    raise
                logger.needs_js = False
                info = ydl.extract_info(url, download=False)
            result = select_result(info)
            if "url" in result:
                seconds = source_duration(info, result)
                if seconds is not None:
                    result["duration"] = seconds
            return result
    except Exception as exc:
        return {"error": failure_message(exc, logger.needs_js)}

def resolve_json(url):
    return json.dumps(resolve(url), ensure_ascii=False)

def resolve_compact_json(url):
    return json.dumps(resolve(url, compact=True), ensure_ascii=False)
