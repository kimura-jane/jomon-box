"""Check the two OpenSSL extension bundles, including in an exported IPA."""
import plistlib
import sys
from pathlib import Path


def read(path):
    if path.is_symlink() or not path.is_file():
        raise SystemExit(f"Missing or linked privacy manifest: {path}")
    with path.open("rb") as stream:
        return plistlib.load(stream)


def verify(app):
    reference = read(Path(__file__).resolve().parents[1] / "Privacy/OpenSSL.xcprivacy")
    if (reference.get("NSPrivacyTracking") is not False
            or reference.get("NSPrivacyTrackingDomains") != []
            or reference.get("NSPrivacyCollectedDataTypes") != []
            or reference.get("NSPrivacyAccessedAPITypes") != [{
                "NSPrivacyAccessedAPIType": "NSPrivacyAccessedAPICategoryFileTimestamp",
                "NSPrivacyAccessedAPITypeReasons": ["C617.1"],
            }]):
        raise SystemExit("Review the pinned OpenSSL privacy declaration")
    for name in ("_hashlib", "_ssl"):
        bundle = app / "Frameworks" / (name + ".framework")
        if not (bundle / name).is_file():
            raise SystemExit(f"Missing extension binary: {bundle / name}")
        path = bundle / "PrivacyInfo.xcprivacy"
        manifest = read(path)
        if manifest != reference or manifest.get("NSPrivacyTracking") is not False:
            raise SystemExit(f"Unexpected OpenSSL privacy declaration: {path}")
        print(f"Verified {name}.framework/PrivacyInfo.xcprivacy")


if __name__ == "__main__":
    verify(Path(sys.argv[1]))
