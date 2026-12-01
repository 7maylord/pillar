import test from 'node:test';import assert from 'node:assert/strict';import {ChainReader} from '../src/server/chain/reader.ts';
const buyer='0x0000000000000000000000000000000000000011',managerRecipient='0x0000000000000000000000000000000000000022',platformRecipient='0x0000000000000000000000000000000000000033';
test('chain reader resolves claims from immutable recipients at the pinned block',async()=>{const claimReads:string[]=[];const terms={buyer,manager:'0x0000000000000000000000000000000000000044',managerRecipient,platformRecipient};
  const client:any={getBlockNumber:async()=>9n,getBlock:async()=>({hash:'0x01',timestamp:100n}),readContract:async({functionName,args,blockNumber}:any)=>{assert.equal(blockNumber,9n);if(functionName==='getTerms')return terms;if(functionName==='claimable'){claimReads.push(args[0]);return ({[buyer]:1n,[managerRecipient]:2n,[platformRecipient]:3n} as any)[args[0]];}return ({state:4,funded:true,previewSettlement:[{},false],operator:terms.manager,lastRebalanceAt:0n,policyHash:'0x02'} as any)[functionName]??0n;}};
  const asset={address:'0x0000000000000000000000000000000000000055',symbol:'T',decimals:18},manifest:any={chainId:31337,escrow:'0x0000000000000000000000000000000000000066',hook:'0x0000000000000000000000000000000000000077',vault:'0x0000000000000000000000000000000000000088',lens:'0x0000000000000000000000000000000000000099',poolManager:'0x00000000000000000000000000000000000000aa',poolId:'0x03',token0:asset,token1:asset,paymentToken:asset,compiler:'test',sourceCommit:'test',termsHash:'0x04',policyHash:'0x02'};
  const snapshot=await new ChainReader(client,manifest).snapshot();assert.deepEqual(claimReads,[buyer,managerRecipient,platformRecipient]);assert.deepEqual(snapshot.claims,{buyer:1n,manager:2n,platform:3n});
});

test('chain reader reads follower book state through its generated ABI',async()=>{
  const follower='0x0000000000000000000000000000000000000f00';
  const terms={buyer,manager:'0x0000000000000000000000000000000000000044',managerRecipient,platformRecipient};
  const reads:string[]=[];
  const client:any={getBlockNumber:async()=>9n,getBlock:async()=>({hash:'0x01',timestamp:100n}),readContract:async({functionName,address}:any)=>{
    if(address===follower){reads.push(functionName);return ({totalShares:10n,idle0:4n,idle1:6n,pendingYield:2n,capacity:100n} as any)[functionName];}
    if(functionName==='getTerms')return terms;
    return ({state:4,funded:true,previewSettlement:[{},false],operator:terms.manager,lastRebalanceAt:0n,policyHash:'0x02'} as any)[functionName]??0n;
  }};
  const asset={address:'0x0000000000000000000000000000000000000055',symbol:'T',decimals:18},manifest:any={chainId:31337,escrow:'0x66',hook:'0x77',vault:'0x88',lens:'0x99',poolManager:'0xaa',poolId:'0x03',token0:asset,token1:asset,paymentToken:asset,compiler:'test',sourceCommit:'test',termsHash:'0x04',policyHash:'0x02',followerBook:follower};
  const snapshot=await new ChainReader(client,manifest).snapshot();
  assert.deepEqual(reads,['totalShares','idle0','idle1','pendingYield','capacity']);
  assert.deepEqual(snapshot.follower,{shares:10n,idle0:4n,idle1:6n,pendingYield:2n,capacity:100n});
});
