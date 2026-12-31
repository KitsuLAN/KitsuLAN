// SPDX-License-Identifier: AGPL-3.0-or-later
import assert from 'node:assert/strict';
import {registerHooks} from 'node:module';
import test from 'node:test';

// Keep the production frame and shell stores. Substitute only WebView and IPC boundaries.
const mocks = new Map([
	['@app/kitsulan/shell/ShellShortcuts', 'export const nativeShell = true;'],
	['@tauri-apps/api/core', 'export class Channel {} export const invoke = (...args) => globalThis.ipc(...args);'],
	['@app/kitsulan/shell/FrameLink', `
		export const frameBinding = {nativeReleases: true};
		const listeners = new Set();
		export const onShellMessage = listener => {
			listeners.add(listener);
			globalThis.receive = message => {for (const handle of [...listeners]) handle(message);};
			return () => {
				listeners.delete(listener);
				if (!listeners.size) globalThis.receive = null;
			};
		};
		export const postToShell = message => globalThis.post(message);
	`],
]);
const hooks = registerHooks({
	resolve(specifier, context, next) {
		if (!mocks.has(specifier)) return next(specifier, context);
		return {url: 'data:text/javascript,' + encodeURIComponent(mocks.get(specifier)), shortCircuit: true};
	},
});
const {default: shell, ShellReleases} = await import('../src/kitsulan/shell/ShellReleases.ts');
globalThis.window = new EventTarget();
globalThis.localStorage = {getItem: () => null, setItem: () => {}};
const {default: downloads} = await import('../src/kitsulan/downloads/ReleaseDownloads.ts');
hooks.deregister();

test('native transfer requires opt-in and only its owner receives progress or can cancel', async () => {
	const file = {hash: '1'.repeat(64), size: 12, name: 'mod', base: 'https://files.test', ru: true};
	const calls = [];
	let finish;
	globalThis.ipc = (cmd, args) => {
		calls.push({cmd, args});
		return cmd === 'download_release' ? new Promise((resolve) => {finish = resolve;}) : Promise.resolve();
	};
	globalThis.post = (message) => shell.receive('a', message, (slot, reply) => {
		assert.equal(slot, 'a');
		globalThis.receive(reply);
	}, true);
	assert.equal(downloads.mode, 'standard');
	assert.equal(await downloads.start(file), 'failed');
	shell.receive('b', {...file, type: 'download-release', id: 'hidden'}, (_, reply) => assert.equal(reply.result, 'failed'), false);
	assert.equal(calls.length, 0);
	downloads.select('auto');
	const result = downloads.start(file);
	const {id, input, progress} = calls[0].args;
	assert.deepEqual(input, {...file, update: true});
	assert.equal(await downloads.start(file), 'busy');
	progress.onmessage(7);
	assert.equal(downloads.active.done, 7);
	shell.receive('b', {type: 'cancel-release', id}, assert.fail, true);
	assert.equal(calls.length, 1);
	downloads.cancel();
	assert.deepEqual(calls[1], {cmd: 'cancel_release', args: {id, keepPartial: false}});
	finish(['cancelled', undefined]);
	assert.equal(await result, 'cancelled');
	assert.equal(downloads.active, null);
	assert.equal(globalThis.receive, null);
	const interrupted = downloads.start(file);
	window.dispatchEvent(new Event('pagehide'));
	assert.deepEqual(calls[3], {cmd: 'cancel_release', args: {id: calls[2].args.id, keepPartial: true}});
	finish(['cancelled', undefined]);
	assert.equal(await interrupted, 'cancelled');
});

test('completion releases the slot before a follow-up download starts', async () => {
	const file = {hash: '2'.repeat(64), size: 12, name: 'mod', base: 'https://files.test', ru: true};
	const history = {release: 'pilot', path: 'a/mod', manifests: ['3'.repeat(64)]};
	globalThis.post = (message) => shell.receive('a', message, (_, reply) => globalThis.receive(reply), true);
	globalThis.ipc = async (_, {progress, input, history: supplied}) => {
		assert.deepEqual(supplied, input.update ? history : undefined);
		assert.equal('history' in input, false);
		progress.onmessage(file.size);
		return [input.update ? 'patch' : 'full', {phase:'verify',sources:[],charged:input.update?3:null}];
	};
	for (const mode of ['auto', 'full', 'auto']) {
		downloads.select(mode);
		assert.equal(await downloads.start({...file, history}), mode === 'auto' ? 'patch' : 'full');
		assert.equal(downloads.active, null);
	}
});

test('chain candidates are unique recent manifests of the same visible release only', async () => {
	const {rememberRelease, releaseOf, previousManifests} = await import('../src/kitsulan/releases/ReleaseMessages.ts');
	const add = (seq, byte, changes = {}, guild = 'g', channel = 'c') => {
		rememberRelease(String(seq), guild, channel, {
			name: 'mods', namespace: 'public:g', seq, manifest: new Uint8Array(32).fill(byte),
			withdrawn: false, ...changes,
		});
	};
	for (let i = 1; i <= 8; ++i) add(i, i);
	add(9, 8);
	add(10, 10, {withdrawn: true});
	add(11, 11, {name: 'other'});
	add(12, 12, {namespace: 'public:other'});
	add(13, 13, {}, 'other');
	add(14, 14, {}, 'g', 'other');
	add(15, 16);
	add(16, 16);
	add(17, 17);
	assert.deepEqual(previousManifests(releaseOf('16')), [8, 7, 6, 5, 4, 3].map((n) => ('0' + n).repeat(32)));
	assert.deepEqual(previousManifests(releaseOf('10')), []);
});

test('source details stay local, stale events and account switches cannot repopulate the panel', async () => {
    const file={type:'download-release',id:'transfer',hash:'1'.repeat(64),size:4096,base:'https://files.test',name:'test.pak',update:true,ru:true};
    const details={phase:'lan',sources:[{kind:'lan',label:'peer.local',bps:20,bytes:1024,failed:false}],charged:null};
    const calls=[], posted=[];
    globalThis.ipc=(cmd,args)=>new Promise(resolve=>{calls.push({cmd,args,resolve});if(cmd==='cancel_release')resolve();});
    const start=()=>shell.receive('a',file,(_,message)=>posted.push(message),true,'account1');
    start();
    const first=calls[0];
    first.args.progress.onmessage(1024);
    first.args.details.onmessage(details);
    assert.deepEqual(shell.snapshot()[0].details,details);
    assert.deepEqual(posted,[{type:'release-running',id:file.id,running:true},{type:'release-progress',id:file.id,done:1024}]);
    first.resolve(['patch',{phase:'verify',sources:[],charged:33}]);
    await Promise.resolve();
    assert.equal(shell.snapshot()[0].details.charged,33);
    assert.equal(shell.snapshot()[0].done,file.size);
    assert.deepEqual(posted.at(-1),{type:'release-result',id:file.id,result:'patch'});
    start();
    first.args.progress.onmessage(2048);
    first.args.details.onmessage(details);
    assert.equal(shell.snapshot()[0].done,0);
    assert.equal(shell.snapshot()[0].details.sources.length,0);
    shell.retain(new Map([['a','account2']]));
    assert.equal(shell.snapshot().length,0);
    assert.deepEqual(calls[2].args,{id:calls[1].args.id,keepPartial:true});
    calls[1].resolve(['full',details]);
    await Promise.resolve();
    assert.equal(shell.snapshot().length,0);
    assert.equal(posted.length,4);
});

test('pause releases the transfer slot, priorities are stable, and stale callbacks cannot affect a resume', async () => {
    const runs=[],controls=[],messages=[];
    const details={phase:'origin',sources:[],charged:null};
    globalThis.ipc=(cmd,args)=>{
        if(cmd==='cancel_release'){controls.push(args);return Promise.resolve();}
        return new Promise((resolve,reject)=>runs.push({args,resolve,reject}));
    };
    const add=(id,slot='a')=>shell.receive(slot,{type:'download-release',id,base:'https://files.test',hash:id.repeat(64),size:1024,name:id,ru:true,update:false},(_,m)=>messages.push(m),true);
    const get=name=>shell.snapshot().find(p=>p.name===name);
    const complete=async i=>{runs[i].resolve(['full',details]);await Promise.resolve()};
    shell.setVisible(new Set(['a','b']));
    add('1');add('2');add('3');add('4');add('5','b');
    shell.priority(get('3').id,1);
    shell.priority(get('4').id,1);
    shell.priority(get('1').id,-1);
    shell.pause(get('2').id);
    assert.equal(runs.length,1);
    runs[0].args.details.onmessage(details);
    runs[0].args.progress.onmessage(120);
    shell.pause(get('1').id);
    assert.equal(get('1').status,'pausing');
    assert.equal(controls[0].pause,true);
    runs[0].reject('paused');
    await Promise.resolve();
    assert.equal(get('1').status,'paused');
    assert.equal(runs[1].args.input.name,'3');
    shell.setVisible(new Set(['a']));
    shell.resume(get('1').id);
    shell.stop(get('2').id);
    assert.equal(controls.length,1);
    await complete(1);
    assert.equal(runs[2].args.input.name,'4');
    await complete(2);
    assert.equal(runs[3].args.id,runs[0].args.id);
    assert.equal(runs[3].args.resume,true);
    runs[0].args.progress.onmessage(500);
    assert.equal(get('1').done,120);
    await complete(3);
    assert.equal(runs.length,4);
    shell.setVisible(new Set(['b']));
    assert.equal(runs[4].args.input.name,'5');
    await complete(4);
    assert.equal(messages.filter(m=>m.type==='release-result').length,5);
    shell.retain(new Map());
});

test('cancelling a paused job removes its checkpoint without interrupting the next file', async () => {
    const runs=[],controls=[];
    globalThis.ipc=(cmd,args)=>{
        if(cmd==='cancel_release'){controls.push(args);return Promise.resolve();}
        return new Promise((resolve,reject)=>runs.push({args,resolve,reject}));
    };
    shell.setVisible(new Set(['a']));
    for(const id of ['a','b'])shell.receive('a',{type:'download-release',id,base:'https://files.test',name:id,hash:id.repeat(64),size:42,ru:false,update:false},()=>{},true);
    const first=runs[0];
    first.args.details.onmessage({phase:'lan',sources:[],charged:null});
    shell.pause(first.args.id);
    first.reject('paused');
    await Promise.resolve();
    shell.priority(first.args.id,1);
    shell.stop(first.args.id);
    assert.equal(shell.snapshot()[0].name,'b');
    await Promise.resolve();
    assert.deepEqual(controls[1],{id:first.args.id,keepPartial:false});
    assert.equal(runs.length,2);
    assert.equal(shell.snapshot().find(p=>p.name==='b').status,'running');
    runs[1].reject('cancelled');
    await Promise.resolve();
    shell.retain(new Map());
});

test('two files from one account keep separate promises across pause and resume', async () => {
    shell.setVisible(new Set(['a']));
    const runs=[];
    const details={phase:'origin',sources:[],charged:null};
    globalThis.ipc=(cmd,args)=>cmd==='cancel_release'?Promise.resolve():new Promise((resolve,reject)=>runs.push({args,resolve,reject}));
    globalThis.post=message=>shell.receive('a',message,(_,reply)=>globalThis.receive(reply),true);
    downloads.select('full');
    const file={hash:'a'.repeat(64),base:'https://files.test',size:1024,name:'a',ru:true};
    const first=downloads.start(file);
    const second=downloads.start({...file,hash:'b'.repeat(64),name:'b'});
    assert.equal(downloads.active.name,'a');
    assert.equal(runs.length,1);
    runs[0].args.details.onmessage(details);
    shell.pause(runs[0].args.id);
    runs[0].reject('paused');
    await Promise.resolve();
    assert.equal(downloads.active.name,'b');
    assert.equal(downloads.has(file.base,file.hash),true);
    shell.resume(runs[0].args.id);
    runs[1].resolve(['full',details]);
    assert.equal(await second,'full');
    assert.equal(downloads.active.name,'a');
    runs[2].args.progress.onmessage(512);
    assert.equal(downloads.active.done,512);
    runs[2].resolve(['full',details]);
    assert.equal(await first,'full');
    assert.equal(downloads.active,null);
    assert.equal(globalThis.receive,null);
    shell.retain(new Map());
});

test('a failed pause still dispatches cancellation requested while the pause was in flight', async () => {
    const controls=[];
    let active,failPause,finish;
    globalThis.ipc=(cmd,args)=>{
        if(cmd==='download_release'){
            active=args;
            return new Promise((_,reject)=>{finish=reject;});
        }
        controls.push(args);
        if(args.pause)return new Promise((_,reject)=>{failPause=reject;});
        return Promise.resolve();
    };
    shell.setVisible(new Set(['a']));
    shell.receive('a',{type:'download-release',id:'1',base:'https://files.test',name:'test',hash:'a'.repeat(64),size:42,ru:false,update:false},()=>{},true);
    active.details.onmessage({phase:'origin',sources:[],charged:null});
    shell.pause(active.id);
    shell.stop(active.id);
    failPause('failed');
    await Promise.resolve();
    assert.deepEqual(controls,[{id:active.id,pause:true},{id:active.id,keepPartial:false}]);
    finish('cancelled');
    await Promise.resolve();
    assert.equal(shell.snapshot()[0].result,'cancelled');
    shell.retain(new Map());
});

test('queue is bounded, same-priority tasks stay FIFO and invisible accounts cannot start dialogs', async () => {
    const runs=[],posted=[];
    globalThis.ipc=(cmd,args)=>{
        if(cmd==='cancel_release')return Promise.resolve();
        return new Promise((resolve,reject)=>runs.push({args,resolve,reject}));
    };
    shell.setVisible(new Set(['a']));
    for(let i=0;i<33;i++){
        const id=String(i);
        shell.receive('a',{type:'download-release',id,base:'https://files.test',name:id,hash:id.padStart(64,'0'),size:42,ru:false,update:false},(_,m)=>posted.push(m),true);
    }
    assert.equal(shell.snapshot().length,32);
    assert.deepEqual(posted.at(-1),{type:'release-result',id:'32',result:'busy'});
    shell.setVisible(new Set(['b']));
    runs[0].reject('cancelled');
    await Promise.resolve();
    assert.equal(runs.length,1);
    shell.setVisible(new Set(['a']));
    assert.equal(runs[1].args.input.name,'1');
    shell.retain(new Map());
    runs[1].reject('cancelled');
    await Promise.resolve();
    assert.equal(shell.snapshot().length,0);
    assert.equal(runs.length,2);
});

function persistentQueue() {
	const data = new Map();
	const queueKey = 'kitsulan.shell.release-queue.v1';
	const storage = {
		getItem: (key) => data.get(key || queueKey) ?? null,
		setItem: (key, value) => { data.set(key || queueKey, value); },
		removeItem: (key) => { data.delete(key || queueKey); },
	};
	const start = () => {
		const queue = new ShellReleases();
		queue.initialize(storage);
		return queue;
	};
	const add = (queue, id) => queue.receive('slot', {
		type: 'download-release', id: 'secret-id-' + id, hash: id.repeat(64), size: 8388608,
		base: 'https://files.test', name: id + '.pak', update: true, ru: true,
		history: {release: 'pack', path: 'maps/a.pak', manifests: ['f'.repeat(64)], token: 'secret-token'},
		dest: '/secret/path',
	}, () => {}, true, 'live');
	return {storage, start, add};
}

test('restart restores only confirmed owner, preserves FIFO, progress and priority without native permissions', async () => {
	const {storage, start, add} = persistentQueue();
	const runs = [];
	globalThis.ipc = (cmd, args) => {
		if (cmd === 'cancel_release') return Promise.resolve();
		return new Promise((resolve) => runs.push({args, resolve}));
	};
	const first = start();
	first.identify('slot', 'live', 'owner');
	for (const id of ['a','b','c']) add(first, id);
	first.priority(first.snapshot()[2].id, 1);
	runs[0].args.details.onmessage({phase: 'lan', sources: [{label: 'secret-peer'}], charged: null});
	runs[0].args.progress.onmessage(4194304);
	const saved = storage.getItem();
	assert.doesNotMatch(saved, /secret|sources|permission/);
	first.shutdown();
	assert.equal(storage.getItem(), saved);
	const second = start();
	second.retain(new Map([['slot', 'new']]), new Map([['slot', 'owner']]));
	second.setVisible(new Set(['slot']));
	assert.deepEqual(second.snapshot(), []);
	second.identify('slot', 'new', 'owner');
	second.identify('slot', 'new', 'owner');
	const [c, a, b] = second.snapshot();
	assert.deepEqual(second.snapshot().map(p => p.name), ['c.pak','a.pak','b.pak']);
	assert.ok(second.snapshot().every(p => p.status === 'paused' && p.restored));
	assert.equal(a.done, 4194304);
	assert.equal(c.priority, 1);
	assert.equal(runs.length, 1);
	second.stop(b.id);
	second.stop(c.id);
	second.resume(a.id);
	assert.equal(runs.length, 2);
	assert.notEqual(runs[1].args.id, runs[0].args.id);
	assert.equal(runs[1].args.resume, false);
	assert.deepEqual(runs[1].args.history.manifests, ['f'.repeat(64)]);
	runs[1].resolve(['full', {phase:'verify', sources:[], charged:null}]);
	await Promise.resolve();
	assert.equal(storage.getItem(), null);
});

test('bad storage, changed owner, logout and failed writes cannot start a download', () => {
	const {storage, start, add} = persistentQueue();
	globalThis.ipc = assert.fail;
	const first = start();
	first.setVisible(new Set());
	first.identify('slot', 'live', 'owner');
	add(first, 'a');
	const saved = storage.getItem();
	for (const value of ['{', '{}', '[null]', saved.replace('https://files.test', 'https://files.test?token=x')]) {
		storage.setItem('', value);
		const queue = start();
		queue.identify('slot', 'live', 'owner');
		assert.deepEqual(queue.snapshot(), []);
	}
	storage.setItem('', saved);
	const changed = start();
	changed.identify('slot', 'live', 'other');
	assert.deepEqual(changed.snapshot(), []);
	assert.equal(storage.getItem(), null);
	storage.setItem('', saved);
	start().retain(new Map(), new Map());
	assert.equal(storage.getItem(), null);
	storage.setItem = () => { throw new Error('quota'); };
	add(first, 'b');
	assert.equal(first.snapshot().length, 2);
});

test('a live account replacement cannot relabel a pending download before the next layout pass', () => {
	const {storage, start, add} = persistentQueue();
	const queue = start();
	queue.setVisible(new Set());
	queue.identify('slot', 'live', 'owner');
	add(queue, 'a');
	assert.ok(storage.getItem());
	queue.identify('slot', 'replacement', 'another-owner');
	assert.equal(storage.getItem(), null);
	assert.deepEqual(queue.snapshot(), []);
});

test('history survives restart, retries once, and never forwards saved paths or stale account actions', async () => {
	const {storage, start, add} = persistentQueue();
	const runs = [], cache = [];
	globalThis.ipc = (cmd, args) => {
		if (cmd === 'release_cache') {
			cache.push(args);
			return Promise.resolve(args.clear ? 0 : 2048);
		}
		return new Promise((resolve, reject) => runs.push({args, resolve, reject}));
	};
	const first = start();
	first.identify('slot', 'live', 'owner');
	add(first, 'a');
	runs[0].reject('integrity');
	await Promise.resolve();
	assert.doesNotMatch(storage.getItem('kitsulan.shell.release-history.v1'), /secret/);
	first.shutdown();
	const second = start();
	assert.deepEqual(second.history('slot'), []);
	second.identify('slot', 'live', 'owner');
	const [entry] = second.history('slot');
	assert.equal(entry.result, 'integrity');
	assert.equal(await second.cache(entry, false), 2048);
	assert.equal(await second.cache(entry, true), 0);
	assert.equal(cache[1].input.dest, undefined);
	assert.equal(second.retry(entry), true);
	assert.equal(second.retry(entry), false);
	await assert.rejects(second.cache(entry, true), (reason) => reason === 'busy');
	assert.equal(runs.length, 2);
	assert.equal(runs[1].args.resume, false);
	assert.notEqual(runs[1].args.id, runs[0].args.id);
	runs[1].resolve(['full', {phase:'verify', sources:[], charged:null}]);
	await Promise.resolve();
	assert.deepEqual(second.history('slot').map(e => e.result), ['full', 'integrity']);
	second.identify('slot', 'new', 'other');
	assert.deepEqual(second.history('slot'), []);
	assert.equal(second.retry(entry), false);
	await assert.rejects(second.cache(entry, true));
	assert.equal(cache.length, 2);
	assert.equal(storage.getItem('kitsulan.shell.release-history.v1'), null);
});

test('history is bounded, clearing it keeps the current queue and never removes cached bytes', async () => {
	const {storage, start, add} = persistentQueue();
	const queue = start();
	queue.identify('slot', 'live', 'owner');
	globalThis.ipc = (cmd) => {
		assert.equal(cmd, 'download_release');
		return Promise.reject('failed');
	};
	for (let i=0; i<32; i++) {
		add(queue, 'a');
		await Promise.resolve();
	}
	assert.equal(queue.history('slot').length, 30);
	queue.setVisible(new Set());
	add(queue, 'b');
	queue.clearHistory('slot');
	assert.equal(queue.history('slot').length, 0);
	assert.equal(queue.snapshot()[0].status, 'queued');
	assert.ok(storage.getItem());
	assert.equal(storage.getItem('kitsulan.shell.release-history.v1'), null);
});

const {allowed, defaults, validPolicy} = await import('../src/kitsulan/shell/DownloadPolicy.ts');

test('local windows use the starting weekday even across midnight and Sunday rollover', () => {
	const window = {...defaults, scheduled:true, days:64, start:'22:30', end:'06:00'};
	assert.equal(allowed(window,new Date(2026,0,4,22,29)),false);
	assert.equal(allowed(window,new Date(2026,0,4,22,30)),true);
	assert.equal(allowed(window,new Date(2026,0,5,5,59)),true);
	assert.equal(allowed(window,new Date(2026,0,5,6,0)),false);
	assert.equal(allowed(window,new Date(2026,0,5,23,0)),false);
	for (const bad of [{days:0},{start:'25:00'},{end:'22:30'},{originKiB:-1},{lanKiB:0.2},{cacheMiB:Infinity}])
		assert.equal(validPolicy({...window,...bad}),false);
});

test('schedule requeues only its own pauses and passes per-source byte rates on resume', async () => {
	let now = new Date(2026,0,5,7,59);
	const queue = new ShellReleases(() => now);
	const runs = [], controls = [], sweeps = [];
	globalThis.ipc = (cmd, args) => {
		if(cmd === 'release_cache_budget') {sweeps.push(args);return Promise.resolve(4096);}
		if(cmd === 'cancel_release') {controls.push(args);return Promise.resolve();}
		return new Promise((resolve,reject) => runs.push({args,resolve,reject}));
	};
	const {storage,add,start} = persistentQueue();
	queue.initialize(storage);
	queue.identify('slot','live','owner');
	const config = {...defaults,originKiB:128,lanKiB:2048,scheduled:true,start:'08:00',end:'09:00',cacheMiB:123,trim:true};
	assert.ok(queue.configure(config));
	await new Promise(resolve=>setImmediate(resolve));
	add(queue,'a');
	add(queue,'b');
	queue.pause(queue.snapshot()[1].id);
	assert.equal(runs.length,0);
	now = new Date(2026,0,5,8,0);
	queue.tick();
	assert.equal(runs.length,1);
	assert.deepEqual(runs[0].args.limits,{origin:131072,lan:2097152});
	runs[0].args.details.onmessage({phase:'origin',sources:[],charged:null});
	now = new Date(2026,0,5,9,0);
	queue.tick();
	assert.equal(controls[0].pause,true);
	runs[0].reject('paused');
	await Promise.resolve();
	assert.deepEqual(queue.snapshot().map(p=>p.status), ['queued','paused']);
	queue.checkCache();
	await new Promise(resolve=>setImmediate(resolve));
	assert.equal(sweeps.at(-1).protected.length,2);
	assert.equal(sweeps.at(-1).limit,123*1048576);
	assert.equal(sweeps.at(-1).trim,true);
	assert.equal(queue.cacheBytes,4096);
	now = new Date(2026,0,6,8,10);
	queue.tick();
	assert.equal(runs.length,2);
	assert.equal(runs[1].args.id,runs[0].args.id);
	assert.equal(runs[1].args.resume,true);
	assert.equal(queue.snapshot()[1].status,'paused');
	assert.deepEqual(start().policy,config);
});
