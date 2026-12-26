"""Р415. Адреса только временного тестового сервера на loopback."""
import asyncio
import os
import sys

import discord
from discord.gateway import DiscordWebSocket
from discord.http import Route
from yarl import URL

port, channel, peer = map(int, sys.argv[1:])
Route.BASE = f"http://127.0.0.1:{port}/api/v10"
DiscordWebSocket.DEFAULT_GATEWAY = URL(f"ws://127.0.0.1:{port}/api/v10/gateway/ws")
client = discord.Client(intents=discord.Intents(guilds=True, guild_messages=True, dm_messages=True, message_content=True))


@client.event
async def on_ready():
    print("READY", flush=True)
    await client.get_channel(channel).send("py-live")


@client.event
async def on_message(message):
    if message.channel.id == channel and message.content == "py-live" and message.author == client.user:
        print("LIVE", flush=True)


@client.event
async def on_resumed():
    print("RESUMED", flush=True)
    try:
        dm = await client.create_dm(discord.Object(id=peer))
        sent = await dm.send("py-dm")
        history = [message async for message in dm.history(limit=5)]
        assert any(m.id == sent.id and m.content == "py-dm" for m in history)
        await sent.delete()
        print("DM_OK", flush=True)
    finally:
        await client.close()


async def main():
    async with client:
        await asyncio.wait_for(client.start(os.environ["KL_TEST_BOT_TOKEN"], reconnect=False), 15)


asyncio.run(main())
