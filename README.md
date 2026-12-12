# Rei for macOS

[![CI](https://github.com/Kiyorae/rei/actions/workflows/ci.yml/badge.svg)](https://github.com/Kiyorae/rei/actions/workflows/ci.yml)

> [!WARNING]
> Rei is under active development. It does not yet fully represent the capabilities or behavior of
> the supported protocols and must not be treated as a complete protocol specification or a
> production-parity implementation.

Test chatbots locally on macOS without real accounts. Simulate QQ via OneBot V11, OneBot V12,
Milky, or the QQ Official Bot API. Rei also supports Discord and Feishu. Switch between users
and inspect the events your bot receives.

[Download for macOS 26+](https://github.com/Kiyorae/rei/releases) · [Connect NoneBot](docs/nonebot.md) · [Build from source](docs/development.md)

## Quick start

**Try the demo** from a source checkout with Xcode 26.6 or later. It runs an embedded bot
client with isolated sample data.

```sh
./script/build_and_run.sh --demo
```

**Connect your bot** in the regular app. Choose a bot under **Settings → Personas**, then
configure **Settings → Connection**. The default address is `127.0.0.1:5700`.

Rei supports parts of OneBot V11/V12, Milky 1.3, QQ Official, Discord v10, and Feishu.
See [supported operations](docs/client-capabilities.md) for details and limitations.

[Testing](docs/development.md#testing) · [Contributing](CONTRIBUTING.md) · [Support](SUPPORT.md) · [Security](SECURITY.md)

## Project Provenance

Rei is an independent native macOS implementation inspired by [Akirami’s Matcha](https://github.com/A-kirami/matcha).
Rei and the upstream code (© 2023 Akirami) are licensed under [AGPL-3.0](LICENSE).
