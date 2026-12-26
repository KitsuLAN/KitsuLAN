// SPDX-License-Identifier: AGPL-3.0-or-later
import {chmodSync, rmSync} from 'node:fs';
import {createServer} from 'node:net';
import {Worker} from 'node:worker_threads';

const socket = process.env.MEDIA_SOCKET ?? '/run/media/check.sock';
const limit = 16 * 1024 * 1024;
const threshold = Number(process.env.MEDIA_THRESHOLD ?? '0.85');
if (!(threshold > 0 && threshold <= 1)) throw Error('Invalid MEDIA_THRESHOLD');

// Keep socket I/O responsive while FFmpeg and the model use the single CPU.
// Charge incomplete uploads, queued bodies and the active job to one budget.
const worker = new Worker(new URL('./worker.mjs', import.meta.url), {workerData: {threshold}});
const pending = new Set();
let reserved = 0;
let active;
function release(job) {
  pending.delete(job);
  reserved -= job.size;
  job.size = 0;
  job.body = null;
}
function finish(job, reply) {
  release(job);
  if (!job.client.destroyed) job.client.end(reply, () => job.client.destroy());
}
function dispatch() {
  if (active) return;
  for (const job of pending) {
    pending.delete(job);
    if (job.client.destroyed || performance.now() >= job.deadline) {
      finish(job, 'unknown');
      continue;
    }
    active = job;
    const bytes = job.body.buffer;
    job.body = null;
    job.cancelled = new Int32Array(new SharedArrayBuffer(4));
    worker.postMessage({bytes, video: job.video, deadline: job.deadline, cancelled: job.cancelled}, [bytes]);
    break;
  }
}
worker.on('message', reply => {
  if (reply === 'ready') {
    rmSync(socket,{force:true});
    server.listen(socket,()=>chmodSync(socket,0o660));
    return;
  }
  finish(active, performance.now() < active.deadline ? reply : 'unknown');
  active = undefined;
  dispatch();
});
worker.once('exit', () => process.exit(1));

// One request per connection. Header = type (1 image, 2 video), unsigned length in network order.
const server = createServer(client => {
  const timeout = 6250;
  const job = {client, deadline: performance.now()+timeout, size: 0, body: Buffer.alloc(5)};
  let read = 0;
  client.on('error', () => client.destroy());
  const timer = setTimeout(() => client.destroy(), timeout);
  client.once('close', () => {
    clearTimeout(timer);
    if (job === active) Atomics.store(job.cancelled, 0, 1);
    else release(job);
  });
  client.on('data', chunk => {
    while (chunk.length) {
      if (!job.body || pending.has(job)) return client.destroy();
      const size = Math.min(job.body.length-read, chunk.length);
      chunk.copy(job.body, read, 0, size);
      chunk = chunk.subarray(size);
      read += size;
      if (read !== job.body.length) return;
      if (!job.size) {
        const length = job.body.readUInt32BE(1);
        if (![1,2].includes(job.body[0]) || !length || length > limit || reserved+length > 4*limit)
          return client.destroy();
        job.video = job.body[0] === 2;
        reserved += length;
        job.size = length;
        job.body = Buffer.alloc(length);
        read = 0;
      } else {
        if (chunk.length) return client.destroy();
        pending.add(job);
        dispatch();
      }
    }
  });
});
server.maxConnections = 16;
for (const signal of ['SIGINT','SIGTERM']) process.on(signal, () => server.close(() => process.exit(0)));
