import json
import sys
import importlib.util

def probe():
    result = {"python": sys.version, "platform": sys.platform}
    try:
        import yt_dlp
        from yt_dlp.version import __version__
        result["yt_dlp"] = __version__
        with yt_dlp.YoutubeDL({"quiet": True, "cachedir": False}) as ydl:
            result["initialized"] = True
    except Exception as exc:
        result["initialized"] = False
        result["error"] = repr(exc)
    result["ssl"] = importlib.util.find_spec("_ssl") is not None
    return result

if __name__ == "__main__":
    print(json.dumps(probe(), ensure_ascii=False))
    