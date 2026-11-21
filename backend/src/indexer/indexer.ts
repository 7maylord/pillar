import {mkdirSync} from 'node:fs';import {dirname} from 'node:path';import {DatabaseSync} from 'node:sqlite';
import {parseEventLogs,type PublicClient,type Address,type Hex} from 'viem';
import {PillarHookAbi,PillarVaultAbi,ServiceEscrowAbi,PillarDeployerAbi,PillarFactoryAbi,CuratorRegistryAbi} from '../../abi/index.ts';
import {json,type Manifest} from '../../shared/types.ts';
const abi=[...PillarHookAbi,...PillarVaultAbi,...ServiceEscrowAbi,...PillarDeployerAbi,...PillarFactoryAbi,...CuratorRegistryAbi];
export class Indexer{
  readonly db:DatabaseSync;lastIndexed=0n;
  constructor(readonly client:PublicClient,readonly manifest:Manifest,path:string,readonly confirmations=0,readonly startBlock?:bigint,readonly factory?:`0x${string}`){
    if(path!==':memory:')mkdirSync(dirname(path),{recursive:true});this.db=new DatabaseSync(path);
    this.db.exec(`PRAGMA journal_mode=WAL; CREATE TABLE IF NOT EXISTS blocks(number INTEGER PRIMARY KEY,hash TEXT NOT NULL,timestamp INTEGER NOT NULL DEFAULT 0);
      CREATE TABLE IF NOT EXISTS logs(tx_hash TEXT NOT NULL,log_index INTEGER NOT NULL,block_number INTEGER NOT NULL,block_hash TEXT NOT NULL,address TEXT NOT NULL,event_name TEXT NOT NULL,data TEXT NOT NULL,PRIMARY KEY(tx_hash,log_index));
      CREATE TABLE IF NOT EXISTS curator_records(epoch INTEGER PRIMARY KEY,block_number INTEGER NOT NULL,manager TEXT NOT NULL,policy_version INTEGER NOT NULL,qualified_seconds INTEGER NOT NULL,repairs INTEGER NOT NULL,manager_payment TEXT NOT NULL,platform_fee TEXT NOT NULL,reason INTEGER NOT NULL);
      CREATE TABLE IF NOT EXISTS factory_mandates(id INTEGER PRIMARY KEY,block_number INTEGER NOT NULL,manager TEXT NOT NULL,hook TEXT NOT NULL,vault TEXT NOT NULL,escrow TEXT NOT NULL,registry TEXT NOT NULL,follower_book TEXT NOT NULL,pool_id TEXT NOT NULL);`);
    const columns=this.db.prepare('PRAGMA table_info(blocks)').all() as {name:string}[];if(!columns.some(c=>c.name==='timestamp'))this.db.exec('ALTER TABLE blocks ADD COLUMN timestamp INTEGER NOT NULL DEFAULT 0');
  }
  async sync(){
    const head=await this.client.getBlockNumber({cacheTime:0}),confirmed=head>BigInt(this.confirmations)?head-BigInt(this.confirmations):0n;
    const rows=this.db.prepare('SELECT number,hash FROM blocks ORDER BY number DESC').all() as {number:number;hash:string}[];
    for(const row of rows){const block=await this.client.getBlock({blockNumber:BigInt(row.number)}).catch(()=>undefined);
      if(block?.hash===row.hash)break;this.rollback(BigInt(row.number));}
    const max=this.db.prepare('SELECT MAX(number) n FROM blocks').get() as {n:number|null};
    const from=max.n===null?(this.startBlock??BigInt(this.manifest.deploymentBlock)):BigInt(max.n+1);
    for(let start=from;start<=confirmed;start+=500n){const end=start+499n<confirmed?start+499n:confirmed;
      const watched=[this.manifest.deployer,this.manifest.hook,this.manifest.vault,this.manifest.escrow,...(this.manifest.registry?[this.manifest.registry]:[]),...(this.factory?[this.factory]:[])];
      const logs=await this.client.getLogs({address:watched,fromBlock:start,toBlock:end});
      const parsed=parseEventLogs({abi,logs,strict:false});const insert=this.db.prepare('INSERT OR REPLACE INTO logs VALUES(?,?,?,?,?,?,?)');
      const insertRecord=this.db.prepare('INSERT OR REPLACE INTO curator_records VALUES(?,?,?,?,?,?,?,?,?)');
      const insertMandate=this.db.prepare('INSERT OR REPLACE INTO factory_mandates VALUES(?,?,?,?,?,?,?,?,?)');
      for(const log of parsed){
        insert.run(log.transactionHash,log.logIndex,Number(log.blockNumber),log.blockHash,log.address,log.eventName,json(log.args));
        if(log.eventName==='Recorded'){
          const a=log.args as any;
          insertRecord.run(Number(a.epoch),Number(log.blockNumber),String(a.manager).toLowerCase(),Number(a.policyVersion),
            Number(a.qualifiedSeconds),Number(a.repairs),String(a.managerPayment),String(a.platformFee),Number(a.reason));
        }
        if(log.eventName==='MandateCreated'){
          const a=log.args as any;
          insertMandate.run(Number(a.mandateId),Number(log.blockNumber),String(a.manager).toLowerCase(),
            String(a.hook).toLowerCase(),String(a.vault).toLowerCase(),String(a.escrow).toLowerCase(),
            String(a.registry).toLowerCase(),String(a.followerBook).toLowerCase(),String(a.poolId).toLowerCase());
        }
      }
      for(let n=start;n<=end;n++){const b=await this.client.getBlock({blockNumber:n});this.db.prepare('INSERT OR REPLACE INTO blocks VALUES(?,?,?)').run(Number(n),b.hash,Number(b.timestamp??0n));}
    }
    this.lastIndexed=confirmed;return confirmed;
  }
  rollback(from:bigint){this.db.exec('BEGIN');try{this.db.prepare('DELETE FROM logs WHERE block_number>=?').run(Number(from));this.db.prepare('DELETE FROM curator_records WHERE block_number>=?').run(Number(from));this.db.prepare('DELETE FROM factory_mandates WHERE block_number>=?').run(Number(from));this.db.prepare('DELETE FROM blocks WHERE number>=?').run(Number(from));this.db.exec('COMMIT');}catch(e){this.db.exec('ROLLBACK');throw e;}}
  timeline(){return this.db.prepare('SELECT l.tx_hash transactionHash,l.log_index logIndex,l.block_number blockNumber,l.block_hash blockHash,b.timestamp blockTimestamp,l.address,l.event_name eventName,l.data FROM logs l JOIN blocks b ON b.number=l.block_number ORDER BY l.block_number,l.log_index').all().map((r:any)=>({...r,data:JSON.parse(r.data)}));}
  qualificationIntervals(){const intervals:{startTime:string;endTime:string|null;qualified:boolean}[]=[];let active=false,qualified=false,start=0n,end=0n;
    for(const event of this.timeline()){const data=event.data as any;if(event.eventName==='ServiceStateChanged'){const next=Boolean(data.qualified);if(active&&next!==qualified){const at=BigInt(data.effectiveTimestamp);intervals.push({startTime:start.toString(),endTime:(at<end?at:end).toString(),qualified});start=at;}qualified=next;}
      else if(event.eventName==='Activated'){active=true;qualified=true;start=BigInt(data.startTime);end=BigInt(data.endTime);}
      else if(event.eventName==='Finalized'&&active){const at=BigInt(event.blockTimestamp),closed=at<end?at:end;intervals.push({startTime:start.toString(),endTime:closed.toString(),qualified});active=false;}}
    if(active)intervals.push({startTime:start.toString(),endTime:null,qualified});return intervals;}
  curatorRecords(){return this.db.prepare('SELECT epoch,block_number blockNumber,manager,policy_version policyVersion,qualified_seconds qualifiedSeconds,repairs,manager_payment managerPayment,platform_fee platformFee,reason FROM curator_records ORDER BY epoch').all() as Array<{epoch:number;blockNumber:number;manager:string;policyVersion:number;qualifiedSeconds:number;repairs:number;managerPayment:string;platformFee:string;reason:number}>;}
  factoryMandates(){return this.db.prepare('SELECT id,block_number blockNumber,manager,hook,vault,escrow,registry,follower_book followerBook,pool_id poolId FROM factory_mandates ORDER BY id').all() as Array<{id:number;blockNumber:number;manager:string;hook:string;vault:string;escrow:string;registry:string;followerBook:string;poolId:string}>;}
  close(){this.db.close();}
}
