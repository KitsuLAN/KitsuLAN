// Р414. Запускается только для временного бота из BotAPITest на loopback.
const {REST, version} = require('@discordjs/rest');
const assert = require('node:assert/strict');

async function run() {
  const [port, guild, channel, bot, thread] = process.argv.slice(2);
  const api = 'http://127.0.0.1:' + port + '/api';
  const client = new REST({api, retries: 0}).setToken(process.env.KL_TEST_BOT_TOKEN);
  const me = await client.get('/users/@me');
  assert.equal(me.id, bot);
  assert.equal(me.bot, true);
  const channels = await client.get('/guilds/' + guild + '/channels');
  assert.deepEqual(channels.map(c => c.id), [channel]);
  const path = '/channels/' + channel;
  assert.equal((await client.get(path)).guild_id, guild);
  const active = await client.get('/guilds/' + guild + '/threads/active');
  assert.deepEqual(active.threads.map(t => t.id), [thread]);
  const topic = '/channels/' + thread;
  assert.equal((await client.get(topic)).parent_id, channel);
  const reply = await client.post(topic + '/messages', {body: {content: 'reply'}});
  assert.equal(reply.channel_id, thread);
  await client.delete(topic + '/messages/' + reply.id);
  const media = await client.post(topic + '/messages', {
    body: {attachments: [{id: '0', title: null, waveform: null, duration_secs: null, description: null}]}, files: [{name: 'a.png', data: Buffer.from('file')}]
  });
  assert.equal(media.attachments[0].filename, 'a.png');
  const replaced = await client.patch(topic + '/messages/' + media.id, {
    body: {attachments: [{id: '0'}]}, files: [{name: 'b.png', data: Buffer.from('other')}]
  });
  assert.deepEqual(replaced.attachments.map(a => a.filename), ['b.png']);
  await client.delete(topic + '/messages/' + media.id);
  const messages = path + '/messages';
  const sent = await client.post(messages, {body: {content: 'CI ready'}});
  assert.equal(sent.author.id, bot);
  assert.equal(typeof sent.id, 'string');
  const one = messages + '/' + sent.id;
  assert.equal((await client.get(one)).content, 'CI ready');
  const edited = await client.patch(one, {body: {content: 'CI complete'}});
  assert.equal(edited.content, 'CI complete');
  const recent = await client.get(messages, {query: new URLSearchParams({limit: '1'})});
  assert.equal(recent[0].id, sent.id);
  await client.delete(one);
  await assert.rejects(client.get(one), e => e.status === 404);
  console.log('@discordjs/rest ' + version + ' OK');
}

run().catch(error => {
  console.error(error.name, error.status, error.code);
  process.exitCode = 1;
});
