import { test } from 'node:test';
import assert from 'node:assert/strict';
import { moderateText, MASK } from './moderation.js';

test('moderation: block, mask, pass', () => {
  assert.deepEqual(moderateText('Please send 200 pcs by Friday'), { action: 'pass', text: 'Please send 200 pcs by Friday' });
  assert.equal(moderateText('you BASTARD, pay now').action, 'block');
  assert.equal(moderateText('zzblockprobe').action, 'block');
  assert.deepEqual(moderateText('Stupid delay again, zzmaskprobe'), { action: 'mask', text: `${MASK} delay again, ${MASK}` });
});
