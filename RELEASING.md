# Releasing

GitHub Releases distributes the arm64 developer ZIP built by Linux CI for macOS 26 or later.
It uses ad-hoc signatures and has no verified Apple publisher identity or notarization.
Release does not use a macOS runner, Apple credentials, or a Sentry upload token.

## Developer Packaging

The CI Release Build job uploads a `Rei-developer-<commit>` Actions artifact containing
the ZIP and `SHA256SUMS` for 14 days. Only a successful push to this repository's
`main` branch can supply a release. Pull request and manual CI artifacts are ineligible.

To build and package locally:

```sh
make package-developer
```

The target builds and verifies the arm64 app, embedded frameworks, and FFmpeg, then writes to `.build/developer`. Packaging
signs a temporary copy and leaves the build product unchanged. Existing output files are rejected;
move previous artifacts elsewhere before packaging again. To package an already built app into a
fresh directory, use `./script/package-developer.sh <app-path> <output-directory>`.

Extract the Actions artifact, run `shasum -a 256 -c SHA256SUMS`, extract the enclosed app ZIP, and
move `Rei.app` to Applications. For a quarantined download, attempt to launch it, then approve that
specific app using **System Settings > Privacy & Security > Open Anyway** if macOS blocks it.
Verify the source commit before approving a developer build; these packages carry no verified
publisher identity. See [Apple’s instructions for opening an app from an unknown developer](https://support.apple.com/guide/mac-help/mh40616/mac).

## Release Metadata

`Configuration/Shared.xcconfig` is the source of truth for the public version and bundle build
number:

```xcconfig
CURRENT_PROJECT_VERSION = 1
MARKETING_VERSION = 0.1.0
```

`MARKETING_VERSION` must use `MAJOR.MINOR.PATCH`, and `CURRENT_PROJECT_VERSION` must be a positive
integer. The OneBot and Milky implementation-version responses currently mirror the public version
in source. `make project-check` rejects a release metadata change until all three values agree.

## Repository Configuration

Before the first release, enable **Release immutability** under the repository's release settings.
The workflow deliberately fails its final verification if GitHub does not report the published
release as immutable. Also create an active tag ruleset for `v*` that restricts tag updates and
deletions. Tag creation must remain available to `github-actions[bot]`; the automation never needs
permission to move or delete a tag.

Protect `main` and require the aggregate `Required Checks` job. The Linux checks run on
every push. Native macOS tests are optional in CI and do not run in Release.

## Automatic Release

1. Bump the marketing version, build number and both protocol mirrors together.
2. Run `./script/check.sh` locally before opening a pull request.
3. After successful main push CI, Auto Tag creates a new annotated version tag and
   dispatches Release with its exact commit. Existing tags stay in place.
4. Release validates the tag, main history, version and build number. It downloads
   the developer artifact from the matching successful CI run, checks its SHA-256
   manifest, ZIP integrity, bundle metadata and arm64 executables.
5. Release uploads only `Rei-v<version>-<build>-developer.zip`. The notes include its
   SHA-256 digest. Compare it with `shasum -a 256 <file>` before opening the ZIP.
   The workflow verifies the draft and published asset, including GitHub's digest.
   Public repositories also record an artifact attestation.

## Recovery

If tagging failed, run Auto Tag on the current main commit. For an existing tag,
run Release from main with the exact tag, for example:

```sh
gh workflow run release.yml --ref main -f release_tag=v0.2.0
```

An existing immutable developer release is verified without modification. Recovery
can replace an incomplete workflow-owned draft for the same source and ZIP name.
If the CI artifact expired, rerun the original main push CI build for the tagged
commit before dispatching Release again. Never move the tag or substitute a build
from another commit.

## Disabled signed release

The original [signed workflow](.github/workflows/release-signed.yml.disabled) and
[setup guide](RELEASING-SIGNED.md) remain available. To restore it, review the
runner and credential requirements, then replace `release.yml` with the archived
definition in a reviewed change. Keep the same dispatch inputs. Do not republish
an existing developer release as a signed build under the same tag.

## Bundled Media Tools

Release bundles include `Contents/MacOS/ffmpeg`; users do not need Homebrew. `make build` and
`make archive` first run `script/build_media_tools.sh` to build FFmpeg, LAME, OpenCORE AMR, and
Speex from official source archives pinned by SHA-256 in `script/media-dependencies.lock`.
The build also prepares pkgconf from pinned source. Xcode's Copy Files phase embeds the executable.

```sh
make media-tools
./script/verify_media_tools.sh .build/media-dependencies/bundle/ffmpeg
```

Building requires full Xcode and the system make, curl, and tar tools. It does not use Homebrew
headers or dynamic libraries. The first build needs access to upstream source sites and supports
standard `HTTPS_PROXY` / `ALL_PROXY` settings. Archives are cached under
`.build/media-dependencies/downloads`. Build results are reused according to the sources, build
script, Xcode/SDK, deployment target, and architecture combination. `MEDIA_BUILD_JOBS` defaults to
4. Run `make media-tools` before building directly in Xcode.

FFmpeg uses an LGPL 3.0 configuration with `--enable-version3` for Apache 2.0-licensed OpenCORE
AMR; GPL and nonfree components are disabled. H.264 output uses system VideoToolbox. The bundle's
`Contents/Resources/MediaTools` directory contains the corresponding source archives, licenses,
checksum manifest, build script, and arm64 configuration logs, distributed in the ZIP. Verification checks the architecture, encoders, licenses, and `otool -L` output;
non-system dynamic library dependencies fail packaging. The separately compiled SILK SDK's license
and provenance notice are included in `Contents/Resources/SILK`.

`make test` and `make test-cached` build for arm64 and supply that executable to
conversion integration tests through `REI_TEST_FFMPEG`. Protocol tests must not implicitly use
another FFmpeg from `/opt/homebrew/bin` or `PATH`.
