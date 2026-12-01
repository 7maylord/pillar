import {BaseError,getAddress,isAddressEqual,type Address} from 'viem';
import {PillarFactoryAbi,CuratorRegistryAbi} from '../../abi/index.ts';
import {json} from '../../shared/types.ts';
import type {Config} from './config.ts';
import type {ChainReader} from './chain/reader.ts';
import type {FactoryMandate,LogIndex} from './indexer.ts';
import type {Keeper} from './keeper.ts';
import {mandateReader} from './chain/mandate-reader.ts';
import {evaluateRepair} from './strategy/planner.ts';
import {buildMandateCreation,parseMandateInput} from './strategy/mandates.ts';
import {factoryRelease,verifyFactory} from './chain/factory-release.ts';

export class HttpError extends Error{constructor(readonly status:number,message:string){super(message);}}

/** JSON response with bigint support and a short CDN cache for read endpoints. */
export const respond=(value:unknown,status=200,cache='public, s-maxage=3, stale-while-revalidate=10')=>
  new Response(json(value),{status,headers:{'content-type':'application/json','cache-control':cache}});

/** Maps thrown errors to a response. Only deliberate HttpErrors expose their message: RPC errors can embed provider URLs. */
export function failure(error:unknown){
  if(error instanceof HttpError)return respond({error:error.message},error.status,'no-store');
  // Never log the raw error: viem embeds the RPC URL, which usually carries the provider API key.
  const e=error as {name?:string;shortMessage?:string;message?:string;details?:string;status?:number;code?:number};
  console.error('api error',{name:e?.name,message:e?.shortMessage??String(e?.message??'').split('\n')[0],details:e?.details,status:e?.status,code:e?.code});
  return respond({error:'Internal error'},500,'no-store');
}

const settled=(state:unknown)=>[3,4,5].includes(Number(state));
type Deps={config:Config;reader:ChainReader;index:LogIndex;keeper:Keeper;verify?:typeof verifyFactory};

export function createApi({config,reader,index,keeper,verify=verifyFactory}:Deps){
  const release=config.factory?factoryRelease():undefined;
  let checkedAt=0;
  let check:Promise<void>|undefined;
  async function approvedFactory(){
    if(!config.factory||!release)throw new HttpError(404,'Factory is not configured');
    if(!check||Date.now()-checkedAt>10000){
      checkedAt=Date.now();
      check=verify(reader.client,config.factory,config.manifest.chainId,config.manifest.poolManager,release)
        .catch(error=>{check=undefined;throw error instanceof BaseError?new HttpError(502,'RPC unavailable'):new HttpError(502,error.message);});
    }
    await check;
    return release;
  }
  // Logs may come from a different provider than reads, so they only nominate candidates. The factory and
  // registry contracts, read through the primary RPC, decide what is real.
  const confirmedMandates=new Map<number,FactoryMandate>();
  const real=(a:Address)=>/^0x0{40}$/i.test(a)?undefined:a;
  async function verifiedMandates():Promise<FactoryMandate[]>{
    if(!config.factory)return [];
    const rows=await index.factoryMandates(),out:FactoryMandate[]=[];
    await Promise.all(rows.map(async row=>{
      let m=confirmedMandates.get(row.id);
      if(!m){
        const [hook,vault,escrow,registry,followerBook,manager,poolId]=await reader.client.readContract({address:config.factory!,abi:PillarFactoryAbi,functionName:'mandates',args:[BigInt(row.id)]}) as readonly [Address,Address,Address,Address,Address,Address,string];
        const matches=isAddressEqual(hook,row.hook)&&isAddressEqual(vault,row.vault)&&isAddressEqual(escrow,row.escrow)&&isAddressEqual(manager,row.manager)&&poolId.toLowerCase()===String(row.poolId).toLowerCase();
        if(!matches){console.warn('ignoring a log-derived mandate that the factory does not confirm',{id:row.id});return;}
        m={...row,registry:real(registry),followerBook:real(followerBook)};
        if(m.registry)confirmedMandates.set(row.id,m); // support attaches once, so a complete row never changes
      }
      out.push(m);
    }));
    return out.sort((a,b)=>a.id-b.id);
  }
  // The log only says where to look (registry, manager, epoch). Everything returned is the registry's own record.
  type OnchainRecord={registry:string;manager:string;epoch:number;policyVersion:number;qualifiedSeconds:number;mandatedSeconds:number;repairs:number;managerPayment:string;platformFee:string;grossEarned:string;reason:number};
  const confirmedRecords=new Map<string,OnchainRecord>();
  async function verifiedRecords(){
    const records=await index.curatorRecords(verifiedMandates());
    const checked=await Promise.all(records.map(async r=>{
      const key=`${r.registry}:${r.manager}:${r.epoch}`.toLowerCase();
      const cached=confirmedRecords.get(key);
      if(cached)return {...cached,blockNumber:r.blockNumber};
      const count=Number(await reader.client.readContract({address:r.registry,abi:CuratorRegistryAbi,functionName:'count',args:[r.manager]}));
      for(let i=0;i<Math.min(count,50);i++){
        const at=await reader.client.readContract({address:r.registry,abi:CuratorRegistryAbi,functionName:'at',args:[r.manager,BigInt(i)]}) as Record<string,bigint|number|string>;
        if(Number(at.epoch)!==r.epoch)continue;
        const onchain:OnchainRecord={registry:r.registry,manager:String(at.manager).toLowerCase(),epoch:Number(at.epoch),policyVersion:Number(at.policyVersion),
          qualifiedSeconds:Number(at.qualifiedSeconds),mandatedSeconds:Number(at.mandatedSeconds),repairs:Number(at.repairs),
          managerPayment:String(at.managerPayment),platformFee:String(at.platformFee),grossEarned:String(at.grossEarned),reason:Number(at.reason)};
        confirmedRecords.set(key,onchain);
        return {...onchain,blockNumber:r.blockNumber};
      }
      console.warn('ignoring a log-derived curator record that its registry does not contain',{epoch:r.epoch});
      return undefined;
    }));
    return checked.filter((r):r is NonNullable<typeof r>=>Boolean(r));
  }
  const readers=new Map<string,{key:string;reader:Promise<ChainReader>}>();
  async function resolve(value:string){
    let escrow;
    try{escrow=getAddress(value);}catch{throw new HttpError(400,'Invalid escrow address');}
    if(escrow===getAddress(config.manifest.escrow))return {reader,scope:config.manifest,from:BigInt(config.manifest.deploymentBlock)};
    await approvedFactory();
    const row=(await verifiedMandates()).find(m=>getAddress(m.escrow)===escrow);
    if(!row)throw new HttpError(404,'Mandate has not been indexed');
    const key=[row.blockHash,row.registry,row.followerBook].join('|');
    let cached=readers.get(escrow);
    if(cached?.key!==key){
      cached={key,reader:mandateReader(reader,row,config.factory!).catch(error=>{readers.delete(escrow);throw error;})};
      readers.set(escrow,cached);
    }
    const selected=await cached.reader;
    return {reader:selected,scope:selected.manifest,from:BigInt(row.blockNumber)};
  }

  return {
    async health(){
      const block=await reader.client.getBlockNumber({cacheTime:0});
      return {ok:true,rpc:true,chainId:config.manifest.chainId,head:block,confirmations:config.confirmations,keeper:keeper.status};
    },
    async mandates(){
      const s=await reader.snapshot();
      return [{escrow:config.manifest.escrow,state:s.state,qualified:(s.depth as readonly unknown[])[2],sourceBlock:s.sourceBlock,provisional:!settled(s.state)}];
    },
    async mandate(escrow:string,view:'snapshot'|'depth'|'management'|'timeline'|'settlement'|'followers'){
      const {reader:selected,scope,from}=await resolve(escrow);
      if(view==='management')return evaluateRepair(selected,true);
      if(view==='timeline'){
        const events=await index.timeline(scope,from);
        return {chainId:config.manifest.chainId,indexedBlock:index.lastIndexed,historyPrunedThrough:index.prunedThrough,qualificationIntervals:index.qualificationIntervals(events),
          managementEvents:events.filter(e=>!['ServiceStateChanged','Checkpointed'].includes(e.eventName)),events,provisional:config.confirmations===0};
      }
      const s=await selected.snapshot();
      if(view==='snapshot')return s;
      if(view==='depth')return {chainId:s.chainId,sourceBlock:s.sourceBlock,metricVersion:config.manifest.metricVersion,depth:s.depth,
        targets:[(s.config as any).target0NetInput,(s.config as any).target1NetInput],provisional:!settled(s.state)};
      if(view==='settlement')return {chainId:s.chainId,sourceBlock:s.sourceBlock,settlement:s.settlement,claims:s.claims,provisional:!settled(s.state)};
      return {chainId:s.chainId,sourceBlock:s.sourceBlock,follower:s.follower??null};
    },
    async factory(){
      const {chainId,network,token0,token1,paymentToken,platform,escrow,mock}=config.manifest;
      if(config.factory)await approvedFactory();
      const mandates=await verifiedMandates();
      return {chainId,network,address:config.factory??null,indexedBlock:await index.head(),historyPrunedThrough:index.prunedThrough,
        mandates,
        setup:{token0,token1,paymentToken,platform,referenceEscrow:escrow,mock}};
    },
    async build(body:unknown){
      if(!config.factory)throw new HttpError(404,'Factory is not configured');
      const raw=(body as {input?:unknown}|null)?.input;
      if(!raw||typeof raw!=='object')throw new HttpError(400,'input is required');
      const release=await approvedFactory();
      let input;
      try{input=parseMandateInput(raw as Record<string,unknown>,config.factory,config.manifest.poolManager);}
      catch(error){throw new HttpError(400,error instanceof Error?error.message:'Invalid mandate input');}
      try{return buildMandateCreation(input,release.bytecodes);}
      catch(error){throw error instanceof BaseError?new HttpError(400,error.shortMessage):error;}
    },
    async curators(){
      const records=await verifiedRecords();
      const byManager=new Map<string,{manager:string;epochs:number;qualifiedSeconds:number;repairs:number;managerPayment:bigint;platformFee:bigint;lastEpoch:number;policyVersion:number}>();
      for(const r of records){
        const e=byManager.get(r.manager)??{manager:r.manager,epochs:0,qualifiedSeconds:0,repairs:0,managerPayment:0n,platformFee:0n,lastEpoch:0,policyVersion:0};
        e.epochs++;e.qualifiedSeconds+=r.qualifiedSeconds;e.repairs+=r.repairs;e.managerPayment+=BigInt(r.managerPayment);e.platformFee+=BigInt(r.platformFee);
        e.lastEpoch=r.epoch;e.policyVersion=Number(r.policyVersion);byManager.set(r.manager,e);
      }
      return {chainId:config.manifest.chainId,indexedBlock:index.lastIndexed,historyPrunedThrough:index.prunedThrough,records,leaders:[...byManager.values()].sort((a,b)=>b.qualifiedSeconds-a.qualifiedSeconds)};
    },
    keeperCycle:()=>keeper.cycle()
  };
}

/** Runs one read and turns the outcome into a response; shared by every route handler. */
export const handle=(read:()=>Promise<unknown>,cache?:string)=>read().then(value=>respond(value,200,cache),failure);
