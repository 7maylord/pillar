import {parseEventLogs,type Address,type Hex,type Log,type PublicClient} from 'viem';
import {PillarHookAbi,PillarVaultAbi,ServiceEscrowAbi,PillarDeployerAbi,PillarFactoryAbi,CuratorRegistryAbi,FollowerBookAbi} from '../../abi/index.ts';
import {json,type Manifest} from '../../shared/types.ts';

const abi=[...PillarHookAbi,...PillarVaultAbi,...ServiceEscrowAbi,...PillarDeployerAbi,...PillarFactoryAbi,...CuratorRegistryAbi,...FollowerBookAbi];
// Public RPCs cap eth_getLogs by block range (publicnode: 50,000) and by address count (10).
const MAX_RANGE=50_000n,MAX_ADDRESSES=10,CONCURRENCY=6;
// A scan may issue at most this many eth_getLogs calls (including retries) or plan this many jobs, so a
// misbehaving RPC cannot turn one request into thousands. A learned span is re-probed after the TTL.
const MAX_CALLS_PER_SCAN=600,MAX_JOBS_PER_SCAN=2_000,LEARNED_SPAN_TTL_MS=10*60_000;
// Logs this close to the scanned head are fetched again on the next call, so a shallow reorg heals.
const REORG_WINDOW=64n;

export type FactoryMandate={id:number;blockHash:string;blockNumber:number;manager:Address;hook:Address;vault:Address;escrow:Address;registry?:Address;followerBook?:Address;poolId:Hex};
export type Scope=Pick<Manifest,'hook'|'vault'|'escrow'|'registry'|'followerBook'>;
export type TimelineEvent={transactionHash:Hex;logIndex:number;blockNumber:number;blockHash:Hex;blockTimestamp:number;address:Address;eventName:string;data:unknown};
type Parsed=ReturnType<typeof parse>[number];

const parse=(logs:Log[])=>parseEventLogs({abi,logs,strict:false}).filter(l=>l.eventName);
const max=(a:bigint,b:bigint)=>a>b?a:b;

class Pruned extends Error{}
/** Splitting is justified only by a message saying the span or result is too big; rate limits and faults never are. */
function isRangeError(error:unknown){
  const e=error as {status?:number;code?:number;details?:string;shortMessage?:string;message?:string;cause?:{status?:number;code?:number;message?:string}};
  const status=e?.status??e?.cause?.status;
  if(status===429||(typeof status==='number'&&status>=500))return false;
  const text=[e?.details,e?.shortMessage,e?.message,e?.cause?.message].filter(Boolean).join(' ');
  if(/rate.?limit|too many requests|timeout|timed out|capacity|unavailable/i.test(text))return false;
  return /block range|range|too many results|more than \d+ results|response size|too large|limit exceeded for blocks/i.test(text);
}
const isPruned=(error:unknown)=>/pruned|history unavailable|missing trie node/i.test(String((error as {details?:string})?.details??(error as Error)?.message??''));

async function pool<T,R>(items:T[],work:(item:T)=>Promise<R>):Promise<R[]>{
  const out:R[]=new Array(items.length);let next=0;
  await Promise.all(Array.from({length:Math.min(CONCURRENCY,items.length)},async()=>{
    while(next<items.length){const i=next++;out[i]=await work(items[i]);}
  }));
  return out;
}

/**
 * Stateless chain log reader for serverless hosts. Logs are fetched straight from the RPC, never
 * from a database; each warm instance keeps an incremental cache so only new blocks are scanned.
 */
export class LogIndex{
  lastIndexed=0n;
  /** Highest block the RPC refused to serve because it pruned history; 0 when every scan was complete. */
  prunedThrough=0n;
  private scans=new Map<string,{scanned:bigint;logs:Parsed[]}>();
  private inflight=new Map<string,Promise<Parsed[]>>();
  private stamps=new Map<string,number>();
  // Largest eth_getLogs span the RPC has accepted. Providers differ (publicnode 50,000; free tiers as low as 10).
  private maxRange=MAX_RANGE;
  private learnedAt=0;
  constructor(readonly client:PublicClient,readonly manifest:Manifest,readonly options:{confirmations?:number;startBlock?:bigint;factory?:Address;trusted?:PublicClient}={}){}
  /** Head and block hashes come from the trusted RPC when logs are served by another provider. */
  private get chain(){return this.options.trusted??this.client;}
  get factory(){return this.options.factory;}

  /** Highest block that is deep enough to read. */
  async head(){
    const head=await this.chain.getBlockNumber({cacheTime:0}),depth=BigInt(this.options.confirmations??0);
    return this.lastIndexed=head>depth?head-depth:0n;
  }

  /**
   * Fetches a block range, halving it while the RPC says the span is too big. The span that finally
   * works is remembered, but only once it has actually succeeded.
   */
  private async getLogsSplit(address:Address[],from:bigint,to:bigint,budget:{left:number},retried=false):Promise<Log[]>{
    if(--budget.left<0)throw new Error('Log scan exceeded its request budget; set LOGS_RPC_HTTP_URL to an RPC with a larger eth_getLogs range, or raise INDEXER_START_BLOCK');
    const span=to-from+1n;
    try{
      const logs=await this.client.getLogs({address,fromBlock:from,toBlock:to});
      if(retried&&span<this.maxRange){this.maxRange=span;this.learnedAt=Date.now();}
      return logs;
    }catch(error){
      if(isPruned(error))throw new Pruned();
      if(span<=1n||!isRangeError(error))throw error;
      const half=span/2n,mid=from+half-1n;
      return [...await this.getLogsSplit(address,from,mid,budget,true),...await this.getLogsSplit(address,mid+1n,to,budget,true)];
    }
  }

  private floor(from:bigint){return this.options.startBlock!==undefined?max(from,this.options.startBlock):from;}

  private scan(key:string,addresses:Address[],from:bigint,head:bigint):Promise<Parsed[]>{
    const id=key+'@'+head;
    const running=this.inflight.get(id);
    if(running)return running;
    const task=(async()=>{
      const entry=this.scans.get(key)??{scanned:from-1n,logs:[]};
      const resume=entry.scanned<from?from:max(from,entry.scanned-REORG_WINDOW+1n);
      if(resume>head)return entry.logs;
      if(this.maxRange<MAX_RANGE&&Date.now()-this.learnedAt>LEARNED_SPAN_TTL_MS)this.maxRange=MAX_RANGE;
      const ranges:[bigint,bigint][]=[];
      const width=this.maxRange;
      for(let start=resume;start<=head;start+=width)ranges.push([start,start+width-1n<head?start+width-1n:head]);
      const groups:Address[][]=[];
      for(let i=0;i<addresses.length;i+=MAX_ADDRESSES)groups.push(addresses.slice(i,i+MAX_ADDRESSES));
      const jobs=ranges.flatMap(range=>groups.map(group=>({group,range})));
      if(jobs.length>MAX_JOBS_PER_SCAN)throw new Error('Log scan is too large for this RPC; set LOGS_RPC_HTTP_URL to one with a larger eth_getLogs range, or raise INDEXER_START_BLOCK');
      const budget={left:MAX_CALLS_PER_SCAN};
      const fetched=(await pool(jobs,async({group,range})=>{
        try{return await this.getLogsSplit(group,range[0],range[1],budget);}
        catch(error){if(error instanceof Pruned){this.prunedThrough=max(this.prunedThrough,range[1]);return [];}throw error;}
      })).flat();
      const logs=[...entry.logs.filter(l=>l.blockNumber!==null&&l.blockNumber<resume),...parse(fetched)];
      this.scans.set(key,{scanned:head,logs});
      return logs;
    })().finally(()=>this.inflight.delete(id));
    this.inflight.set(id,task);
    return task;
  }

  /** Attaches the canonical block timestamp to each log, rejecting logs from a block that changed mid-read. */
  private async stamp(logs:Parsed[]){
    const missing=new Map<string,bigint>();
    for(const l of logs)if(!this.stamps.has(l.blockHash!))missing.set(l.blockHash!,l.blockNumber!);
    await pool([...missing],async([hash,number])=>{
      const block=await this.chain.getBlock({blockNumber:number});
      if(block.hash!==hash)throw new Error('Indexed block changed during read');
      this.stamps.set(hash,Number(block.timestamp));
    });
    return logs.map(l=>({transactionHash:l.transactionHash!,logIndex:l.logIndex!,blockNumber:Number(l.blockNumber),blockHash:l.blockHash!,
      blockTimestamp:this.stamps.get(l.blockHash!)!,address:l.address,eventName:l.eventName as string,data:JSON.parse(json(l.args))})) as TimelineEvent[];
  }

  private async scopeLogs(scope:Scope,from:bigint){
    const addresses=[scope.hook,scope.vault,scope.escrow,scope.registry,scope.followerBook].filter((a):a is Address=>Boolean(a));
    const start=this.floor(from),head=await this.head();
    if(start>head)return [];
    return this.scan('scope:'+addresses.join(',').toLowerCase()+':'+start,addresses,start,head);
  }

  /** Events emitted by one mandate's contracts, oldest first. `from` is the block it was created in. */
  async timeline(scope:Scope=this.manifest,from=BigInt(this.manifest.deploymentBlock)){
    const owned=new Set([scope.hook,scope.vault,scope.escrow,scope.registry,scope.followerBook].filter(Boolean).map(a=>a!.toLowerCase()));
    const logs=(await this.scopeLogs(scope,from)).filter(l=>owned.has(l.address.toLowerCase()));
    const sorted=[...logs].sort((a,b)=>Number(a.blockNumber!-b.blockNumber!)||a.logIndex!-b.logIndex!);
    return this.stamp(sorted);
  }

  qualificationIntervals(events:TimelineEvent[]){
    const intervals:{startTime:string;endTime:string|null;qualified:boolean}[]=[];
    let active=false,qualified=false,start=0n,end=0n;
    for(const event of events){
      const data=event.data as any;
      if(event.eventName==='ServiceStateChanged'){
        const next=Boolean(data.qualified);
        if(active&&next!==qualified){const at=BigInt(data.effectiveTimestamp);intervals.push({startTime:start.toString(),endTime:(at<end?at:end).toString(),qualified});start=at<end?at:end;}
        qualified=next;
      }else if(event.eventName==='Activated'){active=true;qualified=true;start=BigInt(data.startTime);end=BigInt(data.endTime);}
      else if(event.eventName==='Finalized'&&active){const at=BigInt(event.blockTimestamp),closed=at<end?at:end;intervals.push({startTime:start.toString(),endTime:closed.toString(),qualified});active=false;}
    }
    if(active)intervals.push({startTime:start.toString(),endTime:null,qualified});
    return intervals;
  }

  /** Mandates created by the configured factory, with any later-attached registry and follower book. */
  async factoryMandates():Promise<FactoryMandate[]>{
    const factory=this.factory;
    if(!factory)return [];
    const from=this.floor(BigInt(this.manifest.deploymentBlock)),head=await this.head();
    if(from>head)return [];
    const logs=(await this.scan('factory:'+factory.toLowerCase()+':'+from,[factory],from,head)).filter(l=>l.address.toLowerCase()===factory.toLowerCase());
    const attached=new Map<number,{registry:string;followerBook:string}>();
    for(const l of logs)if(l.eventName==='SupportAttached'){const a=l.args as any;attached.set(Number(a.mandateId),{registry:a.registry,followerBook:a.followerBook});}
    return logs.filter(l=>l.eventName==='MandateCreated').map(l=>{
      const {mandateId,manager,hook,vault,escrow,registry,followerBook,poolId}=l.args as any;
      const addon=attached.get(Number(mandateId))??{registry,followerBook};
      // Staged creation emits zero addresses until the second transaction attaches support.
      const real=(a?:string)=>a&&!/^0x0{40}$/i.test(a)?a as Address:undefined;
      return {id:Number(mandateId),blockHash:l.blockHash!,blockNumber:Number(l.blockNumber),manager,hook,vault,escrow,
        registry:real(addon.registry)??real(registry),followerBook:real(addon.followerBook)??real(followerBook),poolId} as FactoryMandate;
    });
  }

  /** Every `Recorded` event from the reference mandate's registry and each factory mandate's registry. */
  async curatorRecords(mandates:FactoryMandate[]|Promise<FactoryMandate[]>=this.factoryMandates()){
    mandates=await mandates;
    const scopes=[this.manifest.registry?{scope:this.manifest as Scope,from:BigInt(this.manifest.deploymentBlock)}:undefined,
      ...mandates.map(m=>({scope:{hook:m.hook,vault:m.vault,escrow:m.escrow,registry:m.registry,followerBook:m.followerBook} as Scope,from:BigInt(m.blockNumber)}))]
      .filter((s):s is {scope:Scope;from:bigint}=>Boolean(s?.scope.registry))
      .filter((s,i,all)=>all.findIndex(o=>o.scope.registry!.toLowerCase()===s.scope.registry!.toLowerCase())===i);
    const perScope=await Promise.all(scopes.map(async({scope,from})=>(await this.timeline(scope,from)).filter(e=>e.eventName==='Recorded'&&e.address.toLowerCase()===scope.registry!.toLowerCase())));
    return perScope.flat().sort((a,b)=>a.blockNumber-b.blockNumber||a.logIndex-b.logIndex).map(e=>{
      const a=e.data as any;
      return {...a,registry:e.address,manager:String(a.manager).toLowerCase(),epoch:Number(a.epoch),qualifiedSeconds:Number(a.qualifiedSeconds),repairs:Number(a.repairs),blockNumber:e.blockNumber};
    });
  }
}
