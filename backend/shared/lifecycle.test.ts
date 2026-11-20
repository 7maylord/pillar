import test from 'node:test';import assert from 'node:assert/strict';import {lifecycleTiming} from './lifecycle.ts';
test('lifecycle actions follow the contract timestamp boundaries',()=>{
  assert.deepEqual(lifecycleTiming(0,100n,0n,99n),{fundingOpen:true,activationOpen:false,canExpire:false,canTerminate:false,canFinalize:false});
  assert.equal(lifecycleTiming(0,100n,0n,100n).fundingOpen,false);
  assert.equal(lifecycleTiming(1,100n,0n,100n).activationOpen,true);
  assert.equal(lifecycleTiming(1,100n,0n,101n).canExpire,true);
  assert.equal(lifecycleTiming(2,0n,200n,199n).canTerminate,true);
  assert.equal(lifecycleTiming(2,0n,200n,200n).canFinalize,true);
});
