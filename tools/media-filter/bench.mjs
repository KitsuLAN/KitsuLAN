// SPDX-License-Identifier: AGPL-3.0-or-later
// Measures synthetic media only. Run each model in a fresh container.
import assert from 'node:assert/strict';
import {execFileSync} from 'node:child_process';
import {tmpdir} from 'node:os';
import {readFileSync, mkdtempSync, writeFileSync, rmSync} from 'node:fs';
import {createRequire} from 'node:module';
import {performance} from 'node:perf_hooks';

const require = createRequire(import.meta.url);
const modelName = process.argv[2] ?? 'MobileNetV2';
const runs = Number(process.argv[3] ?? 30);
assert(['MobileNetV2', 'InceptionV3'].includes(modelName));
assert(Number.isInteger(runs) && runs >= 5 && runs <= 500);
const now = () => performance.now();
const round = x => Math.round(x * 10) / 10;
const mib = bytes => round(bytes / 1048576);
function stats(samples) {
  const sorted = [...samples].sort((a,b) => a-b);
  const at = p => round(sorted[Math.ceil(sorted.length * p) - 1]);
  return {p50: at(0.5), p95: at(0.95)};
}

function ffmpeg(args, input, maxBuffer = 8388608) {
  return execFileSync('ffmpeg', [
    '-v', 'error', '-nostdin', '-filter_threads', '1', '-threads', '1',
    ...args, '-threads', '1', 'pipe:1'
  ], {input, timeout: 10000, maxBuffer, stdio: ['pipe', 'pipe', 'pipe']});
}

const dir = mkdtempSync(tmpdir() + '/kitsulan-bench-');
process.on('exit', () => rmSync(dir, {recursive:true,force:true}));
const fixtures = [
  ['png', '1920x1080', 1, ['-frames:v','1','-c:v','png','-f','image2pipe']],
  ['gif', '480x270', 3, ['-t','3','-f','gif']],
  ['h264', '1280x720', 3, ['-t','3','-c:v','libx264','-preset','ultrafast','-f','h264']]
].map(([name,size,frames,options]) => ({
  name, size, frames,
  data: ffmpeg(['-f','lavfi','-i','testsrc2=size='+size+':rate=24', ...options])
}));

// Only embedded weights. Reject any attempt to fetch a remote model.
globalThis.fetch = async () => { throw Error('network disabled'); };
const start = now();
const tf = require('@tensorflow/tfjs');
const wasm = require('@tensorflow/tfjs-backend-wasm');
const nsfw = await import('nsfwjs');
wasm.setThreadsCount(1);
await tf.setBackend('wasm');
await tf.ready();
assert.equal(tf.getBackend(), 'wasm');
console.info = console.error;
const model = await nsfw.load(modelName);
const initMs = round(now() - start);
const n = model.options.size;
const bytes = n*n*3;

function decode({data, frames}) {
  assert(data.length > 0 && data.length <= 8388608 && [1,3].includes(frames));
  writeFileSync(dir + "/input",data);
  const select = frames === 1 ? '' : "select='eq(n,0)+eq(n,35)+eq(n,71)',";
  const rgb = ffmpeg([
    '-protocol_whitelist','file','-i',dir+'/input','-an','-sn','-dn',
    '-vf', select+'scale='+n+':'+n, '-fps_mode','passthrough',
    '-frames:v',String(frames),'-pix_fmt','rgb24','-f','rawvideo'
  ], undefined, frames*bytes+1);
  assert.equal(rgb.length, frames*bytes);
  return rgb;
}

async function infer(rgb) {
  for (let i=0; i<rgb.length; i+=bytes) {
    const tensor = tf.tensor3d(new Uint8Array(rgb.buffer,rgb.byteOffset+i,bytes), [n,n,3], 'int32');
    try {
      const results = await model.classify(tensor,5);
      assert.equal(results.length,5);
      assert(results.every(x => Number.isFinite(x.probability) && x.probability>=0 && x.probability<=1));
    } finally { tensor.dispose(); }
  }
}

const cases = [];
for (const fixture of fixtures) {
  await infer(decode(fixture));
  const baseline = tf.memory().numTensors;
  const decoding=[], inference=[], total=[];
  for (let i=0;i<runs;i++) {
    const t0 = now();
    const rgb = decode(fixture);
    const t1 = now();
    await infer(rgb);
    const t2 = now();
    decoding.push(t1-t0);
    inference.push(t2-t1);
    total.push(t2-t0);
  }
  assert.equal(tf.memory().numTensors,baseline);
  cases.push({format:fixture.name,size:fixture.size,frames:fixture.frames,
    decodeMs:stats(decoding),inferMs:stats(inference),totalMs:stats(total)});
}
// Invalid media and oversized input must not turn into a successful classification.
assert.throws(()=>decode({data:Buffer.from('bad data'),frames:1}));
assert.throws(()=>decode({data:Buffer.alloc(8388609),frames:1}));
await infer(decode(fixtures[0]));
model.dispose();

let containerPeakMiB = null;
try { containerPeakMiB = mib(Number(readFileSync('/sys/fs/cgroup/memory.peak','utf8'))); }
catch { /* not available outside cgroup v2 */ }
console.log(JSON.stringify({modelName,runs,node:process.version,platform:process.platform,
  arch:process.arch,ffmpeg:execFileSync('ffmpeg',['-version'],{encoding:'utf8'}).split(' ')[2],
  initMs,processPeakMiB:mib(process.resourceUsage().maxRSS*1024),containerPeakMiB,cases}));
