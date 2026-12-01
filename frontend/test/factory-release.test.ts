import assert from 'node:assert/strict';
import test from 'node:test';
import {keccak256,type Address,type Hex,type PublicClient} from 'viem';
import {verifyFactory} from '../src/server/chain/factory-release.ts';

test('release verification requires the chain, factory runtime, PoolManager and every component approval',async()=>{
  const address='0x0000000000000000000000000000000000000001';
  const poolManager='0x0000000000000000000000000000000000000002';
  const bytecodes={hook:'0x01',vault:'0x02',escrow:'0x03',registry:'0x04',follower:'0x05'} as const;
  const hashes=Object.values(bytecodes).map(code=>keccak256(code)) as [Hex,Hex,Hex,Hex,Hex];
  const release={bytecodes,hashes,runtimeHash:keccak256('0x60')};
  const state={chainId:1301,runtime:'0x60',poolManager:poolManager as Address,hashes:[...hashes]};
  const client={
    getChainId:async()=>state.chainId,
    getBytecode:async()=>state.runtime,
    readContract:async({functionName,args}:{functionName:string;args?:bigint[]})=>
      functionName==='poolManager'?state.poolManager:state.hashes[Number(args![0])]
  } as unknown as PublicClient;
  const verify=()=>verifyFactory(client,address,1301,poolManager,release);
  await verify();
  state.chainId=31337;
  await assert.rejects(verify,/configured chain/);
  state.chainId=1301;
  state.runtime='0x61';
  await assert.rejects(verify,/runtime/);
  state.runtime='0x60';
  state.poolManager=address;
  await assert.rejects(verify,/PoolManager/);
  state.poolManager=poolManager;
  for(let i=0;i<hashes.length;i++){
    state.hashes[i]=keccak256('0xff');
    await assert.rejects(verify,/component approvals/);
    state.hashes[i]=hashes[i];
  }
});
