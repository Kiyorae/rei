# Local Bot Platforms

Choose a bot persona and protocol in Settings. Use a local token or app secret, then start the connection. `127.0.0.1:5700` is the default service address. The application ID defaults to the persona ID and can be set independently. Each service uses the same users, groups, media store, and history as the workspace.

| Platform | Authentication and discovery | Event delivery | Chat operations |
| --- | --- | --- | --- |
| QQ Official | `POST /app/getAppAccessToken`, `QQBot` authorization, `/gateway/bot`, `/users/@me` | Identify, heartbeat, resume, C2C and group messages, guild channel and direct messages, friendship and membership events, Ed25519-signed callbacks | Send and recall messages, upload media, send Markdown, list guilds, channels and members, and moderate group membership with whole-group and per-member mutes, blacklists, batch removal, and join approvals |
| Discord v10 | `Bot` authorization, `/api/v10/gateway/bot`, `/api/v10/users/@me` | JSON gateway with Hello, Identify, Ready, intent filtering, heartbeat ACK, sequence numbers, bounded resume, and command interactions | DMs, guild channels, message history, sends, edits, replies, recalls, multipart attachments, private ephemeral attachments with signed downloads, group reactions, member lookup, and application commands |
| Feishu | `POST /open-apis/auth/v3/tenant_access_token/internal`, tenant bearer tokens, `/open-apis/bot/v3/info` | `/callback/ws/endpoint`, ticketed binary Protobuf frames, ping/pong, v2 event callbacks with URL verification and optional AES encryption | IM v1 sends, rich posts, edits, mentions, replies, threaded replies, recall, paginated chat and thread history, image and file upload/download, and group reactions |

Rei models a group as one text channel in a Discord guild. QQ v2 uses the group's ID as its `group_openid` and the peer persona's ID as its `openid`. Feishu exposes `ou_` user IDs, `oc_` chat IDs, and `om_` message IDs. Use the identifiers returned by events and REST responses. Message operations enforce the bot's persona, membership, mute state, and recall permissions.

## Connecting Clients

**QQ Official.** Set `QQ_API_BASE=http://127.0.0.1:5700/` and `QQ_AUTH_BASE=http://127.0.0.1:5700/app/getAppAccessToken`. Add the local app ID and secret to `QQ_BOTS` and enable the `c2c_group_at_messages` intent for C2C and group chat. For callbacks, set `use_websocket` to false and enter the consumer's `/qq/webhook` URL in Rei. Rei verifies that the receiver can sign a fresh challenge before sending events. [QQ bot documentation](https://bot.q.qq.com/wiki/)

**Discord.** Set the client's REST base to `http://127.0.0.1:5700/api/v10` and give it Rei's local bot token. Discover the WebSocket through `GET /gateway/bot`. Select uncompressed JSON, one shard, and the message intents needed by the bot. For `nonebot-adapter-discord` 1.1.11, set `nonebot.get_adapter(Adapter).base_url` to the local `yarl.URL` immediately after registering the adapter. [Discord gateway documentation](https://docs.discord.com/developers/events/gateway)

**Feishu.** Set `api_base` to `http://127.0.0.1:5700` in `FEISHU_BOTS`. Match `app_id`, `app_secret`, and `verification_token` to Rei. Use `protocol="ws"` for long connections. For HTTP callbacks, set `protocol="http"` and enter `http://127.0.0.1:8080/feishu/<app_id>` in Rei. Set the same optional encrypt key on both sides. [Feishu event subscriptions](https://open.feishu.cn/document/server-docs/event-subscription-guide/overview)

These endpoints simulate bot messaging. Discord voice and production rate limits, QQ payment and audit services, and Feishu office applications have separate platform contracts. The API returns an error for unimplemented routes. Resumable JSON gateway sessions retain up to 128 dispatches for 60 seconds after disconnecting. Restarting the local service starts a new session.

For QQ guild clients, select **Guild Channels and DMs** under **Conversation Events**. Enable `guild_messages` for ordinary channel messages and `direct_message` for guild DMs. The default **Groups and C2C** uses the v2 group and user routes.

QQ v2 supports inline uploads and the SDK's prepare, upload, confirm, and finish sequence for files up to 64 MiB. Upload grants expire after ten minutes. A supported friendship or group membership notice permits one `event_id` reply in the originating conversation during its five-minute reply window.

To exercise a Discord slash command, register a global or guild chat-input command through the client's regular command API. Type its `/name` and arguments in the workspace as the operator. The client receives `INTERACTION_CREATE` and can acknowledge immediately or defer, then retrieve, edit, delete, or follow up on its response. Public responses appear in the originating chat. Ephemeral text replies use `flags: 64` and are accessible to their originating interaction token. The visibility of a deferred response also applies to its first follow-up.

Private ephemeral attachments follow the same immediate, deferred, and follow-up completion paths. They never enter the shared media store and are served only through signed URLs scoped to the issuing interaction token, with `GET` and `HEAD` support. The local service caps a file at 8 MiB, each interaction at 16 MiB and 32 files, and the service at 64 MiB and 1024 private files. Content-only edits retain private attachments; an `attachments` manifest retains, removes, or replaces them, and deleting a message or letting its interaction expire immediately invalidates the signed URLs. A URL issued by one interaction cannot read another interaction's bytes.

The `/api/v10/ephemeral-attachments` download URL is a Rei-local extension, not a Discord v10 API route. The SDK sees it only as the attachment's `url` and `proxy_url`; NoneBot must allow `127.0.0.1` and HTTP when fetching those bytes.

QQ v2 implements the moderation routes instead of rejecting them: whole-group and per-member mutes, multi-member mutes, blacklists, batch removal, and join approval all mutate the local workspace. Rei caps blacklist, join-request, and member listings at 100 entries per page, and each QQ message accepts at most five distinct reply sequences; group reply windows last five minutes and private windows one hour. Role CRUD beyond toggling the administrator role, announcements, and threads are not implemented. Join-request cursors are opaque local request IDs rather than provider cursors. Batch moderation is transactional: one invalid, missing, or equal-or-higher-ranked target rejects the whole batch.

Feishu `reply_in_thread=true` creates a topic reply and returns an `omt_` thread ID. Thread history uses `container_id_type=thread` and returns the root message followed by its replies in order; Rei omits those thread replies from `container_id_type=chat` results. Chat and thread history accept `page_size` from 1 to 50, default to 20, and thread history rejects `start_time` and `end_time`. Ordinary nested Feishu replies retain their parent and root IDs.

Feishu does not model provider-specific history-before-joining visibility. History reflects the retained local workspace transcript rather than the subset a newly added bot would be able to read on Feishu.

## Testing

`make test-cached TEST_FILTER=BotAPIContractTests` (or `make test TEST_FILTER=...`) exercises local HTTP and WebSocket contracts on ephemeral loopback ports, alongside `DiscordCommandTests`, `FeishuExtendedTests`, `QQOfficialExtendedTests`, `BotUploadTests`, and `GatewayLifecycleTests`. To also run the real NoneBot adapters, create an isolated Python environment and set `REI_INTEROP_PYTHON` to its absolute interpreter path.

```sh
uv venv --python 3.13 .build/interop-env
uv pip install --python .build/interop-env/bin/python -r Tests/Interop/requirements.txt
REI_INTEROP_PYTHON="$PWD/.build/interop-env/bin/python" make test TEST_FILTER=BotAPIContractTests
REI_INTEROP_PYTHON="$PWD/.build/interop-env/bin/python" make test TEST_FILTER=nativeModeration
```

The tests start an in-memory Rei session and isolated adapter processes. `BotAPIContractTests` covers all three gateways, QQ signature verification, Feishu encrypted callbacks, Discord private interaction attachments, and Feishu threaded replies plus thread and chat history. The QQ suite runs 18 real-code checks against NoneBot QQ 1.7.4, and `nativeModeration` covers whole-group and member mutes, blacklists, batch removal, and join approval.

Verified SDK paths use the pinned adapters in `Tests/Interop/requirements.txt`. `nonebot-adapter-qq` 1.7.4 exposes the moderation calls directly. `nonebot-adapter-discord` 1.1.11 builds an `InteractionResponse` with `MessageFlag.EPHEMERAL`, `files`, and an `attachments` manifest; the command matcher's `send_response` and `send_deferred_response` helpers do not accept that flag and file manifest together. `nonebot-adapter-feishu` 3.1.0 reaches Feishu through the typed larkify namespace, `bot.rest.im.v1.message.async_reply(..., reply_in_thread=True)` and `async_list(container_id_type="thread" or "chat")`; its `reply_msg` and `get_msgs` convenience helpers do not expose `reply_in_thread` or the thread container type.

To regenerate the Feishu frame types with the matching SwiftProtobuf generator, install `protobuf` and `swift-protobuf` through Homebrew and run `protoc -I Configuration --swift_out=Sources/ReiBotAPI/Generated Configuration/Feishu.proto`.
