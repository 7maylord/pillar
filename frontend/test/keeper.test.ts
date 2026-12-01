import test from 'node:test';import assert from 'node:assert/strict';
import {privateKeyToAccount} from 'viem/accounts';import {Keeper} from '../src/server/keeper.ts';
const key='0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80' as const,account=privateKeyToAccount(key);
const vault='0x0000000000000000000000000000000000000003';
const config:any={keeperEnabled:true,keeperPrivateKey:key,manifest:{vault},rpcUrl:'http://127.0.0.1:1'};
const neverPlans={snapshot:async()=>{throw new Error('must not plan');}} as any;

test('a disabled keeper does nothing',async()=>{
  const keeper=new Keeper({} as any,neverPlans,{...config,keeperEnabled:false});
  assert.equal(await keeper.cycle(),'disabled');assert.equal(keeper.status,'disabled');
});

test('an unconfirmed keeper transaction (pending nonce ahead of latest) blocks a second repair, with no stored state',async()=>{
  const client:any={getTransactionCount:async({blockTag}:any)=>blockTag==='pending'?5:4};
  const keeper=new Keeper(client,neverPlans,config);
  assert.equal(await keeper.cycle(),'pending');assert.equal(keeper.status,'pending');
});

test('once the transaction confirms the keeper plans again',async()=>{
  const client:any={getTransactionCount:async()=>5};
  const keeper=new Keeper(client,{snapshot:async()=>({readiness:[4,0n,0n],operator:account.address})} as any,config);
  assert.equal(await keeper.cycle(),'not-active');
});
