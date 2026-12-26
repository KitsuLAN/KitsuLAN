"""Loopback only, launched by BotAPITest."""
import asyncio
import io
import os
import sys

import discord
from discord.http import Route


async def check():
    Route.BASE = f"http://127.0.0.1:{int(sys.argv[1])}/api/v10"
    async with discord.Client(intents=discord.Intents.none()) as bot:
        await bot.login(os.environ["KL_TEST_BOT_TOKEN"])
        channel = bot.get_partial_messageable(int(sys.argv[2]))
        message = await channel.send(file=discord.File(io.BytesIO(b"first"), "a.png"))
        assert [f.filename for f in message.attachments] == ["a.png"]
        updated = await message.edit(attachments=[
            *message.attachments, discord.File(io.BytesIO(b"second"), "b.png")
        ])
        assert [f.filename for f in updated.attachments] == ["a.png", "b.png"]
        await updated.delete()


asyncio.run(check())
