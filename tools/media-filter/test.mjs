import assert from 'node:assert/strict';
import {execFileSync, spawn} from 'node:child_process';
import {connect} from 'node:net';
import {existsSync} from 'node:fs';
import {setTimeout as wait} from 'node:timers/promises';

process.env.MEDIA_SOCKET = '/run/media/check.sock';
const server = spawn(process.execPath,['service.mjs'],{stdio:'inherit'});
const readyBy = Date.now()+15000;
while (!existsSync(process.env.MEDIA_SOCKET)) {
  assert.ok(server.exitCode === null && Date.now()<readyBy, 'service startup');
  await wait(10);
}
function scan(data,kind=1) {
  return new Promise((resolve,reject)=>{
    const client=connect(process.env.MEDIA_SOCKET);
    client.setTimeout(6500,()=>client.destroy(Error('timeout')));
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

const expected = process.env.MEDIA_THRESHOLD==='0.00000001'?'sensitive':'clear';
const started = performance.now();
const results = await Promise.allSettled(Array.from({length:12},()=>scan(video,2)));
const completed = results.filter(r=>r.value===expected).length;
console.log('concurrent',completed,'of',results.length,'in',Math.round(performance.now()-started),'ms');
assert.ok(completed>0);
for (const result of results) {
  if (result.status === 'fulfilled') assert.ok([expected,'','unknown'].includes(result.value));
}
await wait(150);
assert.equal(await scan(png),expected);
server.kill('SIGTERM');
await new Promise(resolve=>server.once('exit',resolve));

// A white 250 ms marker on black. Measure sampling, independent of model scores.
const {frames} = await import('./classifier.mjs');
const {writeFileSync, unlinkSync} = await import('node:fs');
for (const format of ['gif','mp4']) {
  const hits = [];
  for (let start=0; start<36; start+=3) {
    const data = execFileSync('ffmpeg',['-v','error','-f','lavfi','-i','color=black:s=128x128:r=12:d=3',
      '-vf', "drawbox=color=white:t=fill:enable='between(n,"+start+","+(start+2)+")'",
      '-threads','1',...(format === 'mp4' ? ['-c:v','libx264','-movflags','frag_keyframe+empty_moov'] : []),
      '-f',format,'pipe:1']);
    const path = '/tmp/clip';
    writeFileSync(path,data);
    const rgb = frames(path,format==='mp4');
    unlinkSync(path);
    hits.push([0,1,2].filter(i => rgb[i*rgb.length/3] > 128).length);
  }
  console.log(format,'frames per marker',hits.join(','));
  assert.equal(hits.reduce((a,b)=>a+b),3);
  assert.equal(Math.max(...hits),1);
}
