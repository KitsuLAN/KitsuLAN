// SPDX-License-Identifier: AGPL-3.0-or-later
import {parentPort, workerData} from 'node:worker_threads';
import {classify} from './classifier.mjs';

parentPort.on('message', async ({bytes, video, deadline, cancelled}) => {
  let result = 'unknown';
  try {
    const expired = () => performance.now() >= deadline || Atomics.load(cancelled, 0) !== 0;
    if (!expired()) {
      const decisions = await classify(Buffer.from(bytes), video, [workerData.threshold], {expired});
      if (decisions !== null) result = decisions[0] ? 'sensitive' : 'clear';
    }
  } catch { /* No file content or decoder output in logs. */ }
  parentPort.postMessage(result);
});
parentPort.postMessage('ready');
