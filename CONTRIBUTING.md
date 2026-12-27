# Contributing

Contributions are welcome through GitHub issues and pull requests.

## Development Setup

Requirements:

- An Apple silicon Mac running a macOS version supported by the selected Xcode
- Xcode 26.6 or later with the macOS 26 or newer SDK
- GNU Make, included with Xcode Command Line Tools

Select a compatible full Xcode installation before building. With `xcodes` installed, run
`xcodes select` to choose the recommended stable version from `.xcode-version`; otherwise set
`DEVELOPER_DIR` to any Xcode 26.6-or-newer application's `Contents/Developer` directory. Command
Line Tools alone are not sufficient. If only Command Line Tools are selected and exactly one full
Xcode is installed in Applications, Make uses it without changing `xcode-select`. CI retains the Xcode
26.6 compatibility checks. The macOS 27 jobs run the native tests, live bot adapters, and cache gate,
and build arm64 releases with the stable Xcode 27.2 SDK.

Run the complete repository gate before opening a pull request:

```sh
./script/check.sh
```

`./script/check.sh` runs `make quality`, `make test-cached`, and an arm64 Debug
application build with warnings treated as errors. Individual layers are also available directly:

```sh
make quality
make test-cached
make test
make build
make analyze
```

Use `make test-cached TEST_FILTER=NativeChatPresentationTests` (or `make test TEST_FILTER=...`) to
run one suite during development. Run the full gate before submitting changes. Use
`make cache-check` when changing build or compiler-cache settings.

Use `activate(_:)` for target/action dispatch in AppKit control tests. The blocking animation in
`performClick` can stop the asynchronous test runner before it reports a result. Verify pointer
feedback, glass materials, and Quick Look in the running app with
`./script/build_and_run.sh --demo --verify`.

`make test-cached` runs `ReiTests` through `Configuration/PackageTests.xcworkspace` with the shared
compilation cache; `make test` runs `swift test` directly. `make build` and `make analyze` exercise
the Xcode application target as an unsigned arm64 Release build, and `make package-developer`
writes an ad-hoc signed developer archive under `.build/developer`. None of these local targets
creates a Developer ID-signed distribution release.

Apply repository formatting with `make format`, then rerun the complete gate.

## Change Guidelines

- Write documentation, code comments, identifiers, and commit messages in English.
- Preserve the boundary between `ReiCore`, transports, protocol implementations, and UI code.
- Add regression tests for fixes and tests for new protocol behavior.
- Keep OneBot, Milky, QQ Official, Discord v10, and Feishu Open Platform wire behavior compatible
  with their documented protocol contracts.
- Avoid unrelated formatting and generated Xcode user-state changes.
- Never commit access tokens, signing certificates, private keys, provisioning profiles, or real
  message data.
- Update README, release, or security documentation when requirements or trust boundaries change.

Isolated Python adapter tests (`REI_INTEROP_PYTHON` with `Tests/Interop/requirements.txt`) and live
Milky interoperability tests (`REI_LIVE_MILKY_*`) are opt-in locally. Follow the instructions in
[the development guide](docs/development.md#testing) and [docs/bot-platforms.md](docs/bot-platforms.md#testing), and never
commit runtime credentials.

## Pull Requests

Keep each pull request focused and describe the resulting behavior. Include the commands and manual
checks actually used for validation. The `Required Checks` CI job must pass before merge.

Security vulnerabilities must follow [SECURITY.md](SECURITY.md) instead of the public issue or
pull-request workflow.
