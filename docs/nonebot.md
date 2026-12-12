# Connecting NoneBot

## Supported Protocols

- OneBot V11, with forward and reverse WebSocket connections
- OneBot V12, with forward and reverse WebSocket connections
- Milky 1.3, with its HTTP API, `/event` WebSocket, and optional WebHook event sinks
- QQ Official Bot API, with app access tokens, a JSON gateway, and signed event callbacks
- Discord API v10, with bot REST endpoints and a JSON gateway
- Feishu Open Platform, with tenant access tokens, IM v1, Protobuf long connections, and event callbacks

For local credentials, client configuration, supported operations, and live SDK tests, see the
[bot platform guide](bot-platforms.md).

Rei is the simulated messaging platform and implements the protocol-facing endpoint; it does not
provide a NoneBot adapter plugin. External adapters and SDKs—such as `nonebot-adapter-onebot`,
`nonebot-adapter-milky`, `nonebot-adapter-qq`, `nonebot-adapter-discord`, and
`nonebot-adapter-feishu`—are consumers that call Rei's endpoints and receive the events Rei
produces. OneBot dispatches by the `action` field over a persistent WebSocket, Milky dispatches API
calls by URL path over HTTP alongside `/event`, and the QQ Official, Discord, and Feishu services
expose provider-compatible REST routes with gateway sockets or HTTP callbacks. All simulated state
remains in Rei.

## Configure Rei

Choose a bot persona under **Settings > Personas**, then select the protocol and credentials under
**Settings > Connection**. By default, Rei listens on `127.0.0.1:5700`. When NoneBot and Rei run in
different containers, virtual machines, or hosts, do not use `127.0.0.1` to address the other
process; use a service name or address that the peer can actually reach.

## OneBot V11 and V12

OneBot defines forward and reverse connections from the perspective of the **protocol
implementation**. Rei is the protocol implementation here:

| Mode | Rei Connection Mode | NoneBot role and configuration |
| --- | --- | --- |
| Forward WebSocket | **WebSocket Server** | Use a `WebSocketClient` driver (such as `DRIVER=~websockets`). Point V11 `ONEBOT_WS_URLS` or V12 `ONEBOT_V12_WS_URLS` at Rei. |
| Reverse WebSocket (recommended) | **WebSocket Client** | V11 uses `ReverseDriver`; V12 uses an ASGI driver such as `DRIVER=~fastapi`. Rei connects to NoneBot's listening address. |

For a reverse connection, select **WebSocket Client** in Rei and enter NoneBot's `HOST`, `PORT`,
and the appropriate path:

- OneBot V11: `/onebot/v11/ws`
- OneBot V12: `/onebot/v12/ws`

For example, if NoneBot listens on `127.0.0.1:8080`, the full V12 address is
`ws://127.0.0.1:8080/onebot/v12/ws`. If NoneBot has an Access Token configured, enter the same value
in Rei. See the
[NoneBot OneBot connection guide](https://onebot.adapters.nonebot.dev/docs/guide/setup/) for the
complete configuration.

## Milky

Milky is one protocol service rather than a choice between mutually exclusive connection modes.
Starting **Milky Service** always exposes these endpoints on Rei's configured `host:port`:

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

## QQ Official

Select **QQ Official** in Rei and enter a local app secret in **Access Token**. **Application ID**
defaults to the bot persona ID unless overridden. Keep **Conversation Events** set to **Groups and
C2C** for v2 group and private chats, or select **Guild Channels and DMs** for guild traffic.

To connect `nonebot-adapter-qq` over the WebSocket gateway (leave **Event Callback URL** empty in
Rei):

```dotenv
DRIVER=~none+~aiohttp
QQ_API_BASE=http://127.0.0.1:5700/
QQ_AUTH_BASE=http://127.0.0.1:5700/app/getAppAccessToken
QQ_BOTS='[{"id":"<Application ID>","secret":"<Access Token>","intent":{"c2c_group_at_messages":true,"group_members":true}}]'
```

When using **Guild Channels and DMs**, enable `"guild_messages": true` and `"direct_message": true`
in `intent`.

To receive Ed25519-signed HTTP callbacks instead, set Rei's **Event Callback URL** to
`http://127.0.0.1:8080/qq/webhook` and configure an ASGI + HTTP client driver:

```dotenv
DRIVER=~fastapi+~aiohttp
QQ_API_BASE=http://127.0.0.1:5700/
QQ_AUTH_BASE=http://127.0.0.1:5700/app/getAppAccessToken
QQ_BOTS='[{"id":"<Application ID>","secret":"<Access Token>","use_websocket":false,"intent":{"c2c_group_at_messages":true}}]'
```

Rei verifies the receiver's challenge signature before sending events.

## Discord

Select **Discord** in Rei and enter a local bot token in **Access Token** (**Application ID**
defaults to the bot persona ID). Rei serves Discord v10 REST routes and `/gateway/bot` under
`http://127.0.0.1:5700/api/v10`.

Configure `nonebot-adapter-discord` with a forward driver (`HTTPClient` + `WebSocketClient`) and
enable `message_content` so unmentioned guild messages include text and attachments:

```dotenv
DRIVER=~none+~aiohttp
DISCORD_BOTS='[{"token":"<Access Token>","intent":{"guild_messages":true,"direct_messages":true,"message_content":true}}]'
```

Point the registered adapter at Rei's local API base in `bot.py` before calling `nonebot.run()`:

```python
import nonebot
from yarl import URL
from nonebot.adapters.discord import Adapter

driver = nonebot.get_driver()
driver.register_adapter(Adapter)
nonebot.get_adapter(Adapter).base_url = URL("http://127.0.0.1:5700/api/v10")
```

## Feishu

Select **Feishu** in Rei, enter a local app secret in **Access Token**, and set **Verification
Token** (**Application ID** defaults to the bot persona ID; `nonebot-adapter-feishu` requires a
`verification_token` value even in WebSocket mode).

To connect `nonebot-adapter-feishu` over a Protobuf WebSocket long connection (leave **Event
Callback URL** empty in Rei):

```dotenv
DRIVER=~none+~aiohttp
FEISHU_BOTS='[{"app_id":"<Application ID>","app_secret":"<Access Token>","verification_token":"<Verification Token>","api_base":"http://127.0.0.1:5700","protocol":"ws"}]'
```

To receive v2 HTTP event callbacks instead, set Rei's **Event Callback URL** to
`http://127.0.0.1:8080/feishu/<Application ID>` (and configure the same optional **Encrypt Key** on
both sides when testing AES-encrypted callbacks):

```dotenv
DRIVER=~fastapi+~aiohttp
FEISHU_BOTS='[{"app_id":"<Application ID>","app_secret":"<Access Token>","verification_token":"<Verification Token>","encrypt_key":"<Optional Encrypt Key>","api_base":"http://127.0.0.1:5700","protocol":"http"}]'
```

See the [bot platform guide](bot-platforms.md) for Discord slash commands and private
ephemeral attachments, QQ group moderation and media uploads, and Feishu topic threads.
