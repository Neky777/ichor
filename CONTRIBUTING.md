# Contributing to ICHOR

Start with [the demo](README.md#try-it) and [the session protocol](docs/session.md).
A useful first contribution is a short input stream that exposes a missing
control sequence, a width mistake or a lost update.

## Reproduce a terminal issue

Use synthetic text. Terminal captures can contain commands, access tokens,
file paths and customer data. Strip those before sharing anything.
For sensitive reports, follow [SECURITY.md](SECURITY.md).

```sh
make
printf 'one\rTWO' | build/ichor --cols 8 --rows 2 --json
```

Include the terminal dimensions, input bytes, expected frame and actual
frame. For a session bug, include request boundaries and the revision you
read from. For a display issue, record the macOS version, display scale,
font and whether the headless snapshot is correct.

## Test a change

The basic suite needs Blood 0.0.25, Make and Python 3.9+.

```sh
make check test
```

| Area | Additional check |
| --- | --- |
| C ABI, row updates, input handling | `make native-test` |
| Renderer, selection, keyboard or colors | `make metal-check` on an Apple silicon Mac with Metal |
| Standalone app | `make app app-check` in a logged-in macOS 26+ session |
| macOS disk image | `make dmg` with Swift and Python 3.9+ with venv and pip |
| Replay speed | `make bench` on the same machine before and after |

The [public CI job](.github/workflows/check.yml) runs the core and native
tests, builds the macOS app, verifies its signature and notices, and
mounts the compressed disk image to check the copy and Finder layout.
Run interactive checks locally on a Mac with a display.

The app checks open disposable test windows. Use a temporary shell and
synthetic data. Keep build outputs, recordings and local toolchains out of Git.

## Send a patch

- Describe the observed behavior and add a focused regression case. For parser changes, try splitting the input inside a control sequence or UTF-8 character.
- Check the [ownership boundaries](docs/ownership.md). Keep the host in charge of PTYs and process lifetime.
- For speed claims, share the command, machine, sample count and before/after values. Compare rendered state first. Engine throughput and input-to-display latency need separate measurements.
- Update the affected docs and [changelog](CHANGELOG.md). Explain any ABI, protocol or compatibility change.

Submit only work you can contribute under the [project license](LICENSE).
Keep third-party notices intact. [Aion](brand/aion/ARTWORK.txt) has separate terms.

## Package a macOS preview

Run `make dmg` from a clean checkout on an Apple silicon Mac. The build
uses Apple's disk image tools and installs hash-pinned packaging wheels in
a temporary virtual environment. The app itself uses only system libraries.
The resulting DMG and `SHA256SUMS` are in `dist/`.

Use a tag of the form `v<version>-preview.<build>`. The numbers must match
`CFBundleShortVersionString` and `CFBundleVersion` in
[App-Info.plist](macos/App-Info.plist). A mismatched tag fails packaging.
Pushing a preview tag or running Checks manually saves the image and
checksum in the **ICHOR-macos-arm64** workflow artifact.

Publication is a separate maintainer step. Check the hash, mount the DMG,
copy the app, eject the image and launch the copy. Attach the tested DMG
and its matching checksum to a GitHub pre-release. Describe the signing
status and platform requirements, then point the README download at that
specific asset. Verify the public download from a signed-out session.
