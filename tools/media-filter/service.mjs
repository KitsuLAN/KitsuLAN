// SPDX-License-Identifier: AGPL-3.0-or-later
import {execFileSync} from 'node:child_process';
import {chmodSync, mkdtempSync, rmSync, writeFileSync} from 'node:fs';
import {createRequire} from 'node:module';
import {createServer} from 'node:net';
import {tmpdir} from 'node:os';

const require = createRequire(import.meta.url);
const socket = process.env.MEDIA_SOCKET ?? '/run/media/check.sock';
const limit = 16 * 1024 * 1024;
const threshold = Number(process.env.MEDIA_THRESHOLD ?? '0.85');
if (!(threshold > 0 && threshold <= 1)) throw Error('Invalid MEDIA_THRESHOLD');
globalThis.fetch = async () => { throw Error('Network disabled'); };
const tf = require('@tensorflow/tfjs');
const wasm = require('@tensorflow/tfjs-backend-wasm');
wasm.setThreadsCount(1);
await tf.setBackend('wasm');
await tf.ready();
if (tf.getBackend() !== 'wasm') throw Error('WASM required');
const model = await (await import('nsfwjs')).load('MobileNetV2');
const size = model.options.size;
const stride = size * size * 3;

const inputOptions = ['-v','error','-max_alloc','67108864','-threads','1',
  '-protocol_whitelist','file','-format_whitelist',
  'jpeg_pipe,png_pipe,webp_pipe,bmp_pipe,gif,apng,mov,matroska,webm,h264,avi,mpeg,mpegts',
  '-probesize','2097152','-analyzeduration','2000000'];

function frames(path, video) {
  const options = {timeout: 1500, killSignal:'SIGKILL', maxBuffer:4096, stdio:['ignore','pipe','ignore']};
  const info = JSON.parse(execFileSync('ffprobe', [...inputOptions,'-select_streams','v:0',
    '-show_entries','stream=width,height,codec_name,duration:format=duration','-of','json',path], options));
  const stream = info.streams[0];
  const {width,height,codec_name:codec} = stream;
  if (!(width > 0 && height > 0 && width <= 8192 && height <= 8192 && width*height <= 16777216)) throw Error();
  const animated = video || ['gif','apng'].includes(codec) || !['png','mjpeg','bmp','webp'].includes(codec);
  const duration = Number(stream.duration ?? info.format.duration);
  if (animated && !(duration > 0 && duration <= 60)) throw Error();
  const count = animated ? 3 : 1;
  const filter = (animated ? 'fps='+3/duration+',' : '')+'scale='+size+':'+size;
  const rgb = execFileSync('ffmpeg',[...inputOptions,'-nostdin','-filter_threads','1','-i',path,
    '-map','0:v:0','-an','-sn','-dn','-vf',filter,'-frames:v',String(count),
    '-pix_fmt','rgb24','-threads','1','-f','rawvideo','pipe:1'],
    {...options,timeout:3000,maxBuffer:count*stride+1});
  if (rgb.length !== count*stride) throw Error();
  return rgb;
}

async function classify(data, video) {
  // The installed FFmpeg decoder can silently return just a still for animated WebP.
  if (data.toString('ascii',8,12)==='WEBP' && data.includes('ANIM')) return 'unknown';
  const dir = mkdtempSync(tmpdir()+'/scan-');
  let rgb;
  try {
    writeFileSync(dir+'/input',data,{mode:0o600});
    rgb = frames(dir+'/input',video);
  } finally { rmSync(dir,{recursive:true,force:true}); }
  let hits = 0;
  for (let i=0;i<rgb.length;i+=stride) {
    const tensor = tf.tensor3d(new Uint8Array(rgb.buffer,rgb.byteOffset+i,stride),[size,size,3],'int32');
    try {
      const results = await model.classify(tensor,5);
      const scores = new Map(results.map(x=>[x.className,x.probability]));
      if (scores.size !== 5 || !['Porn','Hentai','Sexy','Drawing','Neutral'].every(k=>scores.get(k)>=0 && scores.get(k)<=1)) throw Error();
      if (scores.get('Porn')+scores.get('Hentai') >= threshold) hits++;
    } finally { tensor.dispose(); }
  }
  return hits >= Math.min(2,rgb.length/stride) ? 'sensitive' : 'clear';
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
