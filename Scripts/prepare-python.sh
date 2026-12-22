#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p Vendor
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
curl --fail --location --retry 3 --silent --show-error \
  'https://github.com/beeware/Python-Apple-support/releases/download/3.14-b14/Python-3.14-iOS-support.b14.tar.gz' \
  -o "$tmp/support.tar.gz"
echo "703ff822529f46edcbcd8b88096b2544f6990f3109ad38b4b4b61bb489a7c1ee  $tmp/support.tar.gz" | shasum -a 256 -c -
mkdir "$tmp/unpacked"
tar -xzf "$tmp/support.tar.gz" -C "$tmp/unpacked"
framework="$(find "$tmp/unpacked" -type d -name Python.xcframework -print -quit)"
test -n "$framework"
test -d "$framework/ios-arm64/Python.framework"
rm -rf Vendor/Python.xcframework Vendor/app
ditto "$framework" Vendor/Python.xcframework
mkdir Vendor/app
python3 -m pip install --disable-pip-version-check --no-deps --only-binary=:all: \
  --require-hashes --no-compile --target Vendor/app -r Scripts/python-requirements.txt
cp Diagnostics/probe.py Diagnostics/media_resolver.py Vendor/app/
test -f Vendor/app/certifi/cacert.pem
test -f Vendor/app/yt_dlp/__init__.py
# This proof of concept allows pure Python packages only.
if find Vendor/app -type f \( -name '*.so' -o -name '*.dylib' \) | grep .; then
  echo "Unexpected native package binary"; exit 1
fi
