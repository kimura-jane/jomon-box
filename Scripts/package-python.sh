#!/bin/bash
set -e
cd "$PROJECT_DIR"
framework=Vendor/Python.xcframework
mkdir -p "$CODESIGNING_FOLDER_PATH/app"
rsync -a --delete "$PROJECT_DIR/Vendor/app/" "$CODESIGNING_FOLDER_PATH/app/"
# CPython's helper packages extension modules as iOS frameworks.
# For the unsigned compile-only workflow use an ad-hoc identity for nested
# Python modules; this does not create an installable app.
if [ "${CODE_SIGNING_ALLOWED:-NO}" = "NO" ]; then
    export EXPANDED_CODE_SIGN_IDENTITY="-"
    export EXPANDED_CODE_SIGN_IDENTITY_NAME="Ad hoc (compile test only)"
fi
if [ -f "$framework/build/utils.sh" ]; then
    source "$framework/build/utils.sh"
else
    source "$framework/build/build_utils.sh"
fi
install_python "$framework" app
test -d "$CODESIGNING_FOLDER_PATH/python/lib/python3.14/encodings"
test -f "$CODESIGNING_FOLDER_PATH/app/probe.py"
test -f "$CODESIGNING_FOLDER_PATH/app/media_resolver.py"
test -f "$CODESIGNING_FOLDER_PATH/app/certifi/cacert.pem"
test -f "$CODESIGNING_FOLDER_PATH/app/yt_dlp/__init__.py"
test -d "$CODESIGNING_FOLDER_PATH/Frameworks/Python.framework"
