// SPDX-License-Identifier: AGPL-3.0-or-later
import {execFileSync} from 'node:child_process';
import {mkdtempSync, rmSync, writeFileSync} from 'node:fs';
import {createRequire} from 'node:module';
import {decide, sampleCount} from './sampling.mjs';
import {tmpdir} from 'node:os';

const require = createRequire(import.meta.url);
globalThis.fetch = async () => { throw Error('Network disabled'); };
const tf = require('@tensorflow/tfjs');
const wasm = require('@tensorflow/tfjs-backend-wasm');
wasm.setThreadsCount(1);
await tf.setBackend('wasm');
await tf.ready();
if (tf.getBackend() !== 'wasm') throw Error('WASM required');
const model = await (await import('nsfwjs')).load('MobileNetV2');
const size = model.options.size;
export const stride = size * size * 3;

const inputOptions = ['-v','error','-max_alloc','67108864','-threads','1',
  '-protocol_whitelist','file','-format_whitelist',
  'jpeg_pipe,png_pipe,webp_pipe,bmp_pipe,gif,apng,mov,matroska,webm,h264,avi,mpeg,mpegts',
  '-probesize','2097152','-analyzeduration','2000000'];

export function frames(path, video, fixedCount) {
  const options = {timeout: 1500, killSignal:'SIGKILL', maxBuffer:4096, stdio:['ignore','pipe','ignore']};
  const info = JSON.parse(execFileSync('ffprobe', [...inputOptions,'-select_streams','v:0',
    '-show_entries','stream=width,height,codec_name,duration:format=duration','-of','json',path], options));
  const stream = info.streams[0];
  const {width,height,codec_name:codec} = stream;
  if (!(width > 0 && height > 0 && width <= 8192 && height <= 8192 && width*height <= 16777216)) throw Error();
  const animated = video || ['gif','apng'].includes(codec) || !['png','mjpeg','bmp','webp'].includes(codec);
  const duration = Number(stream.duration ?? info.format.duration);
  if (animated && !(duration > 0 && duration <= 60)) throw Error();
  const count = animated ? (fixedCount ?? sampleCount(duration)) : 1;
  const filter = (animated ? 'fps='+count/duration+',' : '')+'scale='+size+':'+size;
  const rgb = execFileSync('ffmpeg',[...inputOptions,'-nostdin','-filter_threads','1','-i',path,
    '-map','0:v:0','-an','-sn','-dn','-vf',filter,'-frames:v',String(count),
    '-pix_fmt','rgb24','-threads','1','-f','rawvideo','pipe:1'],
    {...options,timeout:3000,maxBuffer:count*stride+1});
  if (rgb.length !== count*stride) throw Error();
  return rgb;
}

export async function classify(data, video, thresholds, {expired = () => false, fixedCount} = {}) {
  // The installed FFmpeg decoder can silently return just a still for animated WebP.
  if (data.toString('ascii',8,12)==='WEBP' && data.includes('ANIM')) return null;
  const dir = mkdtempSync(tmpdir()+'/scan-');
  let rgb;
  try {
    writeFileSync(dir+'/input',data,{mode:0o600});
    rgb = frames(dir+'/input',video,fixedCount);
  } finally { rmSync(dir,{recursive:true,force:true}); }
  const count = rgb.length / stride;
  const probabilities = [];
  async function score(index) {
    if (expired()) throw Error('Expired');
    if (probabilities[index] !== undefined) return probabilities[index];
    const i = index * stride;
    const tensor = tf.tensor3d(new Uint8Array(rgb.buffer,rgb.byteOffset+i,stride),[size,size,3],'int32');
    try {
      const results = await model.classify(tensor,5);
      const scores = new Map(results.map(x=>[x.className,x.probability]));
      if (scores.size !== 5 || !['Porn','Hentai','Sexy','Drawing','Neutral'].every(k=>scores.get(k)>=0 && scores.get(k)<=1)) throw Error();
      probabilities[index] = scores.get('Porn') + scores.get('Hentai');
      return probabilities[index];
    } finally { tensor.dispose(); }
  }
  const results = [];
  for (const threshold of thresholds) {
    if (fixedCount) {
      // Full sweep for benchmark comparisons only.
      let hits = 0;
      for (let i = 0; i < count; i++) if (await score(i) >= threshold) hits++;
      results.push(hits >= Math.min(2, count));
    } else {
      results.push(await decide(count, score, threshold));
    }
  }
  return results;
}
