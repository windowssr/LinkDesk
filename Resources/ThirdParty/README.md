# LinkDesk bundled third-party software

LinkDesk's own code is MIT licensed. The bundled tools and libraries retain
their original licenses; copies are in the component directories beside this
file. ADB's complete third-party notice file is preserved under `ADB/NOTICE.txt`.

The bundled scrcpy 5.0.1 client and server come from the official Genymobile
release. The macOS client statically links SDL 3.4.18, FFmpeg 9.0.2, libusb
1.0.30, dav1d 1.5.4 and zlib 1.3.2. FFmpeg and libusb are used under
LGPL-2.1-or-later; SDL and zlib use the zlib license; dav1d uses BSD-2-Clause.
scrcpy and ADB are Apache-2.0 licensed, with additional ADB component notices.
FFmpeg's archive also contains license texts for optional components not enabled
in this build; the upstream configuration does not enable GPL or nonfree code.

## Corresponding source and rebuilding

The software download is accompanied by
`LinkDesk-v0.2.0-third-party-sources.zip` on the same GitHub release page as the application:

- https://github.com/windowssr/LinkDesk/releases/tag/v0.2.0

The LinkDesk source and version tag are also mirrored at https://gitee.com/windowssr/LinkDesk .

That archive contains the complete, unmodified source archives for scrcpy,
FFmpeg, SDL, libusb, dav1d and zlib, plus `sources.json` with exact URLs,
versions and SHA-256 digests. The scrcpy source is pinned to commit
`a60891aea193d92e7e5c3942700eca63f9d19a5f` (v5.0.1). Its `release/build_macos.sh`
and `app/deps/*.sh` provide the upstream compilation and dependency settings.
Use the macOS native/static configurations from those scripts. The FFmpeg
configuration has neither `--enable-gpl` nor `--enable-nonfree`; zlib 1.3.2
is the external zlib dependency used by the macOS build.

To rebuild or relink scrcpy with modified LGPL libraries, unpack the sources,
follow scrcpy's `doc/build.md` and the release scripts, substituting the desired
FFmpeg/libusb builds. Replace the scrcpy executable in
`LinkDesk.app/Contents/Resources/tools/LinkDesk Mirror.app/Contents/MacOS/` and
sign the modified bundle with your own identity. LinkDesk's wrapper and source,
including the independent native window helper, are available in the LinkDesk
source release. No restriction on modification or reverse engineering is added
by LinkDesk.

ADB 37.0.1 is unmodified and is fetched from Google's platform-tools distribution;
its binary is checked against that archive when these notices are generated.
The ADB distribution itself is not part of the source-only companion ZIP.

Apple frameworks are supplied by macOS and are not redistributed in this bundle.
