# Repository Guide

Rei is a native macOS app for testing chatbots locally. It runs on Apple silicon
(`arm64`) with macOS 26 or later. This guide covers everyday work for contributors
and coding agents. Keep it in sync when modules, commands, or test locations change.

Use English for code identifiers, comments, documentation, user-facing copy, commit
messages, and pull requests. See [CONTRIBUTING.md](CONTRIBUTING.md) for setup and
review requirements.

## Workspace Layout

[Package.swift](Package.swift) defines the Swift modules and tests. The shared
`Rei App` scheme in `Rei.xcodeproj` builds the application bundle.

| Path | Responsibility |
| --- | --- |
| `App/` | Application entry point, bundle metadata, and assets |
| `Sources/ReiUI/` | AppKit controllers, workspace state, settings, and the demo |
| `Sources/ReiCore/` | Domain entities, SwiftData persistence, and asset storage |
| `Sources/ReiTransport/` | HTTP and WebSocket connections over Network.framework |
| `Sources/ReiProtocol/` | Shared platform operations, sessions, media services, and adapter contracts |
| `Sources/ReiOneBot/`, `Sources/ReiMilky/` | OneBot V11/V12 and Milky request handling and event encoding |
| `Sources/ReiBotAPI/` | QQ Official, Discord v10, and Feishu HTTP APIs, gateways, and callbacks |
| `Sources/ReiMCP/` | Built-in Streamable HTTP Model Context Protocol server and workspace tools |
| `Sources/ReiLogging/` | Typed diagnostics, local logs, and Sentry filtering |
| `Sources/CSilk/` | Vendored SILK decoder and its C interface |
| `Tests/ReiTests/`, `Tests/Interop/` | Swift Testing suites, fixtures, and Python adapter dependencies |

## Dependencies

- Declare Swift dependencies in `Package.swift` and link each product to the targets
  that use it. Keep [SwiftPM pins](Package.resolved) and [Xcode pins](Rei.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved)
  aligned. Run `make quality` to check them.
- When adding a shipped component, update [acknowledgements](Sources/ReiUI/Support/ComponentAcknowledgement.swift)
  and include its license in `Sources/ReiUI/Resources/Licenses/`.
- Pin media source archives and checksums in [media-dependencies.lock](script/media-dependencies.lock).
  Use the bundled FFmpeg for conversion tests. The Make targets set `REI_TEST_FFMPEG`
  and prepare the helper automatically. Run `make media-tools` before building in Xcode.

## Development Workflow

Run commands from the repository root with full Xcode 26.6 or newer and the macOS 26+
SDK. If multiple Xcodes are installed, set `DEVELOPER_DIR` to the selected installation's
`Contents/Developer` directory. The first build downloads dependencies.

```sh
make quality                              # Check formatting, project metadata, and pins
make test-cached TEST_FILTER=OneBotWireTests  # Run one suite through Xcode
make test-cached                          # Run the package tests with Xcode's compiler cache
make test                                 # Run the same suite through SwiftPM
make build BUILD_CONFIGURATION=Debug      # Build the Debug app
./script/build_and_run.sh --demo --verify # Launch the demo and check the process
make build verify-arm64                   # Build and verify the unsigned Release app
make analyze                              # Run static analysis
make package-developer                    # Create an ad-hoc signed ZIP in .build/developer
./script/check.sh                         # Run quality, cached tests, and the Debug build
```

Start with the checks relevant to the change. Run `./script/check.sh` before opening a
pull request. Report what ran, what failed, and which checks were skipped. The launch
script closes existing Rei processes across worktrees. Coordinate with anyone using
a running instance before relaunching.

### Worktrees and Compilation Caching

- Keep DerivedData in each checkout's `.build/xcode`. Give each worktree a distinct
  `DERIVED_DATA_PATH` if you override it. Scope local cleanup to that checkout.
- Use Make or [script/xcode.sh](script/xcode.sh) to share Swift and Clang compilation
  results through the per-user CAS at `~/Library/Developer/Xcode/CompilationCache.noindex`.
  Preserve the worktree root and DerivedData mappings in
  [CompilationCache.xcconfig](Configuration/CompilationCache.xcconfig).
- Run `make cache-check` after changing build or cache settings. Its isolated CAS must
  reach at least 99% hits across fresh worktrees with identical inputs. A source edit
  must produce a cache miss, retain at least 80% hits, and appear in the binary.

## Testing

### Test Design

Use Swift Testing in `Tests/ReiTests/`. Cover bug fixes with regression cases and new
protocol behavior with contract tests. Look for an existing suite and fixture first.
Parameterize related inputs when they share the same setup and expected behavior.

Assert observable results such as a reply, an emitted event, a persisted change, or a
visible control state. For performance work, name the workload and report comparable
measurements. Distinguish compiler cache hit rates from elapsed build time.

### Protocol and Persistence Compatibility

- Check [client capabilities](docs/client-capabilities.md) before changing a wire contract.
  Start with `OneBotWireTests`, `MilkyWireTests`, or `BotAPIContractTests`. Exercise the
  affected transport when changing authentication, framing, or delivery.
- Check both the reply and its side effects. For example, a rejected send should return
  the protocol's expected error and leave message history and outbound events unchanged.
- For storage or settings migrations, load data written in the earlier format, verify
  the migrated values, and reopen the store to check persistence.
- Python adapter and live Milky tests are opt-in locally. Follow the
  [testing guide](docs/development.md#testing) for isolated dependencies and runtime settings.

### AppKit

Use [activate(_:)](Tests/ReiTests/NativeControlAction.swift) for target/action dispatch.
The animation in `performClick` can terminate an asynchronous run early. Confirm that the
runner prints its final test summary. Check pointer feedback, glass effects, and Quick
Look in the running app.

## API Conventions

### Ownership and Visibility

Route GUI and bot mutations through `PlatformService` so both paths produce consistent
state and events. Keep protocol-specific names, codes, and envelopes in the adapters.
Encoders read domain events and leave the store untouched. `ProtocolSession` owns the
transport lifecycle and event delivery.

Keep AppKit work on the main actor. Respect existing actor boundaries and recheck the
active session after suspension before publishing results. Use the narrowest Swift
access level that serves callers. Document public behavior, errors, and compatibility
constraints where the API is declared.

### Errors and Diagnostics

Treat cancellation as control flow. Map expected client errors to protocol replies.
Report internal failures through typed `SessionDiagnostic` and `AppLogEvent` values.
Keep credentials, account IDs, message bodies, raw error text, and file paths out of
diagnostics. Raw traffic belongs in the bounded local inspector.

Preserve the Sentry opt-out. When changing [reporting](Sources/ReiLogging/SentryReporting.swift),
test the serialized payload with synthetic sensitive values in `SentryReportingTests`.
Follow [SECURITY.md](SECURITY.md) for authentication, request limits, attachment handling,
WebHook redirects, and private vulnerability reporting.

## Changes and Releases

- Keep diffs focused and follow `.swift-format`. Update affected user guides and protocol
  documentation alongside behavior changes. Describe observable changes and any migration
  steps in the pull request. GitHub generates release notes from merged changes.
- Preserve the `Required Checks` job when editing the [CI matrix](.github/workflows/ci.yml).
  Keep shared build caches in [unsigned jobs](.github/actions/macos-cache/action.yml).
- A version bump triggers release automation after CI succeeds on `main`. For an intended
  release, update `MARKETING_VERSION`, increment `CURRENT_PROJECT_VERSION` in
  [Shared.xcconfig](Configuration/Shared.xcconfig), and update the OneBot and Milky
  version responses together.
- The [release workflow](.github/workflows/release.yml) checks the tagged commit, builds
  a fresh arm64 archive, and verifies the app and matching dSYM. Keep signing credentials
  and `SENTRY_AUTH_TOKEN` in the release environment. Only the public client DSN belongs
  in the app. See [RELEASING.md](RELEASING.md) for signing, notarization, and recovery.
