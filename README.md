# Rei for macOS

[![CI](https://github.com/Kiyorae/rei/actions/workflows/ci.yml/badge.svg)](https://github.com/Kiyorae/rei/actions/workflows/ci.yml)

> [!WARNING]
> Rei is under active development. It does not yet fully represent the capabilities or behavior of
> the supported protocols and must not be treated as a complete protocol specification or a
> production-parity implementation.

Rei is a native macOS development tool that simulates a chat platform. A bot framework connects
to a local QQ, Discord, or Feishu endpoint while you use the app to send
messages as any identity, create groups, and send friend requests. The framework receives the same
events and action responses it would receive in production. No real account is required, there is no
risk-control system to worry about, and you do not need another person to help reproduce an issue.

## Project Provenance

Rei's inspiration and original design come from the upstream
[project by Akirami](https://github.com/A-kirami/matcha). Rei is an independent native macOS
implementation: the upstream project uses Vue and Tauri, while Rei uses AppKit and
uses Apple system frameworks alongside bundled media codecs.

## Releases

[GitHub Releases](https://github.com/Kiyorae/rei/releases) provide Universal 2 ZIP and
DMG downloads for macOS 26 or later. Published application bundles are signed with Developer ID,
notarized by Apple, stapled for offline Gatekeeper verification, and accompanied by SHA-256
checksums and GitHub build provenance. See [RELEASING.md](RELEASING.md) for the complete trust and
recovery model.

### Developer Builds

[CI runs](https://github.com/Kiyorae/rei/actions/workflows/ci.yml) provide a
`Rei-developer-<commit>` artifact after the Release Build job succeeds, including manual runs.
These Universal 2 builds require no Apple signing credentials and are retained for 14 days.
They use ad-hoc signatures for local execution, with no Developer ID signature or notarization.

Download and extract the Actions artifact, verify the enclosed ZIP with `shasum -a 256 -c
SHA256SUMS`, then extract that ZIP and move `Rei.app` to Applications. GitHub requires signing in
to download Actions artifacts. If macOS blocks the app, attempt to open it once, then use
**System Settings > Privacy & Security > Open Anyway** for this app only, after checking the
source commit. See [developer packaging](RELEASING.md#developer-packaging) for local builds.

## Supported Protocols

- OneBot V11, with forward and reverse WebSocket connections
- OneBot V12, with forward and reverse WebSocket connections
- Milky 1.3, with its HTTP API, `/event` WebSocket, and optional WebHook event sinks
- QQ Official Bot API, with app access tokens, a JSON gateway, and signed event callbacks
- Discord API v10, with bot REST endpoints and a JSON gateway
- Feishu Open Platform, with tenant access tokens, IM v1, Protobuf long connections, and event callbacks

For local credentials, client configuration, supported operations, and live SDK tests, see the
[bot platform guide](docs/bot-platforms.md).

Rei is the simulated messaging platform and implements the protocol-facing endpoint; it does not
provide a NoneBot adapter plugin. External adapters and SDKs—such as `nonebot-adapter-onebot`,
`nonebot-adapter-milky`, `nonebot-adapter-qq`, `nonebot-adapter-discord`, and
`nonebot-adapter-feishu`—are consumers that call Rei's endpoints and receive the events Rei
produces. OneBot dispatches by the `action` field over a persistent WebSocket, Milky dispatches API
calls by URL path over HTTP alongside `/event`, and the QQ Official, Discord, and Feishu services
expose provider-compatible REST routes with gateway sockets or HTTP callbacks. All simulated state
remains in Rei.

## Connecting NoneBot

OneBot defines forward and reverse connections from the perspective of the **protocol
implementation**. Rei is the protocol implementation here:

| Mode | Rei role | NoneBot role and configuration |
| --- | --- | --- |
| Forward WebSocket | Server; waits for a connection | Use a `WebSocketClient` driver. Point V11 `ONEBOT_WS_URLS` or V12 `ONEBOT_V12_WS_URLS` at Rei. |
| Reverse WebSocket (recommended) | Client; initiates the connection | V11 uses `ReverseDriver`; V12 uses an ASGI driver such as `DRIVER=~fastapi`. Rei connects to NoneBot's listening address. |

For a reverse connection, select **WebSocket Client (Reverse Connection)** in Rei and enter
NoneBot's `HOST`, `PORT`, and the appropriate path:

- OneBot V11: `/onebot/v11/ws`
- OneBot V12: `/onebot/v12/ws`

For example, if NoneBot listens on `127.0.0.1:8080`, the full V12 address is
`ws://127.0.0.1:8080/onebot/v12/ws`. If NoneBot has an Access Token configured, enter the same value
in Rei. When the two processes run in different containers, virtual machines, or hosts, do not
use `127.0.0.1` to address the other process. Use a service name or address that Rei can actually
reach. See the [NoneBot OneBot connection guide](https://onebot.adapters.nonebot.dev/docs/guide/setup/)
for the complete configuration.

### Milky

Milky is one protocol service rather than a choice between mutually exclusive connection modes.
Starting it always exposes these endpoints on Rei's configured `host:port`:

- `http://host:port/api/<action>`: API called by consumers
- `ws://host:port/event`: event stream consumed over WebSocket

NoneBot's `nonebot-adapter-milky` can consume `/event` with `MILKY_CLIENTS`. For example, if Rei
listens on `127.0.0.1:5700`:

```dotenv
DRIVER=~aiohttp+~fastapi
MILKY_CLIENTS='[{"host":"127.0.0.1","port":"5700","access_token":"the same Token as Rei","secure":false}]'
```

WebHooks are optional additional event sinks; adding one does not disable `/event`. To exercise
NoneBot's `MILKY_WEBHOOK` consumer, add `http://127.0.0.1:8080/milky/` under Rei's **Event
WebHooks**, then configure NoneBot with:

```dotenv
DRIVER=~aiohttp+~fastapi
MILKY_WEBHOOK='{"host":"127.0.0.1","port":"5700","access_token":"the same Token as Rei","secure":false}'
```

The `MILKY_WEBHOOK` host and port point back to Rei's API listener; they are not NoneBot's own
listening address. The configured token is used for API requests, `/event` connections, and WebHook
delivery. Rei can serve `MILKY_CLIENTS` consumers and any number of WebHook destinations at the
same time. A consumer attached through both routes receives the same event twice, so that topology
should be intentional. The app reports **Serving** as soon as the API and event service is ready; it
does not wait for a consumer to connect before allowing simulated messages.

## Architecture

See [Client Capabilities and Protocol Contracts](docs/client-capabilities.md) for available
operations, protocol-specific behavior, persistence guarantees, and test coverage.

- `ReiCore` contains the domain model and storage. Users, groups, and messages are persisted with
  SwiftData, while media uses content-addressed file storage. This module knows nothing about any
  wire protocol.
- `ReiTransport` is the transport layer. Its WebSocket server and client and minimal HTTP/1.1
  server are all built on Network.framework.
- `ReiProtocol` contains the protocol-neutral translation/session boundary and `PlatformService`.
- `ReiOneBot` and `ReiMilky` implement the protocol endpoints consumed by framework adapters.
- `ReiBotAPI` serves the QQ Official, Discord, and Feishu APIs. Each implementation translates messages into the same store and event stream used by the workspace.
- `ReiLogging` provides typed application diagnostics written to OSLog, rotating JSON Lines files,
  and a bounded in-memory window. Log events cannot contain access tokens, message bodies, or raw
  protocol payloads.
- `ReiUI` provides the AppKit interface, including a standalone application log console and a
  collapsible **Raw Events** panel for wire traffic.
- `App/ReiApplication.swift` starts the native application. `ReiApplicationDelegate` in `ReiUI` manages its lifecycle, windows, and menus.

The key invariant lives in `PlatformService`: every state change passes through it, whether it was
triggered by a person pressing Send in the app or by a framework calling `send_group_message`.
Because both paths converge there, a connected framework cannot distinguish activity it caused from
activity initiated by the operator. This is what makes the simulation credible. Protocol encoders
subscribe to the event stream and never write state directly.

## Application Log Console

Open the standalone console with **Window > Log Console** (`⌥⌘L`). It supports searching and
filtering by event, level, and category; viewing and copying structured details; and clearing or
exporting the complete history. The in-memory window retains up to 1,000 records from the current
process. On-disk logs live in the application cache directory and use a 5 MiB active file with up to
five rotated files. Every export creates a unique directory at the chosen location containing raw
JSON Lines records and a structured summary, without overwriting previous exports.

## Build and Run

### Demo Mode

```sh
./script/build_and_run.sh --demo
./script/build_and_run.sh --debug --demo
```

Demo mode uses an isolated in-memory database, preferences, and media cache with one group chat
and one private conversation. It simulates a message or state change every four seconds and
repeats the sequence after approximately two minutes. Switching conversations or scrolling manually
pauses playback; the **Demo** menu controls playback and automatic scrolling. The demo never opens
the normal chat database and does not require an external bot.

An embedded Milky client connects to a local service on an automatically assigned `127.0.0.1`
port using a token generated for each connection. The sidebar reports the actual `get_login_info`
API round-trip time every four seconds. Click the connection status to disconnect or reconnect.
Pausing playback keeps the protocol connected; closing the demo window stops both client and service.

The showcase includes multilingual text, mentions, replies, images, animated GIFs, audio, video,
files, nested forwards, recalls, group reactions, announcements, shared files, highlights, and
profile likes. Raw Events displays the embedded client's actual API requests and event traffic.
The Akame artwork appears in avatars and image messages; its animated variant respects Reduce Motion.

Assets are bundled from `Sources/ReiUI/Resources/Showcase`. Run `make showcase-media` to regenerate
the animated GIF, sound, and video using ImageIO and the bundled FFmpeg build.

### Prerequisites

- macOS 26 or later to run Rei. For development, use a macOS version supported by your selected Xcode.
- A full installation of Xcode 26.6 or newer with the macOS 26 or newer SDK. Command Line Tools alone do not
  include the complete SDK and Swift compiler plugins required by this project.
- Optionally, install `xcodes` to select the repository's recommended stable Xcode version.

### Select the Xcode Toolchain

With `xcodes` installed, run the following commands from the repository root:

```sh
xcodes select
xcodebuild -version
```

`xcodes select` reads `.xcode-version`, which records the recommended stable toolchain rather than an
exact build requirement. Newer Xcode versions are accepted by the repository checks. Without
`xcodes`, select any compatible full Xcode under **Xcode > Settings > Locations > Command Line
Tools**, or set its path for the current shell:

```sh
export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
xcodebuild -version
```

If `xcodebuild` reports `/Library/Developer/CommandLineTools` as the active developer directory,
the standalone Command Line Tools are still selected. Select the full Xcode installation before
continuing.

`make quality` checks capabilities rather than exact identity: Xcode must be at least 26.6, expose a
macOS 26 or newer SDK, and understand the Swift 6.2 package manifest. Xcode 27 and later can
therefore be used for forward-compatibility testing without changing repository metadata.

### Build and Run with Xcode

Prepare the bundled media tools, then open the project with the selected Xcode installation:

```sh
make media-tools
xed Rei.xcodeproj
```

Select the shared `Rei App` scheme and the `My Mac` destination, then choose
**Product > Run** (`⌘R`). The Xcode application target is the sole source of the `.app` bundle,
Info.plist, resources, signing, and archives. `Package.swift` defines the Swift modules and package
tests used by the application, so `swift run` does not produce a runnable Rei app.

### Build and Run from the Command Line

Build and launch a Debug app for the host architecture, then verify that its process started:

```sh
./script/build_and_run.sh --verify
```

The script prepares the media tools through `make build`, asks any running Rei process to exit,
and launches `.build/xcode/Build/Products/Debug/Rei.app`. Use `--debug` to launch under LLDB or
`--logs` to stream application logs.

To build without launching, use the repository targets:

```sh
make build BUILD_CONFIGURATION=Debug BUILD_ARCHS="$(uname -m)"
make build
```

The second command produces an unsigned Universal 2 Release app at
`.build/xcode/Build/Products/Release/Rei.app`. Both commands prepare the required media tools and
use the shared Xcode scheme. Local builds do not require an Apple Developer account. Distribution
builds use the protected release workflow; see [RELEASING.md](RELEASING.md) for signing,
notarization, packaging, and recovery details.

### Cross-Worktree Compilation Cache

The Make targets and Run action use `.build/xcode` inside each checkout for DerivedData. Set
`DERIVED_DATA_PATH` to choose a different location for that checkout. Swift and Clang share Xcode's
per-user CAS at `~/Library/Developer/Xcode/CompilationCache.noindex`. Package checkouts, build
databases, indexes, and products stay in the individual DerivedData directories.

In Xcode, the default DerivedData location includes a hash of the project path and is also unique
per worktree. The app target reads its cache configuration from the project. Package targets use
the IDE's defaults. `make test` uses SwiftPM's per-worktree `.build` directory. `make build` and
`make test-cached` use `script/xcode.sh` to pass the cache configuration to the app, its package targets,
and the package test suite. The default `make check` gate uses the cached test runner.
`make test-cached TEST_FILTER=MediaConversionTests` runs one suite. Both scanners map
the SDK, toolchain, project, products, intermediates, DerivedData, and physical worktree root to
stable prefixes. The Swift package name comes from the manifest's project name so changing a checkout
directory's name preserves the compiler inputs. Use the wrapper for custom `xcodebuild` actions.

Run `make cache-check` to build the same source snapshot in two temporary detached worktrees with
fresh DerivedData and one initially empty, shared benchmark CAS. It reports Xcode's hits divided by cacheable tasks and requires a warm hit rate
of at least 99%. The build logs remain in `.build/cache-check.*/`. Compare runs with the same SDK,
architecture, compiler flags, dependency pins, and sources. Changed inputs legitimately miss.
The check then edits one fixed source literal in a third worktree. It requires a warm rebuild to
retain at least 80% cache hits, to record at least one miss, and to contain the edited literal in
the product's Mach-O binary. Set `CACHE_INVALIDATION_CHECK=0` to skip that pass.
To measure the Universal 2 release configuration instead of native Debug, run
`CACHE_CONFIGURATION=Release CACHE_ARCHS="arm64 x86_64" make cache-check`.
Use `CACHE_PRODUCT=tests make cache-check` to include the package's test bundle in the measurement.

App Sandbox is currently disabled because protocol clients may provide arbitrary local absolute
paths for message attachments. A sandboxed app cannot read those paths without user-mediated
authorization. Supporting Mac App Store distribution would therefore require redesigning the file
transfer contract rather than merely enabling the sandbox.

## Quality Checks

The repository uses `swift-format` from the selected Xcode toolchain. Its complete rule set is
checked into `.swift-format`. Run the unified quality gate from the repository root:

```sh
./script/check.sh
```

The script invokes `make check`, which runs:

1. `make quality` — verifies the Xcode and macOS SDK versions, lints Swift formatting, validates
   `App/Info.plist` and `Rei.xcodeproj/project.pbxproj`, checks SwiftPM and Xcode `Package.resolved`
   pin parity, and verifies `MARKETING_VERSION` parity across `Configuration/Shared.xcconfig`,
   OneBot, and Milky.
2. `make test-cached` — runs the package test suite through Xcode's shared compilation cache with
   warnings treated as errors.
3. `make build BUILD_CONFIGURATION=Debug BUILD_ARCHS="$(uname -m)"` — builds the host-architecture
   Debug `.app` bundle with warnings treated as errors.

It stops at the first failure. Individual validation targets can also be run directly:

```sh
make quality
make test-cached
make test
make build
make analyze
make cache-check
```

To apply formatting changes, run:

```sh
make format
```

The command lists source roots explicitly to avoid generated files under `.build`. Run
`./script/check.sh` again after formatting.

## Testing

```sh
make test-cached
make test
```

The test suite lives in SwiftPM (`Tests/ReiTests`) to preserve white-box access to package
internals. `make test-cached` runs `ReiTests` through `Configuration/PackageTests.xcworkspace` so
test builds share Xcode's compilation cache across worktrees; `make test` runs `swift test`
directly. Both targets prepare the host-architecture media tools first, supply `REI_TEST_FFMPEG` to
conversion tests, treat warnings as errors, and accept `TEST_FILTER=<SuiteOrTest>` to run a subset
without producing an `.app` bundle. Ensure that `xcode-select` or `DEVELOPER_DIR` points to a full
Xcode installation before running them.

To exercise live Python SDK interoperability against `nonebot-adapter-qq`,
`nonebot-adapter-discord`, and `nonebot-adapter-feishu`, install
[`Tests/Interop/requirements.txt`](Tests/Interop/requirements.txt) into an isolated virtual
environment and set `REI_INTEROP_PYTHON`:

```sh
python3 -m venv .build/interop-env
.build/interop-env/bin/python -m pip install -r Tests/Interop/requirements.txt
REI_INTEROP_PYTHON="$PWD/.build/interop-env/bin/python" make test-cached TEST_FILTER=BotAPIContractTests
```

See the [bot platform guide](docs/bot-platforms.md#testing) for additional adapter test filters.

Live interoperability tests against an external `nonebot-adapter-milky` process are also opt-in.
Enable them by setting `REI_LIVE_MILKY_API_PORT`, `REI_LIVE_MILKY_TOKEN`, and
`REI_LIVE_MILKY_SELF_ID`. WebHook scenarios additionally require `REI_LIVE_MILKY_WEBHOOK_URL`;
WebSocket scenarios require `REI_LIVE_MILKY_EXPECT_WEBSOCKET=1`. None of these runtime values are
written to the repository.

## Dependencies

MarkdownView renders Markdown in AppKit. SwiftData persists chat state, Network.framework serves local clients, and SwiftProtobuf encodes Feishu gateway frames. CryptoKit and CommonCrypto support signed and encrypted callbacks. Uniform Type Identifiers describe attachments.

Media conversion uses the vendored SILK C decoder and a bundled FFmpeg executable built with
LAME, OpenCORE AMR, and Speex. Versions and source checksums are pinned in
[`script/media-dependencies.lock`](script/media-dependencies.lock); pkgconf is built as a build-time
tool. The first media build requires network access to download upstream sources. No Homebrew
installation is required. See [bundled media tools](RELEASING.md#bundled-media-tools) and the
[SILK notice](Sources/CSilk/NOTICE.md) for source, build, and licensing details.

## Native Chat and Markdown

An AppKit table reuses message rows and preserves the reading position. The split-view workspace
keeps the conversation sidebar, transcript, collapsible **Conversation Details** inspector (`⌥⌘I`),
and bottom **Raw Events** panel independently resizable. Messages support headings, lists, quotes,
links, highlighted code, tables, and math. Copy Text and the protocol APIs preserve the original
Markdown. Images, animated GIFs, audio, video, and files use Rei's native attachment views.

Operators can edit their own text messages in Discord and Feishu conversations, invoke registered
Discord slash commands (`/name`), and reply within Feishu topic threads. New messages, sends,
reactions, and panel transitions respect Reduce Motion. Historical messages appear in place, and
Jump to Latest returns to live messages when you finish reading older ones.

SwiftPM and Xcode record the exact dependency revisions in their lockfiles. **Rei > About Rei**
lists bundled component licenses and opens the local data directory. See the
[native workspace guide](docs/ui-modernization.md) and
[client capabilities](docs/client-capabilities.md).

## License

Rei for macOS is distributed under the [GNU Affero General Public License v3.0](LICENSE). The
[upstream project's](#project-provenance) code is Copyright © 2023 Akirami and is licensed under the
GNU AGPL v3.0; its logo is separately licensed under CC BY-NC-ND.

## Contributing and Support

See [CONTRIBUTING.md](CONTRIBUTING.md) for the development and pull-request workflow,
[SUPPORT.md](SUPPORT.md) for public support requests, and [SECURITY.md](SECURITY.md) for private
vulnerability reporting and the repository's security boundaries.
