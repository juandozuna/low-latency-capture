# NDI

The app loads `libndi.dylib` at run time. Without it the app builds and runs, and NDI is off.

## Install (the user does this)

1. Download the NDI SDK for Apple from <https://ndi.video/for-developers/>.
2. Read and accept its licence, then run the installer. It installs to `/Library/NDI SDK for Apple`.
3. Run `scripts/fetch-ndi.sh` (or `scripts/fetch-ndi.sh "/other/path"`). It fills `Vendor/ndi/`, which git ignores.
4. Build the app. `scripts/embed-ndi.sh` copies the library into the app bundle and signs it.

Search order at run time: the app's `Contents/Frameworks`, `$NDI_RUNTIME_DIR_V6`, `$NDI_RUNTIME_DIR_V5`, `/usr/local/lib`.

## What the app must show

Source: <https://docs.ndi.video/all/developing-with-ndi/sdk/licensing>

- "NDI® is a registered trademark of Vizrt NDI AB" in the About box, and near the first use of "NDI" in each document or page.
- A link to <https://ndi.video/> close to every place where NDI is used or selected, on the website and in the documentation.
- Texts are in `NDIAttribution` (module `NDIBridge`).
- Do not bundle NDI Tools. Linking to <https://ndi.video/tools/> is fine.
- Do not use "NDI" in the product name without permission from NDI.
- Ship the library inside the app, never install it into a system path.
- Ship the third party notices from the SDK's `licenses` folder (copied to `Vendor/ndi/licenses`). `embed-ndi.sh` does not copy them yet.

## Terms the app's EULA must carry

Read the licence in the SDK you install; this is a summary of section 3 of the version published with NDI SDK 6.3, not a replacement.

The EULA must:

- prohibit modification of the SDK and NDI products;
- prohibit reverse engineering, disassembly and recompilation of them and of their protocols, and any attempt to do so;
- prohibit circumventing their technical limitations;
- prohibit removing, obscuring or altering their proprietary notices;
- disclaim all warranties on behalf of NDI and its licensors;
- disclaim, as far as law allows, their liability for direct, indirect, incidental or consequential damages;
- require compliance with United States export law;
- include a copyright notice naming NDI as owner (the licence says "NDI, Inc."; the headers say "Vizrt NDI AB");
- require third parties who build on the product to accept the same terms.

Other obligations to know before distributing:

- A licence fee and written notice apply once gross revenue from the product exceeds 50,000 USD in 12 months.
- The product must use the current SDK version and stay compatible with other NDI products.

## Headers

`Sources/CNDI/ndi_abi.h` repeats a few declarations from the public headers, which are MIT licensed. The notice is kept in that file. No NDI files are committed.

## Audio level

NDI puts a float value of 1.0 at +4 dBu, which is -20 dBFS in SMPTE terms. The app therefore plays NDI ±10 as full scale.
Senders that put digital full scale at 1.0 will sound 20 dB quiet; `NDICaptureSourceFactory(audioFullScale: 1)` handles them.

## Untested

Nothing here has run against the NDI library or a real source. In particular:

- that `libndi.dylib` exports the `NDIlib_*` functions looked up by name, and loads under the hardened runtime (library validation may refuse a library signed by another team, or any library in an ad-hoc signed app);
- discovery, receiving, reconnection and the web control URL;
- whether a single-field frame reports the field height (assumed) or the full height;
- audio level and channel order from real encoders;
- the layout of the SDK folder, taken from public build scripts.
