import asyncio
import sys
from datetime import timedelta

import nonebot
from nonebot.adapters.qq import Adapter, Bot
from nonebot.adapters.qq.config import BotInfo
from nonebot.adapters.qq.models.qq import SetMemberMuteState


def main():
    origin = sys.argv[1]
    nonebot.init(
        driver="~none+~aiohttp",
        log_level="ERROR",
        qq_api_base=origin,
        qq_auth_base=origin + "/app/getAppAccessToken",
    )
    adapter = Adapter(nonebot.get_driver())
    bot = Bot(adapter, "bot", BotInfo(id="app", secret="secret"))

    async def check():
        await bot.patch_guild_mute(guild_id="studio", mute_seconds=60)
        settings = await bot.get_group_mute_setting(group_id="studio")
        assert settings.global_rule.mode == "always", settings
        await bot.patch_guild_mute(guild_id="studio", mute_seconds=0)
        settings = await bot.get_group_mute_setting(group_id="studio")
        assert settings.global_rule.mode == "none", settings

        await bot.set_group_members_mute(
            group_id="studio",
            members=[
                SetMemberMuteState(
                    op="add",
                    member_openid="member",
                    mute_expire_at=timedelta(seconds=60),
                )
            ],
        )
        settings = await bot.get_group_mute_setting(group_id="studio")
        assert [member.member_openid for member in settings.members] == ["member"], settings
        await bot.set_group_members_mute(
            group_id="studio",
            members=[SetMemberMuteState(op="del", member_openid="member")],
        )
        settings = await bot.get_group_mute_setting(group_id="studio")
        assert settings.members == [], settings

        assert await bot.patch_guild_mute_multi_member(
            guild_id="studio", user_ids=["1001"], mute_seconds=30
        ) == [1001]
        assert await bot.patch_guild_mute_multi_member(
            guild_id="studio", user_ids=["1001"], mute_seconds=0
        ) == [1001]

        await bot.post_group_member_blacklist(
            group_openid="studio", op="add", member_openids=["member"]
        )
        page = await bot.get_group_member_blacklist(group_openid="studio")
        assert [user.member_openid for user in page.users] == ["member"], page

        removed = await bot.batch_remove_group_members(
            group_openid="studio",
            member_openids=["1001"],
            add_to_member_blacklist=True,
        )
        assert removed.add_to_member_blacklist_fail_openids == [], removed

        requests = await bot.get_group_join_request_list(group_id="studio")
        assert [request.member_openid for request in requests.list] == ["pending"], requests
        await bot.approval_join_request(
            group_id="studio",
            member_openid="pending",
            op="approve",
            join_request_id=requests.list[0].join_request_id,
        )

    asyncio.run(asyncio.wait_for(check(), timeout=25))


if __name__ == "__main__":
    main()
