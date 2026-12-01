import test from 'node:test';import assert from 'node:assert/strict';
import {encodeAbiParameters,encodeEventTopics,getAddress,pad,toHex,type Address,type Hex} from 'viem';
import {PillarFactoryAbi} from '../abi/index.ts';
import {LogIndex} from '../src/server/indexer.ts';
const addr=(n:number)=>`0x${n.toString(16).padStart(40,'0')}` as Address;
const hash=(n:number,c='a')=>`0x${c.repeat(62)}${n.toString(16).padStart(2,'0')}` as Hex;
const manifest:any={deploymentBlock:'1',hook:addr(2),vault:addr(3),escrow:addr(4)};
const factory=addr(6);
const created=(block:number,id:number,escrow:Address,emitter=factory,blockHash=hash(block),support=true)=>({
  address:emitter,blockNumber:BigInt(block),blockHash,transactionHash:hash(100+block,'b'),logIndex:0,removed:false,transactionIndex:0,
  topics:encodeEventTopics({abi:PillarFactoryAbi,eventName:'MandateCreated',args:{mandateId:BigInt(id),manager:addr(9)}}),
  data:encodeAbiParameters([{type:'address'},{type:'address'},{type:'address'},{type:'address'},{type:'address'},{type:'bytes32'},{type:'bytes32'},{type:'bytes32'}],
    [addr(10+id),addr(20+id),escrow,support?addr(30+id):addr(0),support?addr(40+id):addr(0),pad(toHex(1)),pad(toHex(2)),pad(toHex(3))])
});
const attached=(block:number,id:number)=>({address:factory,blockNumber:BigInt(block),blockHash:hash(block),transactionHash:hash(200+block,'c'),logIndex:0,removed:false,transactionIndex:0,
  topics:encodeEventTopics({abi:PillarFactoryAbi,eventName:'SupportAttached',args:{mandateId:BigInt(id)}}),
  data:encodeAbiParameters([{type:'address'},{type:'address'}],[addr(50+id),addr(60+id)])});
const fake=(head:bigint,logs:any[],limit=50_000n)=>{
  const calls:{from:bigint;to:bigint}[]=[];
  return {calls,head:(n:bigint)=>{head=n;},client:{
    getBlockNumber:async()=>head,
    getLogs:async({fromBlock,toBlock}:{fromBlock:bigint;toBlock:bigint})=>{calls.push({from:fromBlock,to:toBlock});if(toBlock-fromBlock+1n>limit)throw new Error('exceed maximum block range');
      return logs.filter(l=>l.blockNumber>=fromBlock&&l.blockNumber<=toBlock);},
    getBlock:async({blockNumber}:any)=>({hash:hash(Number(blockNumber)),timestamp:blockNumber*10n})
  } as any};
};

test('qualification intervals are derived only from Activated, state changes and Finalized',()=>{
  const index=new LogIndex({} as any,manifest);
  const event=(eventName:string,data:unknown,blockTimestamp=0)=>({eventName,data,blockTimestamp}) as any;
  assert.deepEqual(index.qualificationIntervals([
    event('ServiceStateChanged',{effectiveTimestamp:'90',qualified:true}),event('Activated',{startTime:'100',endTime:'200'}),
    event('ServiceStateChanged',{effectiveTimestamp:'150',qualified:false}),event('ServiceStateChanged',{effectiveTimestamp:'170',qualified:true})]),
    [{startTime:'100',endTime:'150',qualified:true},{startTime:'150',endTime:'170',qualified:false},{startTime:'170',endTime:null,qualified:true}]);
  assert.deepEqual(index.qualificationIntervals([event('Activated',{startTime:'100',endTime:'200'}),event('Finalized',{},500)]),
    [{startTime:'100',endTime:'200',qualified:true}],'a late Finalized closes the interval at the mandate end, not at settlement time');
});

test('mandate registry shows only logs emitted by the selected factory and merges attached support contracts',async()=>{
  const {client}=fake(100n,[created(5,1,addr(99)),created(6,2,addr(98),addr(77)),attached(7,1)]);
  const mandates=await new LogIndex(client,manifest,{factory}).factoryMandates();
  assert.deepEqual(mandates.map(m=>[m.id,m.escrow,m.registry,m.followerBook]),[[1,addr(99),getAddress(addr(51)),getAddress(addr(61))]]);
  assert.deepEqual(await new LogIndex(client,manifest).factoryMandates(),[],'without a factory there is nothing to list');
});

test('a range the RPC rejects is split until it fits, and only unseen blocks are scanned on the next read',async()=>{
  const rpc=fake(9_000n,[created(5,1,addr(99))],3_000n);
  const index=new LogIndex(rpc.client,manifest,{factory});
  assert.equal((await index.factoryMandates()).length,1);
  assert.ok(rpc.calls.some(c=>c.to-c.from+1n>3_000n)&&rpc.calls.some(c=>c.to-c.from+1n<=3_000n),'the oversized span was rejected, then retried smaller');
  const before=rpc.calls.length;rpc.head(9_050n);
  await index.factoryMandates();
  const fresh=rpc.calls.slice(before);
  assert.equal(fresh.length,1);assert.ok(fresh[0].from>8_900n,'the next scan resumes near the previous head, not at the start');
  assert.equal((await index.factoryMandates()).length,1,'a mandate in the overlap window is not duplicated');
});

test('confirmations keep the reader behind the chain head',async()=>{
  const rpc=fake(100n,[created(99,1,addr(99))]);
  const index=new LogIndex(rpc.client,manifest,{factory,confirmations:2});
  assert.deepEqual(await index.factoryMandates(),[],'block 99 is within 2 blocks of the head');
  assert.equal(index.lastIndexed,98n);
});

test('timeline rejects a log whose block hash no longer matches the chain',async()=>{
  const rpc=fake(100n,[{...created(5,1,addr(99),addr(4)),blockHash:hash(5,'c')}]);
  await assert.rejects(new LogIndex(rpc.client,manifest).timeline(),/block changed/);
});

test('history the RPC has pruned is reported, not fatal, and does not hide newer mandates',async()=>{
  const rpc=fake(120_000n,[created(110_000,1,addr(99))]);
  const get=rpc.client.getLogs;
  rpc.client.getLogs=async(args:any)=>{if(args.fromBlock<50_000n)throw Object.assign(new Error('RPC Request failed.'),{details:'pruned history unavailable'});return get(args);};
  const index=new LogIndex(rpc.client,manifest,{factory});
  assert.equal((await index.factoryMandates()).length,1);
  assert.equal(index.prunedThrough,50_000n,'the caller can see how far back history is missing');
});

test('a mandate whose support is not attached yet has no registry or follower book, rather than a zero address',async()=>{
  const {client}=fake(100n,[created(5,1,addr(99),factory,hash(5),false)]);
  const index=new LogIndex(client,manifest,{factory});
  const [m]=await index.factoryMandates();
  assert.equal(m.registry,undefined);assert.equal(m.followerBook,undefined);
  assert.deepEqual(await index.curatorRecords(),[],'no registry means nothing to read records from');
});

test('an RPC that caps eth_getLogs at a few blocks is learned once, then never asked for more',async()=>{
  const rpc=fake(300n,[created(5,1,addr(99)),created(250,2,addr(98))],10n);
  const index=new LogIndex(rpc.client,manifest,{factory});
  assert.deepEqual((await index.factoryMandates()).map(m=>m.id),[1,2]);
  rpc.calls.length=0;rpc.head(400n);
  await index.factoryMandates();
  assert.ok(rpc.calls.every(c=>c.to-c.from+1n<=10n),'later scans use the learned span, with no rejected attempts');
});

test('rate limiting is surfaced, not mistaken for a range limit',async()=>{
  const rpc=fake(100n,[]);let calls=0;
  rpc.client.getLogs=async()=>{calls++;throw Object.assign(new Error('Too Many Requests'),{status:429});};
  await assert.rejects(new LogIndex(rpc.client,manifest,{factory}).factoryMandates(),/Too Many/);
  assert.equal(calls,1,'no splitting storm on a 429');
});

test('only a message about an oversized range triggers splitting; other faults are surfaced after one call',async()=>{
  for(const message of ['internal error','execution timeout','request rate limit exceeded']){
    const rpc=fake(100n,[]);let calls=0;
    rpc.client.getLogs=async()=>{calls++;throw new Error(message);};
    await assert.rejects(new LogIndex(rpc.client,manifest,{factory}).factoryMandates());
    assert.equal(calls,1,message+' must not be split');
  }
});

test('an RPC that only serves one-block spans exhausts the per-scan budget instead of looping on',async()=>{
  const rpc=fake(40_000n,[]);let calls=0;
  rpc.client.getLogs=async({fromBlock,toBlock}:{fromBlock:bigint;toBlock:bigint})=>{calls++;if(toBlock>fromBlock)throw new Error('exceed maximum block range');return [];};
  await assert.rejects(new LogIndex(rpc.client,manifest,{factory}).factoryMandates(),/request budget/);
  assert.ok(calls<=600,'bounded by the per-scan budget, was '+calls);
});

test('a scan that would need thousands of jobs is refused up front',async()=>{
  const rpc=fake(10_000_000n,[],10n);
  const index=new LogIndex(rpc.client,manifest,{factory});
  (index as any).maxRange=10n;(index as any).learnedAt=Date.now();
  await assert.rejects(index.factoryMandates(),/too large/);
  assert.equal(rpc.calls.length,0,'nothing was requested');
});
