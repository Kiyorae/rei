import json
import os
import socket
import sys
import time
from pathlib import Path

import nonebot
from nonebot.adapters import Bot, Event
from yarl import URL


def main():
    if len(sys.argv) >= 3 and sys.argv[1] == "check":
        run_check(sys.argv[2], *sys.argv[3:])
        return
    platform, exchange, mode = sys.argv[1:]
    rendezvous = Path(exchange)
    listener = None
    if mode == "callback":
        listener = socket.socket()
        listener.bind(("127.0.0.1", 0))
        listener.listen()
        (rendezvous / "port").write_text(str(listener.getsockname()[1]), encoding="ascii")
    for _ in range(200):
        if (rendezvous / "origin").is_file():
            break
        time.sleep(0.05)
    origin = (rendezvous / "origin").read_text(encoding="ascii")
    app_id = "10001"
    token = "local-interop-secret"
    configs = {
        "discord": {"discord_bots": [{"token": token, "intent": {"guild_messages": True, "message_content": True}}]},
        "qqOfficial": {
            "qq_api_base": origin,
            "qq_auth_base": origin + "/app/getAppAccessToken",
            "qq_bots": [{"id": app_id, "secret": token, "use_websocket": listener is None,
                         "intent": {"c2c_group_at_messages": True, "guild_messages": True, "direct_message": True}}],
        },
        "feishu": {"feishu_bots": [{"app_id": app_id, "app_secret": token, "verification_token": "local-verify", "api_base": origin, "protocol": "http" if listener else "ws", "encrypt_key": "local-encryption-key" if listener else None}]},
    }
    log_level = os.environ.get("REI_INTEROP_LOG_LEVEL", "WARNING")
    nonebot.init(driver="~fastapi+~aiohttp" if listener else "~none+~aiohttp", log_level=log_level, **configs[platform])
    if platform == "discord":
        from nonebot.adapters.discord import Adapter
    elif platform == "qqOfficial":
        from nonebot.adapters.qq import Adapter
    else:
        from nonebot.adapters.feishu import Adapter
    nonebot.get_driver().register_adapter(Adapter)
    if platform == "discord":
        nonebot.get_adapter(Adapter).base_url = URL(origin + "/api/v10")

    @nonebot.on_message().handle()
    async def echo(bot: Bot, event: Event):
        if "interop ping" in event.get_plaintext():
            await bot.send(event, "interop pong")

    if listener:
        import uvicorn

        uvicorn.Server(uvicorn.Config(nonebot.get_asgi(), log_level=log_level.lower())).run(sockets=[listener])
    else:
        nonebot.run()


def run_check(name, *arguments):
    import asyncio

    checks = {
        "discord-ephemeral": discord_ephemeral,
        "feishu-thread": feishu_thread,
    }
    asyncio.run(asyncio.wait_for(checks[name](*arguments), timeout=30))


async def discord_ephemeral(origin, event_payload):
    from nonebot.adapters.discord import Adapter, Bot
    from nonebot.adapters.discord.api import (
        AttachmentSend,
        File,
        InteractionCallbackMessage,
        InteractionCallbackType,
        InteractionResponse,
        MessageFlag,
    )
    from nonebot.adapters.discord.config import BotInfo
    from nonebot.adapters.discord.message import Message
    from nonebot.adapters.discord.payload import Dispatch

    nonebot.init(driver="~none+~aiohttp", log_level="ERROR")
    adapter = Adapter(nonebot.get_driver())
    adapter.base_url = URL(origin + "/api/v10")
    bot = Bot(adapter, "10001", BotInfo(token="local-interop-secret"))
    packet = json.loads(event_payload)
    event = adapter.payload_to_event(
        Dispatch(opcode=0, type=packet["t"], data=packet["d"], sequence=1)
    )
    content = b"discord ephemeral attachment"
    await bot.create_interaction_response(
        interaction_id=event.id,
        interaction_token=event.token,
        response=InteractionResponse(
            type=InteractionCallbackType.CHANNEL_MESSAGE_WITH_SOURCE,
            data=InteractionCallbackMessage(
                content="SDK private attachment",
                flags=MessageFlag.EPHEMERAL,
                files=[File(filename="interop.txt", content=content)],
                attachments=[AttachmentSend(id=0, filename="interop.txt")],
            ),
        ),
    )
    message = await bot.get_origin_interaction_response(
        application_id=event.application_id,
        interaction_token=event.token,
    )
    assert message.content == "SDK private attachment", message
    assert message.flags & MessageFlag.EPHEMERAL, message
    assert [attachment.filename for attachment in message.attachments] == [
        "interop.txt"
    ], message
    attachment = message.attachments[0]
    assert attachment.ephemeral is True, attachment
    fetched = await bot.fetch_attachments(
        Message.from_guild_message(message),
        allowed_hosts={"127.0.0.1"},
        require_https=False,
        max_bytes=1024,
    )
    attachments = [segment for segment in fetched if segment.type == "attachment"]
    assert len(attachments) == 1, fetched
    assert attachments[0].data["file"].content == content, fetched
    print(
        json.dumps(
            {
                "message_id": str(message.id),
                "filename": attachment.filename,
                "size": attachment.size,
                "ephemeral": bool(attachment.ephemeral),
            }
        ),
        flush=True,
    )


async def feishu_thread(origin, chat_id, root_id):
    from nonebot.adapters.feishu import Adapter, Bot
    from nonebot.adapters.feishu.config import BotConfig

    nonebot.init(driver="~none+~aiohttp", log_level="ERROR")
    adapter = Adapter(nonebot.get_driver())
    config = BotConfig(
        app_id="10001",
        app_secret="local-interop-secret",
        verification_token="local-verify",
        api_base=origin,
    )
    info = await adapter.get_bot_info(config)
    bot = Bot(adapter, config.app_id, bot_config=config, bot_info=info.bot)

    replies = []
    for text in ("SDK thread one", "SDK thread two"):
        response = await bot.rest.im.v1.message.async_reply(
            root_id,
            msg_type="text",
            content=json.dumps({"text": text}),
            reply_in_thread=True,
        )
        replies.append(response.parsed_data)
    thread_id = replies[0].thread_id
    assert thread_id, replies[0]
    assert all(reply.thread_id == thread_id for reply in replies), replies
    assert all(reply.root_id == root_id for reply in replies), replies

    thread_pages = []
    page_token = None
    while True:
        params = {
            "container_id_type": "thread",
            "container_id": thread_id,
            "page_size": 1,
            "sort_type": "ByCreateTimeAsc",
        }
        if page_token:
            params["page_token"] = page_token
        page = await bot.rest.im.v1.message.async_list(**params)
        assert len(page.parsed_data.items or []) == 1, page.parsed_data
        thread_pages.append(page.parsed_data)
        if not page.parsed_data.has_more:
            break
        page_token = page.parsed_data.page_token
        assert page_token, page.parsed_data
    thread_ids = [
        message.message_id
        for page in thread_pages
        for message in (page.items or [])
    ]
    assert thread_ids == [root_id] + [reply.message_id for reply in replies], thread_ids

    chat = await bot.rest.im.v1.message.async_list(
        container_id_type="chat",
        container_id=chat_id,
        page_size=50,
        sort_type="ByCreateTimeAsc",
    )
    chat_ids = [message.message_id for message in (chat.parsed_data.items or [])]
    assert root_id in chat_ids, chat_ids
    assert all(reply.message_id not in chat_ids for reply in replies), chat_ids
    print(
        json.dumps(
            {
                "thread_id": thread_id,
                "reply_ids": [reply.message_id for reply in replies],
                "thread_ids": thread_ids,
                "thread_pages": [len(page.items or []) for page in thread_pages],
                "chat_ids": chat_ids,
            }
        ),
        flush=True,
    )


if __name__ == "__main__":
    main()
