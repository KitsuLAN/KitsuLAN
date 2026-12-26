import assert from 'node:assert/strict';
import {execFileSync} from 'node:child_process';
import {connect} from 'node:net';
import {existsSync} from 'node:fs';
import {setTimeout as wait} from 'node:timers/promises';

process.env.MEDIA_SOCKET = '/run/media/check.sock';
await import('./service.mjs');
while (!existsSync(process.env.MEDIA_SOCKET)) await wait(10);
function scan(data,kind=1) {
  return new Promise((resolve,reject)=>{
    const client=connect(process.env.MEDIA_SOCKET);
    client.setTimeout(8000,()=>client.destroy(Error('timeout')));
    client.on('error',reject);
    let response='';
    client.on('data',data=>response+=data);
    client.on('end',()=>resolve(response));
    const header=Buffer.alloc(5);
    header[0]=kind;
    header.writeUInt32BE(data.length,1);
    client.write(Buffer.concat([header,data]));
  });
}
function sample(...args) {
  return execFileSync('ffmpeg',['-v','error','-f','lavfi','-i','testsrc2=size=320x240:rate=12',
    '-threads','1',...args,'pipe:1'],{maxBuffer:4194304});
}
const jpeg=sample('-frames:v','1','-c:v','mjpeg','-f','image2pipe');
const png=sample('-frames:v','1','-c:v','png','-f','image2pipe');
const gif=sample('-t','3','-f','gif');
const video=sample('-t','3','-c:v','libx264','-movflags','frag_keyframe+empty_moov','-f','mp4');
for (const [file,kind] of [[png,1],[jpeg,1],[gif,1],[video,2],[Buffer.from('bad'),1],[png,1]]) {
  const result=await scan(file,kind);
  console.log(file.length,kind,result);
  assert.equal(result,file.length===3?'unknown':process.env.MEDIA_THRESHOLD==='0.00000001'?'sensitive':'clear');
}
process.kill(process.pid,'SIGTERM');
