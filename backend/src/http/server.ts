import Fastify from 'fastify';import {getAddress} from 'viem';import {json} from '../../shared/types.ts';
import type {Config} from '../config.ts';import type {ChainReader} from '../chain/reader.ts';import type {Indexer} from '../indexer/indexer.ts';import type {Keeper} from '../keeper/keeper.ts';
import {mandateReader} from '../chain/mandate-reader.ts';
import {evaluateRepair} from '../strategy/planner.ts';
import {buildMandateCreation,type MandateInput} from '../strategy/mandates.ts';
import {factoryRelease,verifyFactory} from '../chain/factory-release.ts';
const clean=(x:unknown)=>JSON.parse(json(x));
export function buildServer(config:Config,reader:ChainReader,indexer:Indexer,keeper:Keeper){
  const app=Fastify({logger:true});app.addHook('onSend',async(r,reply,payload)=>{const origin=r.headers.origin;if(origin==='http://localhost:3000'||origin==='http://127.0.0.1:3000'||(origin&&origin===process.env.FRONTEND_ORIGIN))reply.header('access-control-allow-origin',origin);return payload;});
  app.options('/factory/build',async(_request,reply)=>reply
    .header('access-control-allow-methods','POST')
    .header('access-control-allow-headers','content-type')
    .code(204).send());
  const release=config.factory?factoryRelease():undefined;
  let checkedAt=0;
  let check:Promise<void>|undefined;
  async function approvedFactory(){
    if(!config.factory||!release)throw Object.assign(new Error('Factory is not configured'),{statusCode:404});
    if(!check||Date.now()-checkedAt>10000){
      checkedAt=Date.now();
      check=verifyFactory(reader.client,config.factory,config.manifest.chainId,config.manifest.poolManager,release)
        .catch(error=>{check=undefined;throw error;});
    }
    await check;
    return release;
  }
  const readers=new Map<string,{blockHash:string;reader:Promise<ChainReader>}>();
  const resolveReader=async(value:string)=>{
    const escrow=getAddress(value);
    if(escrow===getAddress(config.manifest.escrow))return reader;
    await approvedFactory();
    const row=indexer.factoryMandates().find(m=>getAddress(m.escrow)===escrow);
    if(!row)throw Object.assign(new Error('Mandate has not been indexed'),{statusCode:404});
    const key=[row.blockHash,row.registry,row.followerBook].join('|');
    const cached=readers.get(escrow);
    if(cached?.blockHash===key)return cached.reader;
    const selected=mandateReader(reader,row,config.factory!).catch(error=>{readers.delete(escrow);throw error;});
    readers.set(escrow,{blockHash:key,reader:selected});
    return selected;
  };
  app.get('/health',async()=>{const block=await reader.client.getBlockNumber({cacheTime:0});return clean({ok:true,rpc:true,chainId:config.manifest.chainId,indexedBlock:indexer.lastIndexed,indexerLag:block-indexer.lastIndexed,keeper:keeper.status});});
  app.get('/mandates',async()=>{const s=await reader.snapshot();return clean([{escrow:config.manifest.escrow,state:s.state,qualified:(s.depth as readonly unknown[])[2],sourceBlock:s.sourceBlock,provisional:!([3,4,5].includes(s.state))}]);});
  app.get<{Params:{escrow:string}}>('/mandates/:escrow',async r=>{return clean(await (await resolveReader(r.params.escrow)).snapshot());});
  app.get<{Params:{escrow:string}}>('/mandates/:escrow/depth',async r=>{const s=await (await resolveReader(r.params.escrow)).snapshot();return clean({chainId:s.chainId,sourceBlock:s.sourceBlock,metricVersion:config.manifest.metricVersion,depth:s.depth,targets:[(s.config as any).target0NetInput,(s.config as any).target1NetInput],provisional:!([3,4,5].includes(s.state))});});
  app.get<{Params:{escrow:string}}>('/mandates/:escrow/management',async r=>{return clean(await evaluateRepair(await resolveReader(r.params.escrow),true));});
  app.get<{Params:{escrow:string}}>('/mandates/:escrow/timeline',async r=>{const selected=await resolveReader(r.params.escrow);const events=indexer.timeline(selected.manifest);return clean({chainId:config.manifest.chainId,indexedBlock:indexer.lastIndexed,qualificationIntervals:indexer.qualificationIntervals(events),managementEvents:events.filter(e=>!['ServiceStateChanged','Checkpointed'].includes(e.eventName)),events,provisional:config.confirmations===0});});
  app.get<{Params:{escrow:string}}>('/mandates/:escrow/settlement',async r=>{const s=await (await resolveReader(r.params.escrow)).snapshot();return clean({chainId:s.chainId,sourceBlock:s.sourceBlock,settlement:s.settlement,claims:s.claims,provisional:!([3,4,5].includes(s.state))});});
  app.get<{Params:{escrow:string}}>('/mandates/:escrow/followers',async r=>{const s=await (await resolveReader(r.params.escrow)).snapshot();return clean({chainId:s.chainId,sourceBlock:s.sourceBlock,follower:s.follower??null});});
  app.get('/factory',async()=>{
    const {chainId,network,token0,token1,paymentToken,platform,escrow,mock}=config.manifest;
    if(config.factory)await approvedFactory();
    return clean({chainId,network,address:config.factory??null,indexedBlock:indexer.lastIndexed,
      mandates:config.factory?indexer.factoryMandates():[],
      setup:{token0,token1,paymentToken,platform,referenceEscrow:escrow,mock}});
  });
  app.post('/factory/build',async request=>{
    if(!config.factory)throw Object.assign(new Error('Factory is not configured'),{statusCode:404});
    const body=request.body as {input?:MandateInput};
    if(!body?.input)throw Object.assign(new Error('input is required'),{statusCode:400});
    const release=await approvedFactory();
    const input={...body.input,factory:config.factory,poolManager:config.manifest.poolManager};
    const built=buildMandateCreation(input,release.bytecodes);
    return clean(built);
  });
  app.get('/curators',async()=>{
    const records=indexer.curatorRecords();const byManager=new Map<string,{manager:string;epochs:number;qualifiedSeconds:number;repairs:number;managerPayment:bigint;platformFee:bigint;lastEpoch:number;policyVersion:number}>();
    for(const r of records){const e=byManager.get(r.manager)??{manager:r.manager,epochs:0,qualifiedSeconds:0,repairs:0,managerPayment:0n,platformFee:0n,lastEpoch:0,policyVersion:0};
      e.epochs++;e.qualifiedSeconds+=r.qualifiedSeconds;e.repairs+=r.repairs;e.managerPayment+=BigInt(r.managerPayment);e.platformFee+=BigInt(r.platformFee);e.lastEpoch=r.epoch;e.policyVersion=Number(r.policyVersion);byManager.set(r.manager,e);}
    return clean({chainId:config.manifest.chainId,indexedBlock:indexer.lastIndexed,records,leaders:[...byManager.values()].sort((a,b)=>b.qualifiedSeconds-a.qualifiedSeconds)});
  });
  return app;
}
