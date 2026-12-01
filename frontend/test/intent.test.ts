import test from 'node:test';
import assert from 'node:assert/strict';
import {hashTypedData,recoverTypedDataAddress,type Address} from 'viem';
import {privateKeyToAccount} from 'viem/accounts';
import {rebalanceIntentTypedData,type RebalancePlan} from '../src/server/strategy/intents.ts';

const account=privateKeyToAccount('0x000000000000000000000000000000000000000000000000000000000000000a');
const plan:RebalancePlan={nonce:0n,deadline:200n,expectedTick:0,maxTickDrift:60,
  targets:[{lower:-120,upper:120,liquidity:10n**18n}],maxAmount0:10n**20n,maxAmount1:10n**20n,minIdle0:0n,minIdle1:0n};

test('rebalance intent typed data is EIP-712 verifiable',async()=>{
  const typed=rebalanceIntentTypedData({chainId:31337,vault:'0x0000000000000000000000000000000000000001' as Address,version:1,plan});
  assert.equal(typed.domain.name,'PillarVault');
  assert.equal(typed.domain.version,'1');
  assert.equal(typed.primaryType,'RebalancePlan');
  assert.equal(typed.types.RebalancePlan.length,9);
  assert.equal(typed.types.Target.length,3);
  const digest=hashTypedData(typed);
  assert.equal(digest.length,66);
  const signature=await account.signTypedData(typed);
  assert.equal(await recoverTypedDataAddress({...typed,signature}),account.address);
});

test('typed data version follows the active policy version',()=>{
  const v1=rebalanceIntentTypedData({chainId:31337,vault:'0x0000000000000000000000000000000000000001' as Address,version:1,plan});
  const v2=rebalanceIntentTypedData({chainId:31337,vault:'0x0000000000000000000000000000000000000001' as Address,version:2,plan});
  assert.notEqual(hashTypedData(v1),hashTypedData(v2));
});
