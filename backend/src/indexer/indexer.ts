import {mkdirSync} from 'node:fs';import {dirname} from 'node:path';import {DatabaseSync} from 'node:sqlite';
import {parseEventLogs,type PublicClient,type Address,type Hex} from 'viem';
import {PillarHookAbi,PillarVaultAbi,ServiceEscrowAbi,PillarDeployerAbi,PillarFactoryAbi,CuratorRegistryAbi,FollowerBookAbi} from '../../abi/index.ts';
import {json,type Manifest} from '../../shared/types.ts';
const abi=[...PillarHookAbi,...PillarVaultAbi,...ServiceEscrowAbi,...PillarDeployerAbi,...PillarFactoryAbi,...CuratorRegistryAbi,...FollowerBookAbi];
export class Indexer{
  readonly db:DatabaseSync;lastIndexed=0n;
  constructor(readonly client:PublicClient,readonly manifest:Manifest,path:string,readonly confirmations=0,readonly startBlock?:bigint,readonly factory?:`0x${string}`,readonly skipToHead=false){
    if(path!==':memory:')mkdirSync(dirname(path),{recursive:true});this.db=new DatabaseSync(path);
    this.db.exec(`PRAGMA journal_mode=WAL; CREATE TABLE IF NOT EXISTS blocks(number INTEGER PRIMARY KEY,hash TEXT NOT NULL,timestamp INTEGER NOT NULL DEFAULT 0);
      CREATE TABLE IF NOT EXISTS logs(tx_hash TEXT NOT NULL,log_index INTEGER NOT NULL,block_number INTEGER NOT NULL,block_hash TEXT NOT NULL,address TEXT NOT NULL,event_name TEXT NOT NULL,data TEXT NOT NULL,PRIMARY KEY(tx_hash,log_index));
      CREATE TABLE IF NOT EXISTS curator_records(epoch INTEGER PRIMARY KEY,block_number INTEGER NOT NULL,manager TEXT NOT NULL,policy_version INTEGER NOT NULL,qualified_seconds INTEGER NOT NULL,repairs INTEGER NOT NULL,manager_payment TEXT NOT NULL,platform_fee TEXT NOT NULL,reason INTEGER NOT NULL);`);
    const columns=this.db.prepare('PRAGMA table_info(blocks)').all() as {name:string}[];if(!columns.some(c=>c.name==='timestamp'))this.db.exec('ALTER TABLE blocks ADD COLUMN timestamp INTEGER NOT NULL DEFAULT 0');
  }
  async sync(){
    const head=await this.client.getBlockNumber({cacheTime:0}),confirmed=head>BigInt(this.confirmations)?head-BigInt(this.confirmations):0n;
    const rows=this.db.prepare('SELECT number,hash FROM blocks ORDER BY number DESC').all() as {number:number;hash:string}[];
    for(const row of rows){const block=BigInt(row.number)>head?undefined:await this.client.getBlock({blockNumber:BigInt(row.number)});
      if(block?.hash===row.hash)break;this.rollback(BigInt(row.number));}
    const max=this.db.prepare('SELECT MAX(number) n FROM blocks').get() as {n:number|null};
    const from=this.skipToHead&&max.n!==null?confirmed
      :max.n===null?(this.startBlock??BigInt(this.manifest.deploymentBlock)):BigInt(max.n+1);
    for(let start=from;start<=confirmed;start+=500n){const end=start+499n<confirmed?start+499n:confirmed;
      const factoryLogs=this.factory?await this.client.getLogs({address:this.factory,fromBlock:start,toBlock:end}):[];
      const issued=parseEventLogs({abi:PillarFactoryAbi,eventName:'MandateCreated',logs:factoryLogs}).map(e=>e.args);
      const scope=[this.manifest,...this.factoryMandates(),...issued];
      const watched=new Set<Address>([this.manifest.deployer]);
      for(const m of scope)for(const address of [m.hook,m.vault,m.escrow,m.registry,m.followerBook])if(address)watched.add(address);
      // Public RPCs often cap eth_getLogs at 10 addresses per request.
      const watchedList=[...watched];
      const chunks:Address[][]=[];
      for(let i=0;i<watchedList.length;i+=10)chunks.push(watchedList.slice(i,i+10));
      const watchedLogs=(await Promise.all(chunks.map(address=>this.client.getLogs({address,fromBlock:start,toBlock:end})))).flat();
      const logs=[...factoryLogs,...watchedLogs];
      const blocks=new Map<bigint,{hash:Hex;timestamp:bigint}>();
      const blockNumbers:bigint[]=[];for(let n=start;n<=end;n++)blockNumbers.push(n);
      for(let i=0;i<blockNumbers.length;i+=20){
        const batch=await Promise.all(blockNumbers.slice(i,i+20).map(n=>this.client.getBlock({blockNumber:n})));
        batch.forEach((block,j)=>blocks.set(blockNumbers[i+j],block));
      }
      for(const log of logs)if(log.blockNumber===null||blocks.get(log.blockNumber)?.hash!==log.blockHash)throw new Error('Indexed block changed during sync');
      const parsed=parseEventLogs({abi,logs,strict:false});
      this.db.exec('BEGIN');
      try{
        const insert=this.db.prepare('INSERT OR REPLACE INTO logs VALUES(?,?,?,?,?,?,?)');
        for(const log of parsed)insert.run(log.transactionHash,log.logIndex,Number(log.blockNumber),log.blockHash,log.address,log.eventName,json(log.args));
        const insertBlock=this.db.prepare('INSERT OR REPLACE INTO blocks VALUES(?,?,?)');
        for(const [n,b] of blocks)insertBlock.run(Number(n),b.hash,Number(b.timestamp??0n));
        this.db.exec('COMMIT');
      }catch(error){this.db.exec('ROLLBACK');throw error;}
    }
    this.lastIndexed=confirmed;return confirmed;
  }
  rollback(from:bigint){this.db.exec('BEGIN');try{this.db.prepare('DELETE FROM logs WHERE block_number>=?').run(Number(from));this.db.prepare('DELETE FROM curator_records WHERE block_number>=?').run(Number(from));this.db.prepare('DELETE FROM blocks WHERE number>=?').run(Number(from));this.db.exec('COMMIT');}catch(e){this.db.exec('ROLLBACK');throw e;}}
  timeline(scope:Pick<Manifest,'hook'|'vault'|'escrow'|'registry'|'followerBook'>=this.manifest){
    const addresses=[scope.hook,scope.vault,scope.escrow,scope.registry,scope.followerBook].filter((a):a is Address=>Boolean(a)).map(a=>a.toLowerCase());
    return this.db.prepare('SELECT l.tx_hash transactionHash,l.log_index logIndex,l.block_number blockNumber,l.block_hash blockHash,b.timestamp blockTimestamp,l.address,l.event_name eventName,l.data FROM logs l JOIN blocks b ON b.number=l.block_number AND b.hash=l.block_hash WHERE lower(l.address) IN ('+addresses.map(()=>'?').join(',')+') ORDER BY l.block_number,l.log_index').all(...addresses).map((r:any)=>({...r,data:JSON.parse(r.data)}));}
  qualificationIntervals(events=this.timeline()){const intervals:{startTime:string;endTime:string|null;qualified:boolean}[]=[];let active=false,qualified=false,start=0n,end=0n;
    for(const event of events){const data=event.data as any;if(event.eventName==='ServiceStateChanged'){const next=Boolean(data.qualified);if(active&&next!==qualified){const at=BigInt(data.effectiveTimestamp);intervals.push({startTime:start.toString(),endTime:(at<end?at:end).toString(),qualified});start=at<end?at:end;}qualified=next;}
      else if(event.eventName==='Activated'){active=true;qualified=true;start=BigInt(data.startTime);end=BigInt(data.endTime);}
      else if(event.eventName==='Finalized'&&active){const at=BigInt(event.blockTimestamp),closed=at<end?at:end;intervals.push({startTime:start.toString(),endTime:closed.toString(),qualified});active=false;}}
    if(active)intervals.push({startTime:start.toString(),endTime:null,qualified});return intervals;}
  curatorRecords(){
    const registries=[this.manifest.registry,...this.factoryMandates().map(m=>m.registry)].filter(Boolean).map(a=>a.toLowerCase());
    if(!registries.length)return [];
    const rows=this.db.prepare("SELECT l.block_number AS blockNumber,l.data FROM logs l JOIN blocks b ON b.number=l.block_number AND b.hash=l.block_hash WHERE l.event_name='Recorded' AND lower(l.address) IN ("+registries.map(()=>'?').join(',')+") ORDER BY l.block_number,l.log_index").all(...registries);
    return rows.map(r=>{const a=JSON.parse(String(r.data));return {...a,manager:String(a.manager).toLowerCase(),epoch:Number(a.epoch),qualifiedSeconds:Number(a.qualifiedSeconds),repairs:Number(a.repairs),blockNumber:Number(r.blockNumber)};});
  }
  factoryMandates(){
    if(!this.factory)return [];
    const rows=this.db.prepare(`SELECT l.block_number AS blockNumber,l.block_hash AS blockHash,l.data FROM logs l
      JOIN blocks b ON b.number=l.block_number AND b.hash=l.block_hash
      WHERE l.event_name='MandateCreated' AND lower(l.address)=? ORDER BY l.block_number,l.log_index`)
      .all(this.factory.toLowerCase()) as {blockNumber:number;blockHash:string;data:string}[];
    const support=this.db.prepare(`SELECT l.data FROM logs l JOIN blocks b ON b.number=l.block_number AND b.hash=l.block_hash
      WHERE l.event_name='SupportAttached' AND lower(l.address)=? ORDER BY l.block_number,l.log_index`)
      .all(this.factory.toLowerCase()) as {data:string}[];
    const attached=new Map<number,{registry:string;followerBook:string}>();
    for(const row of support){const a=JSON.parse(row.data);attached.set(Number(a.mandateId),{registry:a.registry,followerBook:a.followerBook});}
    return rows.map(row=>{
      const {mandateId,manager,hook,vault,escrow,registry,followerBook,poolId}=JSON.parse(row.data);
      const addon=attached.get(Number(mandateId))??{registry,followerBook};
      return {id:Number(mandateId),blockHash:row.blockHash,blockNumber:row.blockNumber,manager,hook,vault,escrow,
        registry:addon.registry||registry,followerBook:addon.followerBook||followerBook,poolId};
    });
  }
  close(){this.db.close();}
}
