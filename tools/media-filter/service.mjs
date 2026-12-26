// SPDX-License-Identifier: AGPL-3.0-or-later
import {chmodSync, rmSync} from 'node:fs';
import {createServer} from 'node:net';
import {mediaScore} from './classifier.mjs';

const socket = process.env.MEDIA_SOCKET ?? '/run/media/check.sock';
const limit = 16 * 1024 * 1024;
const threshold = Number(process.env.MEDIA_THRESHOLD ?? '0.85');
if (!(threshold > 0 && threshold <= 1)) throw Error('Invalid MEDIA_THRESHOLD');

async function classify(data, video) {
  const score = await mediaScore(data, video);
  return score === null ? 'unknown' : score >= threshold ? 'sensitive' : 'clear';
}

// One request per connection. Header = type (1 image, 2 video), unsigned length in network order.
const server = createServer(client=>{
  let read=0, expected=5, buffer=Buffer.alloc(5), kind=0;
  client.on('error',()=>client.destroy());
  const timer=setTimeout(()=>client.destroy(),8000);
  client.once('close',()=>clearTimeout(timer));
  client.on('data',async chunk=>{
    while(chunk.length){
      const size=Math.min(expected-read,chunk.length);
      chunk.copy(buffer,read,0,size);
      chunk=chunk.subarray(size);
      read+=size;
      if(read!==expected) return;
      if(!kind){
        kind=buffer[0];
        expected=buffer.readUInt32BE(1);
        if(![1,2].includes(kind)||expected===0||expected>limit) return client.destroy();
        buffer=Buffer.alloc(expected);
        read=0;
      }else{
        client.pause();
        if(chunk.length) return client.destroy();
        try { client.end(await classify(buffer,kind===2),()=>client.destroy()); }
        catch { client.end('unknown',()=>client.destroy()); }
        return;
      }
    }
  });
});
server.maxConnections=3;
rmSync(socket,{force:true});
server.listen(socket,()=>chmodSync(socket,0o660));
for(const signal of ['SIGINT','SIGTERM']) process.on(signal,()=>server.close());
