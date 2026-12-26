// Р415. Только тестовый Endpoint на loopback.
const {Client, Events, GatewayIntentBits} = require('discord.js');
const [port, channel, peer] = process.argv.slice(2);
const client = new Client({
  rest: {api: 'http://127.0.0.1:' + port + '/api', retries: 0},
  intents: [GatewayIntentBits.Guilds, GatewayIntentBits.GuildMessages, GatewayIntentBits.DirectMessages, GatewayIntentBits.MessageContent],
});
const timeout = setTimeout(() => { console.error('timeout'); process.exit(1); }, 15000);
function fail(error) {
  console.error(error.name, error.code, error.status, error.stack?.split('\n').slice(1, 4));
  process.exit(1);
}
client.on(Events.Error, fail);
client.on(Events.ShardError, fail);
client.once(Events.ClientReady, async () => {
  try {
    console.log('READY');
    const target = client.channels.cache.get(channel);
    await target.send('js-live');
  } catch (error) { fail(error); }
});
client.on(Events.MessageCreate, async message => {
  if (message.channelId === channel && message.content === 'js-live' && message.author.id === client.user.id) {
    console.log('LIVE');
  }
});
client.once(Events.ShardResume, async () => {
  try {
    console.log('RESUMED');
    const dm = await client.users.createDM(peer);
    const sent = await dm.send('js-dm');
    const history = await dm.messages.fetch({limit: 5});
    if (history.get(sent.id)?.content !== 'js-dm') throw new Error('DM history');
    await sent.delete();
    console.log('DM_OK');
    clearTimeout(timeout);
    await client.destroy();
  } catch (error) { fail(error); }
});
client.login(process.env.KL_TEST_BOT_TOKEN).catch(fail);
