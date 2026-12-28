# Rei for macOS

[![CI](https://github.com/Kiyorae/rei/actions/workflows/ci.yml/badge.svg)](https://github.com/Kiyorae/rei/actions/workflows/ci.yml)

> [!WARNING]
> Rei is under active development. It does not yet fully represent the capabilities or behavior of
> the supported protocols and must not be treated as a complete protocol specification or a
> production-parity implementation.

Test chatbots locally on macOS without real accounts. Switch between simulated users, send
messages, and inspect the events your bot receives. You can also run the same scenarios from
an MCP client.

Rei supports parts of OneBot V11/V12, Milky 1.3, the QQ Official Bot API, Discord v10, and
Feishu. See [supported operations](docs/client-capabilities.md) for coverage and limitations.

[Download for Apple silicon · macOS 26+](https://github.com/Kiyorae/rei/releases) · [Connect NoneBot](docs/nonebot.md) · [MCP server](docs/mcp.md) · [Build from source](docs/development.md)

<p align="center">
  <a href="docs/screenshots/chat.png"><img src="docs/screenshots/chat.png" width="49%" alt="Group conversation with a pinned chat, message previews, and the floating composer"></a>
  <a href="docs/screenshots/details.png"><img src="docs/screenshots/details.png" width="49%" alt="Conversation details in dark mode with members, files, announcements, and highlights"></a>
</p>

## Quick start

### Explore the demo

Choose **Simulation → Demo Mode** to try Rei without connecting your own bot. An embedded
Milky client exchanges messages and events in an isolated, in-memory workspace. Select
another conversation or scroll through history to pause playback. Use **Simulation → Resume Demo**
to follow the conversation again. Turn off **Demo Mode** to return to your regular workspace.

From a source checkout with Xcode 26.6 or later, you can also launch the demo directly.

```sh
./script/build_and_run.sh --demo
```

### Test your own bot

1. Choose **File → New Group…** (⇧⌘N). On first launch, name the group, its owner, and the bot.
   Rei creates the personas and opens the group. Use **Rei → Settings… → Personas** to change
   the sending identity or bot account later.
2. Open **Settings… → Connection** (⌘,). Choose the protocol and connection mode, check the
   endpoint, and click **Save**. The default address is `127.0.0.1:5700`.
3. Configure your bot framework to use the matching endpoint and token. Choose
   **Simulation → Connect / Disconnect** (⇧⌘K) to start the connection.
4. Send a message as the group owner. Open **Raw Events** from the toolbar to inspect the
   payloads and filter received or sent traffic.

Switch personas in the sidebar to test the same conversation from different accounts. Each
persona has a separate draft in each chat. Open **Conversation Details** (⌥⌘I) to inspect
members, files, announcements, and highlights where the selected protocol supports them.

[Workspace guide](docs/ui-modernization.md) · [Demo and development](docs/development.md#demo-mode)

### Connect a coding agent with MCP

Rei's optional Model Context Protocol (MCP) server gives a coding agent access to your active
workspace. For example, ask it to create a group, send a message as a test user, and inspect
the bot's reply and raw events.

1. Open **Rei → Settings… → MCP** and turn on **Local MCP Server**. The default Streamable
   HTTP endpoint is `http://127.0.0.1:5710/mcp`.
2. Set an **Access Token** if needed. Rei requires one for non-loopback addresses.
3. Click **Copy JSON**, then **Save**. Paste the JSON into your client's MCP configuration.
   If you set a token, replace `<your-access-token>` with its value.

[MCP configuration and available tools](docs/mcp.md)

### Diagnostics

Rei sends crash reports, error categories, and sampled workspace and protocol startup timings
to Sentry by default. Turn off **Send diagnostics to Sentry** in **Settings → About → Privacy**
at any time. Message contents, account IDs, credentials, file paths, and raw traffic stay out
of reports. [Diagnostic fields and configuration](docs/development.md#sentry-diagnostics)

<details>
<summary>More examples from an earlier build</summary>

<p align="center">
  <a href="docs/screenshots/group-chat.png"><img src="docs/screenshots/group-chat.png" width="76%" alt="Group chat with replies and an image"></a>
  <br>
  <a href="docs/screenshots/raw-events.png"><img src="docs/screenshots/raw-events.png" width="37%" alt="Raw Events showing Milky traffic below the conversation"></a>
  <a href="docs/screenshots/markdown.png"><img src="docs/screenshots/markdown.png" width="37%" alt="Markdown with a checklist, Swift code, and a table"></a>
</p>
</details>

[Testing](docs/development.md#testing) · [Contributing](CONTRIBUTING.md) · [Support](SUPPORT.md) · [Security](SECURITY.md)

## License and acknowledgements

Rei is an independent native macOS implementation inspired by [Akirami’s Matcha](https://github.com/A-kirami/matcha).
Rei and the upstream code (© 2023 Akirami) are licensed under [AGPL-3.0](LICENSE).

Open **Rei → Settings… → About → Components & Licenses** to read third-party notices offline.
The repository includes [package and tool notices](Sources/ReiUI/Resources/Licenses) and the
[Skype SILK SDK license](Sources/CSilk/LICENSE). The [media build](RELEASING.md#bundled-media-tools)
packages the FFmpeg helper's licenses and source archives in `Contents/Resources/MediaTools`.

<details>
<summary>Third-party projects and licenses</summary>

| Project | License |
| --- | --- |
| [MarkdownView](https://github.com/Innei/MarkdownView), [Litext](https://github.com/Lakr233/Litext), [Highlightr](https://github.com/raspu/Highlightr), [LRUCache](https://github.com/nicklockwood/LRUCache) | MIT |
| [highlight.js](https://github.com/highlightjs/highlight.js) | BSD-3-Clause |
| [SwiftMath](https://github.com/mgriebling/SwiftMath) | MIT and [font notices](Sources/ReiUI/Resources/Licenses/SwiftMath.txt) |
| [swift-cmark](https://github.com/swiftlang/swift-cmark) | BSD-2-Clause and [additional notices](Sources/ReiUI/Resources/Licenses/swift-cmark.txt) |
| [SwiftProtobuf](https://github.com/apple/swift-protobuf), [swift-collections](https://github.com/apple/swift-collections), [swift-system](https://github.com/apple/swift-system) | Apache-2.0 with Swift exception |
| [Sentry](https://github.com/getsentry/sentry-cocoa) | MIT and [additional notices](Sources/ReiUI/Resources/Licenses/Sentry.txt) |
| [MCP Swift SDK](https://github.com/modelcontextprotocol/swift-sdk) | [Apache-2.0 and MIT](Sources/ReiUI/Resources/Licenses/MCP.txt) |
| [swift-log](https://github.com/apple/swift-log), [swift-crypto](https://github.com/apple/swift-crypto) | Apache-2.0 |
| [Yams](https://github.com/jpsim/Yams), [libyaml](https://github.com/yaml/libyaml) | MIT |
| [Skype SILK SDK](Sources/CSilk/NOTICE.md) | [Skype SDK License](Sources/CSilk/LICENSE) |
| [FFmpeg](https://ffmpeg.org/) | LGPL-3.0-or-later |
| [LAME](https://lame.sourceforge.io/) | LGPL-2.0-or-later |
| [OpenCORE AMR](https://opencore-amr.sourceforge.net/) | Apache-2.0 |
| [Speex](https://www.speex.org/) | BSD-3-Clause |

| Additional packages in [Package.resolved](Package.resolved) and build tools | License |
| --- | --- |
| [swift-asn1](https://github.com/apple/swift-asn1) | Apache-2.0 |
| [swift-nio](https://github.com/apple/swift-nio) | Apache-2.0 and [additional notices](Sources/ReiUI/Resources/Licenses/swift-nio.txt) |
| [swift-atomics](https://github.com/apple/swift-atomics) | Apache-2.0 with Swift exception |
| [pkgconf](https://github.com/pkgconf/pkgconf) | ISC |
| [xcodebuild-linux-action-arm64](https://github.com/owngoal-dev/xcodebuild-linux-action-arm64) | MIT |

</details>
