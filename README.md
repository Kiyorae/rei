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

## Project Provenance

Rei is an independent native macOS implementation inspired by [Akirami’s Matcha](https://github.com/A-kirami/matcha).
Rei and the upstream code (© 2023 Akirami) are licensed under [AGPL-3.0](LICENSE).
