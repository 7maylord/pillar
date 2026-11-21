import Fastify from 'fastify';import {getAddress} from 'viem';import {json} from '../../shared/types.ts';
import type {Config} from '../config.ts';import type {ChainReader} from '../chain/reader.ts';import type {Indexer} from '../indexer/indexer.ts';import type {Keeper} from '../keeper/keeper.ts';
import {evaluateRepair} from '../strategy/planner.ts';
import {buildMandateCreation,type MandateInput} from '../strategy/mandates.ts';
import {readFileSync} from 'node:fs';
import {resolve} from 'node:path';
import {REPO_ROOT} from '../paths.ts';

const artifactBytecode=(name:string)=>{
  const a=JSON.parse(readFileSync(resolve(REPO_ROOT,'contracts','out',`${name}.sol`,`${name}.json`),'utf8'));
  return a.bytecode.object as `0x${string}`;
};
const MANDATE_BYTECODES=()=>({
  hook:artifactBytecode('PillarHook'),vault:artifactBytecode('PillarVault'),escrow:artifactBytecode('ServiceEscrow'),
  registry:artifactBytecode('CuratorRegistry'),follower:artifactBytecode('FollowerBook')
});
const clean=(x:unknown)=>JSON.parse(json(x));
export function buildServer(config:Config,reader:ChainReader,indexer:Indexer,keeper:Keeper){
  const app=Fastify({logger:true});app.addHook('onSend',async(r,reply,payload)=>{const origin=r.headers.origin;if(origin==='http://localhost:3000'||origin==='http://127.0.0.1:3000')reply.header('access-control-allow-origin',origin);return payload;});
  const address=(value:string)=>{if(getAddress(value)!==getAddress(config.manifest.escrow))throw Object.assign(new Error('Unknown mandate'),{statusCode:404});};
  app.get('/health',async()=>{const block=await reader.client.getBlockNumber({cacheTime:0});return clean({ok:true,rpc:true,chainId:config.manifest.chainId,indexedBlock:indexer.lastIndexed,indexerLag:block-indexer.lastIndexed,keeper:keeper.status});});
  app.get('/mandates',async()=>{const s=await reader.snapshot();return clean([{escrow:config.manifest.escrow,state:s.state,qualified:(s.depth as readonly unknown[])[2],sourceBlock:s.sourceBlock,provisional:!([3,4,5].includes(s.state))}]);});
  app.get<{Params:{escrow:string}}>('/mandates/:escrow',async r=>{address(r.params.escrow);return clean(await reader.snapshot());});
  app.get<{Params:{escrow:string}}>('/mandates/:escrow/depth',async r=>{address(r.params.escrow);const s=await reader.snapshot();return clean({chainId:s.chainId,sourceBlock:s.sourceBlock,metricVersion:config.manifest.metricVersion,depth:s.depth,targets:[(s.config as any).target0NetInput,(s.config as any).target1NetInput],provisional:!([3,4,5].includes(s.state))});});
  app.get<{Params:{escrow:string}}>('/mandates/:escrow/management',async r=>{address(r.params.escrow);return clean(await evaluateRepair(reader));});
  app.get<{Params:{escrow:string}}>('/mandates/:escrow/timeline',async r=>{address(r.params.escrow);const events=indexer.timeline();return clean({chainId:config.manifest.chainId,indexedBlock:indexer.lastIndexed,qualificationIntervals:indexer.qualificationIntervals(),managementEvents:events.filter(e=>!['ServiceStateChanged','Checkpointed'].includes(e.eventName)),events,provisional:config.confirmations===0});});
  app.get<{Params:{escrow:string}}>('/mandates/:escrow/settlement',async r=>{address(r.params.escrow);const s=await reader.snapshot();return clean({chainId:s.chainId,sourceBlock:s.sourceBlock,settlement:s.settlement,claims:s.claims,provisional:!([3,4,5].includes(s.state))});});
  app.get<{Params:{escrow:string}}>('/mandates/:escrow/followers',async r=>{address(r.params.escrow);const s=await reader.snapshot();return clean({chainId:s.chainId,sourceBlock:s.sourceBlock,follower:s.follower??null});});
  app.get('/factory',async()=>{
    const mandates=indexer.factoryMandates();
    return clean({chainId:config.manifest.chainId,address:config.factory??null,indexedBlock:indexer.lastIndexed,mandates});
  });
  app.post('/factory/build',async request=>{
    if(!config.factory)throw Object.assign(new Error('Factory is not configured'),{statusCode:404});
    const body=request.body as {input?:MandateInput};
    if(!body?.input)throw Object.assign(new Error('input is required'),{statusCode:400});
    const input={...body.input,factory:config.factory};
    const built=buildMandateCreation(input,MANDATE_BYTECODES());
    return clean({initCodes:built.initCodes,salts:built.salts,key:built.key,terms:built.terms,expected:built.expected});
  });
  app.get('/curators',async()=>{
    const records=indexer.curatorRecords();const byManager=new Map<string,{manager:string;epochs:number;qualifiedSeconds:number;repairs:number;managerPayment:bigint;platformFee:bigint;lastEpoch:number}>();
    for(const r of records){const e=byManager.get(r.manager)??{manager:r.manager,epochs:0,qualifiedSeconds:0,repairs:0,managerPayment:0n,platformFee:0n,lastEpoch:0};
      e.epochs++;e.qualifiedSeconds+=r.qualifiedSeconds;e.repairs+=r.repairs;e.managerPayment+=BigInt(r.managerPayment);e.platformFee+=BigInt(r.platformFee);e.lastEpoch=Math.max(e.lastEpoch,r.epoch);byManager.set(r.manager,e);}
    return clean({chainId:config.manifest.chainId,indexedBlock:indexer.lastIndexed,records,leaders:[...byManager.values()].sort((a,b)=>b.qualifiedSeconds-a.qualifiedSeconds)});
  });
  return app;
}
