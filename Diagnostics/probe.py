import json
import sys

def probe():
    result = {"python": sys.version, "platform": sys.platform}
    try:
        import ssl
        result["ssl"] = True
        result["openssl"] = ssl.OPENSSL_VERSION
        import certifi
        context = ssl.create_default_context(cafile=certifi.where())
        result["ssl_context"] = bool(context)
        result["ssl_ca_count"] = context.cert_store_stats()["x509_ca"]
    except Exception as exc:
        result["ssl"] = False
        result["ssl_error"] = repr(exc)
    try:
        import yt_dlp
        from yt_dlp.version import __version__
        result["yt_dlp"] = __version__
        with yt_dlp.YoutubeDL({"quiet": True, "cachedir": False}) as ydl:
            result["initialized"] = True
    except Exception as exc:
        result["initialized"] = False
        result["error"] = repr(exc)
    return result

def probe_json():
    return json.dumps(probe(), ensure_ascii=False, indent=2)

if __name__ == "__main__":
    print(probe_json())
