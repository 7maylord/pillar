import test from 'node:test';import assert from 'node:assert/strict';import {buildServer} from '../src/http/server.ts';
const escrow='0x0000000000000000000000000000000000000004';const config:any={manifest:{escrow,chainId:31337,metricVersion:'0x00'},confirmations:0};
const snapshot:any={chainId:31337,state:2,sourceBlock:9n,depth:[1n,2n,true,true],readiness:[0,1n,0n],operator:'0x0000000000000000000000000000000000000001',config:{target0NetInput:1n,target1NetInput:2n},settlement:[{grossEarned:3n},true],claims:{buyer:0n}};
test('read API serializes bigint values and rejects unknown mandates',async()=>{const reader:any={snapshot:async()=>snapshot,client:{getBlockNumber:async()=>10n}};const intervals=[{startTime:'1',endTime:'2',qualified:true}];const indexer:any={lastIndexed:9n,timeline:()=>[],qualificationIntervals:()=>intervals};const keeper:any={status:'idle'};
  const app=buildServer(config,reader,indexer,keeper);let r=await app.inject({method:'GET',url:'/health'});assert.equal(r.statusCode,200);assert.equal(r.json().indexerLag,'1');
  r=await app.inject({method:'GET',url:`/mandates/${escrow}/settlement`});assert.equal(r.json().settlement[0].grossEarned,'3');
  r=await app.inject({method:'GET',url:`/mandates/${escrow}/depth`});assert.equal(r.json().provisional,true);snapshot.state=4;r=await app.inject({method:'GET',url:`/mandates/${escrow}/depth`});assert.equal(r.json().provisional,false);
  r=await app.inject({method:'GET',url:`/mandates/${escrow}/timeline`});assert.deepEqual(r.json().qualificationIntervals,intervals);
  r=await app.inject({method:'GET',url:`/mandates/${escrow}/management`});assert.equal(r.json().status,'healthy');
  r=await app.inject({method:'GET',url:'/mandates/0x0000000000000000000000000000000000000005'});assert.equal(r.statusCode,404);await app.close();});

test('curator leaderboard aggregates on-chain records by manager',async()=>{
  const managerA='0x00000000000000000000000000000000000000a1',managerB='0x00000000000000000000000000000000000000b2';
  const records=[{epoch:1,blockNumber:10,manager:managerA,policyVersion:1,qualifiedSeconds:3000,repairs:2,managerPayment:'95000000',platformFee:'5000000',reason:4},
    {epoch:2,blockNumber:20,manager:managerA,policyVersion:2,qualifiedSeconds:1000,repairs:1,managerPayment:'100',platformFee:'10',reason:5},
    {epoch:3,blockNumber:30,manager:managerB,policyVersion:1,qualifiedSeconds:8000,repairs:0,managerPayment:'0',platformFee:'0',reason:4}];
  const indexer:any={lastIndexed:30n,curatorRecords:()=>records};const reader:any={client:{}};const keeper:any={status:'idle'};
  const app=buildServer(config,reader,indexer,keeper);const r=await app.inject({method:'GET',url:'/curators'});
  assert.equal(r.statusCode,200);const body=r.json();
  assert.equal(body.records.length,3);assert.equal(body.leaders[0].manager,managerB);
  assert.equal(body.leaders.find((x:any)=>x.manager===managerA).epochs,2);
  assert.equal(body.leaders.find((x:any)=>x.manager===managerA).qualifiedSeconds,4000);
  assert.equal(body.leaders.find((x:any)=>x.manager===managerA).managerPayment,'95000100');
  await app.close();});
