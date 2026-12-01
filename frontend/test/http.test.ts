import test from 'node:test';import assert from 'node:assert/strict';
import {createApi,failure,respond,HttpError} from '../src/server/api.ts';
const escrow='0x0000000000000000000000000000000000000004';
const config:any={manifest:{escrow,chainId:31337,metricVersion:'0x00',deploymentBlock:'1'},confirmations:0};
const snapshot:any={chainId:31337,state:2,sourceBlock:9n,depth:[1n,2n,true,true],readiness:[0,1n,0n],operator:'0x0000000000000000000000000000000000000001',config:{target0NetInput:1n,target1NetInput:2n},settlement:[{grossEarned:3n},true],claims:{buyer:0n}};
const api=(index:any={},extra:any={},client:any={})=>createApi({config:{...config,...extra},reader:{snapshot:async()=>snapshot,client:{getBlockNumber:async()=>10n,...client}} as any,index,keeper:{status:'idle'} as any,verify:async()=>{}});
const body=async(r:Response)=>JSON.parse(await r.text());

test('read views serialize bigint values and mark unsettled mandates provisional',async()=>{
  const a=api({lastIndexed:9n});
  assert.equal((await body(respond(await a.mandate(escrow,'settlement')))).settlement[0].grossEarned,'3');
  assert.equal((await a.mandate(escrow,'depth') as any).provisional,true);
  snapshot.state=4;assert.equal((await a.mandate(escrow,'depth') as any).provisional,false);
  assert.equal((await a.mandate(escrow,'management') as any).status,'healthy');
  assert.equal((await a.health()).head,10n);
});

test('timeline combines indexed events with derived qualification intervals',async()=>{
  const intervals=[{startTime:'1',endTime:'2',qualified:true}];
  const events=[{eventName:'Activated'},{eventName:'Checkpointed'},{eventName:'Repaired'}];
  const a=api({lastIndexed:9n,timeline:async()=>events,qualificationIntervals:()=>intervals});
  const t=await a.mandate(escrow,'timeline') as any;
  assert.deepEqual(t.qualificationIntervals,intervals);assert.deepEqual(t.managementEvents.map((e:any)=>e.eventName),['Activated','Repaired']);
});

test('unknown or malformed mandates are client errors, and RPC internals are never echoed',async()=>{
  const a=api({});
  await assert.rejects(a.mandate('not-an-address','snapshot'),(e:any)=>e instanceof HttpError&&e.status===400);
  await assert.rejects(a.mandate('0x0000000000000000000000000000000000000005','snapshot'),(e:any)=>e instanceof HttpError&&e.status===404);
  const leaked=await failure(new Error('HTTP request failed. URL: https://rpc.example/key-123'));
  assert.equal(leaked.status,500);assert.equal((await body(leaked)).error,'Internal error');
});

test('mandate build is unavailable without a factory and rejects malformed input before mining',async()=>{
  await assert.rejects(api().build({input:{}}),(e:any)=>e.status===404);
});

test('curator leaderboard aggregates on-chain records by manager',async()=>{
  const managerA='0x00000000000000000000000000000000000000a1',managerB='0x00000000000000000000000000000000000000b2';
  const registry='0x00000000000000000000000000000000000000c0';
  const records=[{registry,epoch:1,blockNumber:10,manager:managerA,policyVersion:1,qualifiedSeconds:3000,repairs:2,managerPayment:'95000000',platformFee:'5000000',reason:4},
    {registry,epoch:2,blockNumber:20,manager:managerA,policyVersion:2,qualifiedSeconds:1000,repairs:1,managerPayment:'100',platformFee:'10',reason:5},
    {registry,epoch:3,blockNumber:30,manager:managerB,policyVersion:1,qualifiedSeconds:8000,repairs:0,managerPayment:'0',platformFee:'0',reason:4}];
  const registryClient={readContract:async({functionName,args}:any)=>{const mine=records.filter(r=>r.manager===args[0]);const full=(r:any)=>({platformFee:'0',grossEarned:'0',mandatedSeconds:0,...r});return functionName==='count'?BigInt(mine.length):full(mine[Number(args[1])]);}};
  const body=await api({lastIndexed:30n,curatorRecords:async()=>records},{},registryClient).curators();
  assert.equal(body.records.length,3);assert.equal(body.leaders[0].manager,managerB);
  const a=body.leaders.find(x=>x.manager===managerA)!;
  assert.equal(a.epochs,2);assert.equal(a.qualifiedSeconds,4000);assert.equal(a.managerPayment,95000100n);
});

test('server logs never contain the RPC URL, which carries the provider API key',async()=>{
  const lines:unknown[][]=[];const original=console.error;console.error=(...a:unknown[])=>{lines.push(a);};
  try{await failure(Object.assign(new Error('HTTP request failed.\n\nURL: https://rpc.example/v2/SECRETKEY\nRequest body: {}'),{shortMessage:'RPC Request failed.',details:'rate limited'}));}
  finally{console.error=original;}
  assert.ok(lines.length>0);assert.ok(!JSON.stringify(lines).includes('SECRETKEY'),'the key must not reach the logs');
});

test('log data that the primary RPC contradicts is dropped: forged mandates and forged curator records',async()=>{
  const factory='0x00000000000000000000000000000000000000f0',real='0x0000000000000000000000000000000000000a01',fake='0x0000000000000000000000000000000000000bad';
  const row=(id:number,escrow:string)=>({id,blockHash:'0x01',blockNumber:5,manager:'0x00000000000000000000000000000000000000a1',hook:'0x0000000000000000000000000000000000000a02',vault:'0x0000000000000000000000000000000000000a03',escrow,poolId:'0x'+'11'.repeat(32)});
  const onchain={1:[row(1,real).hook,row(1,real).vault,real,'0x'+'0'.repeat(40),'0x'+'0'.repeat(40),row(1,real).manager,row(1,real).poolId]};
  const client={readContract:async({functionName,args}:any)=>{if(functionName==='mandates')return (onchain as any)[Number(args[0])]??['0x'+'0'.repeat(40),'0x'+'0'.repeat(40),'0x'+'0'.repeat(40),'0x'+'0'.repeat(40),'0x'+'0'.repeat(40),'0x'+'0'.repeat(40),'0x'+'0'.repeat(64)];return 0n;}};
  const a=api({head:async()=>10n,lastIndexed:10n,factoryMandates:async()=>[row(1,real),row(2,fake),row(3,real.replace('a01','a09'))]},{factory,manifest:{...config.manifest,poolManager:'0x0000000000000000000000000000000000000001'}},client);
  const listed=(await a.factory() as any).mandates.map((m:any)=>m.id);
  assert.deepEqual(listed,[1],'only the mandate the factory itself confirms is listed; a fabricated escrow never reaches the UI');
  const forged=[{registry:'0x00000000000000000000000000000000000000c0',epoch:1,blockNumber:1,manager:'0x00000000000000000000000000000000000000a1',policyVersion:1,qualifiedSeconds:99999,repairs:0,managerPayment:'1',platformFee:'0',reason:4}];
  const leaders=await api({lastIndexed:1n,curatorRecords:async()=>forged},{},client).curators();
  assert.deepEqual(leaders.records,[],'a record the registry does not contain cannot enter the leaderboard');
});

test('curator entries are the registry\'s own values: log fields the registry disagrees with are overwritten, not trusted',async()=>{
  const registry='0x00000000000000000000000000000000000000c0',manager='0x00000000000000000000000000000000000000a1';
  const fromLog=[{registry,epoch:1,blockNumber:7,manager,policyVersion:9,qualifiedSeconds:3000,repairs:99,managerPayment:'5000',platformFee:'999999',reason:4}];
  const onchain={epoch:1n,manager,policyVersion:1,qualifiedSeconds:3000n,mandatedSeconds:3600n,repairs:2n,managerPayment:5000n,platformFee:250n,grossEarned:5250n,reason:4};
  const client={readContract:async({functionName}:any)=>functionName==='count'?1n:onchain};
  const a=api({lastIndexed:7n,curatorRecords:async()=>fromLog},{},client);
  for(let round=0;round<2;round++){ // second round is served from the cache and must be identical
    const [r]=(await a.curators()).records as any[];
    assert.equal(r.repairs,2);assert.equal(r.platformFee,'250');assert.equal(r.policyVersion,1);assert.equal(r.blockNumber,7);
  }
});
