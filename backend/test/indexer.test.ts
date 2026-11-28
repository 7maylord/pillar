import test from 'node:test';import assert from 'node:assert/strict';import {Indexer} from '../src/indexer/indexer.ts';
const h=(n:number,c='a')=>`0x${c.repeat(62)}${n.toString(16).padStart(2,'0')}`;
const manifest:any={deploymentBlock:'1',deployer:'0x0000000000000000000000000000000000000001',hook:'0x0000000000000000000000000000000000000002',vault:'0x0000000000000000000000000000000000000003',escrow:'0x0000000000000000000000000000000000000004'};
test('indexer rolls back a changed canonical hash and replays',async()=>{const hashes=new Map([[1,h(1)],[2,h(2)],[3,h(3)]]);const client:any={getBlockNumber:async()=>3n,getLogs:async()=>[],getBlock:async({blockNumber}:{blockNumber:bigint})=>({hash:hashes.get(Number(blockNumber))})};
  const indexer=new Indexer(client,manifest,':memory:');await indexer.sync();assert.equal((indexer.db.prepare('SELECT COUNT(*) n FROM blocks').get() as any).n,3);
  hashes.set(2,h(2,'b'));hashes.set(3,h(3,'b'));await indexer.sync();const rows=indexer.db.prepare('SELECT * FROM blocks ORDER BY number').all() as any[];
  assert.equal(rows[1].hash,h(2,'b'));assert.equal(rows[2].hash,h(3,'b'));assert.equal(indexer.timeline().length,0);indexer.close();});
test('indexer derives bounded qualification intervals from canonical events',()=>{const indexer=new Indexer({} as any,manifest,':memory:');const block=indexer.db.prepare('INSERT INTO blocks VALUES(?,?,?)'),log=indexer.db.prepare('INSERT INTO logs VALUES(?,?,?,?,?,?,?)');
  for(const [number,timestamp] of [[1,90],[2,100],[3,150],[4,170],[5,210]])block.run(number,h(number),timestamp);
  const add=(number:number,event:string,data:unknown)=>log.run(h(number,'b'),0,number,h(number),manifest.hook,event,JSON.stringify(data));
  add(1,'ServiceStateChanged',{effectiveTimestamp:'90',qualified:true});add(2,'Activated',{startTime:'100',endTime:'200'});add(3,'ServiceStateChanged',{effectiveTimestamp:'150',qualified:false});add(4,'ServiceStateChanged',{effectiveTimestamp:'170',qualified:true});add(5,'Finalized',{reason:4});
  assert.deepEqual(indexer.qualificationIntervals(),[{startTime:'100',endTime:'150',qualified:true},{startTime:'150',endTime:'170',qualified:false},{startTime:'170',endTime:'200',qualified:true}]);assert.equal(indexer.timeline()[0].blockTimestamp,90);indexer.close();});

test('mandate registry shows only canonical receipts emitted by the selected factory',()=>{
  const factory='0x0000000000000000000000000000000000000006';
  const indexer=new Indexer({} as any,manifest,':memory:',0,undefined,factory);
  indexer.db.prepare('INSERT INTO blocks VALUES(?,?,?)').run(1,h(1),100);
  const insert=indexer.db.prepare('INSERT INTO logs VALUES(?,?,?,?,?,?,?)');
  for(const [i,emitter,blockHash] of [[0,manifest.deployer,h(1)],[1,factory,h(1,'c')],[2,factory,h(1)]] as const){
    insert.run(h(1,'b'),i,1,blockHash,emitter,'MandateCreated',JSON.stringify({mandateId:'1',escrow:`escrow-${i}`}));
  }
  assert.deepEqual(indexer.factoryMandates().map(m=>m.escrow),['escrow-2']);
  indexer.close();
});
