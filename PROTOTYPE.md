# JOMON BOX 1.0.0 — media saving prototype

Free, no ads, no accounts, no paid services, and no external processing server. iOS 16+. Intended testers: developer and invited friends; no public App Store distribution. Only download media you have permission to save. Do not bypass login, DRM, or access restrictions.

## Implemented in code
- Direct HTTPS MP4, MOV, M4A, MP3, WAV and AAC download via URLSession. AVFoundation verifies locally playable media before moving to Documents.
- YouTube, X, TikTok and Instagram post URLs attempt normal yt-dlp extraction; only HTTPS, combined video/audio MP4 is selected. No FFmpeg, separate-stream merging, external JavaScript runtime, remote challenge scripts, cookies or credentials. Site access can still fail; YouTube is a priority but not verified.
- Local movie/audio file import, including media exported via official tools (such as YouTube Studio).
- Playback, saved media list, permission confirmation, loading state and error messages.
- Embedded BeeWare Python 3.14.10 (3.14-b14), yt-dlp 2026.11.23, and certifi pinned by SHA-256. Python CA verification remains enabled. Diagnostic checks Python, yt-dlp, CA loading and an independent JavaScriptCore fixed local script. EJS remains unconnected.
- No signing or distribution changes. No audio extraction, playlists, share extension or background playback yet.

## Build and verification
Run `bash Scripts/prepare-python.sh` before `xcodegen generate`, or use Codemagic ios-prototype. The bundle is checked for the interpreter, packages and native extensions. The unsigned build is not installable on a physical device.
Previous Actions run 46098433279 successfully compiled the unsigned device app and passed the offline simulator runtime test. It did not test downloads.
The updated workflow includes Python selection tests, device compilation, simulator runtime tests and a direct HTTPS download of the original 1-second H.264/AAC test fixture in this repository. Results for this revision are pending. These checks do not verify live-site extraction or physical-device operation.

## Distribution constraints
TestFlight is subject to Apple review including guidelines 2.2 and 5.2.3 (source authorization for third-party media downloads). Eligibility and signing remain unresolved.

References:
- https://docs.python.org/3.14/using/ios.html
- https://github.com/beeware/Python-Apple-support/releases/tag/3.14-b14
- https://github.com/yt-dlp/yt-dlp/wiki/EJS
- https://developer.apple.com/app-store/review/guidelines/
- https://developer.apple.com/documentation/javascriptcore
