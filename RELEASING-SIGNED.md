> **Disabled.** This guide applies only to the archived signed workflow. See [Releasing](RELEASING.md) for the active developer ZIP workflow.

# Releasing

Rei is distributed directly to users as a Developer ID-signed and Apple-notarized macOS
application. The current file-access contract requires App Sandbox to remain disabled, so this
pipeline does not produce a Mac App Store build.

## Developer Packaging

The CI Release Build job also uploads a `Rei-developer-<commit>` Actions artifact containing an
arm64 application ZIP and `SHA256SUMS`, retained for 14 days. This channel runs on pushes,
pull requests, and manual CI dispatches without release-environment secrets. Download it from the
run's Artifacts section while signed in to GitHub. The packaged app and FFmpeg use ad-hoc signatures;
there is no Developer ID identity or Apple notarization. The protected Release workflow continues
to produce the signed and notarized distribution artifacts described below.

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

Protect `main` with pull requests and require the single `Required Checks` status from `CI`. That
aggregate job fails unless formatting/project validation, SwiftPM tests, the arm64 release
build, static analysis, adapter tests, and the cross-worktree cache check all succeed, so the branch rule does not need to track
each internal job name separately.

Create a protected GitHub environment named `release`. Restrict its deployment branch to `main`;
requiring a maintainer review and preventing self-review are strongly recommended. Configure these
environment variables:

- `APPLE_TEAM_ID`: Apple Developer team identifier
- `APPLE_NOTARY_KEY_ID`: App Store Connect API key identifier
- `APPLE_NOTARY_ISSUER_ID`: App Store Connect API issuer identifier
- `RELEASE_IMMUTABILITY_CONFIRMED`: literal `true`, set only after enabling repository release
  immutability

Configure these environment secrets:

- `APPLE_DEVELOPER_ID_CERTIFICATE_P12_BASE64`: base64-encoded Developer ID Application certificate
  and private key in PKCS #12 form
- `APPLE_DEVELOPER_ID_CERTIFICATE_PASSWORD`: password protecting that PKCS #12 file
- `APPLE_NOTARY_KEY_P8_BASE64`: base64-encoded App Store Connect API private key

For example, prepare the two encoded values locally without writing a second unencrypted copy:

```sh
base64 -i DeveloperIDApplication.p12 | pbcopy
base64 -i AuthKey_KEYID.p8 | pbcopy
```

Limit the API key and certificate to the release environment, rotate them according to the team's
credential policy, and never use personal signing material in pull-request workflows.

For automatic symbolication, set the `SENTRY_AUTH_TOKEN` secret in the `release` environment to a
Sentry organization token with the `org:ci` scope for `balconyjh`. After package verification and
signing credential cleanup, the workflow uploads the arm64 symbols from `Rei.app.dSYM` to
`balconyjh/rei-macos` and waits for processing. It omits source bundles. A missing token produces
a warning and skips the upload. An upload or processing error fails the package job.

GitHub does not grant a workflow `GITHUB_TOKEN` the Administration permission required to query the
repository's immutability setting before publication. The confirmation variable and protected
environment review are therefore the pre-publication guard; the workflow additionally checks the
published Release's `immutable` field and fails loudly if an administrator disabled the setting
after confirmation. That post-publication failure cannot retroactively prevent a brief mutable
release, so treat changes to the setting or confirmation variable as security-sensitive repository
administration.

Release packaging selects the stable Xcode 27.2 toolchain on GitHub's `xcode-27` image so distributed
builds include the macOS 27 UI paths. The deployment target remains macOS 26, and release builds verify
the arm64 architecture. CI runs compilation, quality, static analysis, and cache checks on
`ubuntu-24.04-arm` via headless Xcode 27.3 and runs full runtime and adapter tests on `xcode-27`.
The repository gate accepts Xcode 26.6 or newer when it provides a macOS 26 or newer SDK, so local
Xcode 27 compatibility testing does not require a metadata change. `.xcode-version` is the
recommended local selection, not an equality constraint. GitHub runner images still change over
time; use a controlled self-hosted runner if release reproduction requires a fully frozen host image.

## Automatic Release

1. Update `MARKETING_VERSION`, increment `CURRENT_PROJECT_VERSION`, and update both protocol version
   mirrors in one pull request.
2. Run `./script/check.sh` and merge only after `Required Checks` succeeds.
3. CI validates the resulting `main` commit.
4. `Auto Tag` creates an immutable annotated `vMAJOR.MINOR.PATCH` tag when that version has not been
   tagged before.
5. The `Release` workflow validates the tag against current `main` and runs quality checks, package tests,
   and a Debug build in parallel at the verified commit. After all three pass and any configured
   `release` environment approval, a fresh runner builds the arm64 archive.
6. The workflow exports with a Developer ID Application identity, submits the app and disk image to
   Apple's notary service, staples both tickets, validates Gatekeeper policy, and publishes the
   GitHub Release.

When `main` still declares an already-tagged version, `Auto Tag` succeeds without moving the tag or
publishing again. A version bump is therefore the explicit release decision.

## Release Artifacts

### Bundled Media Tools

Release bundles include `Contents/MacOS/ffmpeg`; users do not need Homebrew. `make build` and
`make archive` first run `script/build_media_tools.sh` to build FFmpeg, LAME, OpenCORE AMR, and
Speex from official source archives pinned by SHA-256 in `script/media-dependencies.lock`.
The build also prepares pkgconf from pinned source. Xcode's Copy Files phase embeds the executable,
with `CodeSignOnCopy` applying the distribution signing identity.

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
checksum manifest, build script, and arm64 configuration logs, distributed in both ZIP
and DMG artifacts. Verification checks the architecture, encoders, licenses, and `otool -L` output;
non-system dynamic library dependencies fail packaging. The separately compiled SILK SDK's license
and provenance notice are included in `Contents/Resources/SILK`.

`make test` and `make test-cached` build for arm64 and supply that executable to
conversion integration tests through `REI_TEST_FFMPEG`. Protocol tests must not implicitly use
another FFmpeg from `/opt/homebrew/bin` or `PATH`.

### Downloads

Each GitHub Release contains:

- `Rei-vMAJOR.MINOR.PATCH.zip`, containing the stapled application bundle
- `Rei-vMAJOR.MINOR.PATCH.dmg`, a signed, notarized, and stapled drag-to-Applications image
- `SHA256SUMS`, covering the ZIP and DMG

The matching dSYM archive and notarization logs are retained as restricted workflow artifacts for
maintainer diagnostics. GitHub also records build provenance attestations for public release assets.

After downloading a release, verify it with:

```sh
shasum -a 256 -c SHA256SUMS
gh attestation verify Rei-v0.1.0.zip --repo Kiyorae/rei
spctl --assess --type execute --verbose=4 /path/to/Rei.app
```

## Recovery

Tags are immutable. Automation never moves or replaces an existing tag.

If automatic tagging was interrupted before creating a tag, run `Auto Tag` manually from `main`.
The optional `source_sha` must be the current full `main` commit SHA. If a valid tag exists but
packaging or GitHub Release publication failed, run `Release` manually from `main` and provide that
tag. The release workflow validates that the tag is on `main`, matches the configured version, and
resolves to the expected source before using release credentials.

Signing timestamps, notarization tickets, and disk-image metadata make a fresh build intentionally
non-reproducible byte-for-byte. Cross-run recovery therefore never mixes assets from two builds. If
an earlier run left a workflow-owned draft containing only the expected asset names, the recovery
run replaces the complete draft asset set with its newly verified ZIP, DMG, and checksum manifest.
An unexpected draft asset or metadata owner fails closed. Once a release is published and immutable,
a recovery run verifies its exact asset set, GitHub digests, checksum manifest, and source marker,
then exits without changing it. Rerunning only a failed publish job remains the fastest recovery
because it reuses that run's retained workflow artifact.

Duplicate runs for the same tag are serialized. Publication asks GitHub to determine `Latest` using
its legacy date-and-semantic-version policy rather than forcing an older recovered version to become
latest. Automation never creates a second release, changes a published asset, or moves a tag.
