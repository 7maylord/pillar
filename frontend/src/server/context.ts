import {loadConfig} from './config.ts';
import {chainClient} from './chain/client.ts';
import {ChainReader} from './chain/reader.ts';
import {LogIndex} from './indexer.ts';
import {Keeper} from './keeper.ts';
import {createApi} from './api.ts';

// One instance per warm serverless container; the log index caches scans between requests.
let api:Promise<ReturnType<typeof createApi>>|undefined;

async function build(){
  const config=loadConfig(),client=chainClient(config.rpcUrl,config.manifest.chainId);
  if(await client.getChainId()!==config.manifest.chainId)throw new Error('RPC chain does not match manifest');
  const reader=new ChainReader(client,config.manifest);
  const logsClient=config.logsRpcUrl===config.rpcUrl?client:chainClient(config.logsRpcUrl,config.manifest.chainId);
  if(logsClient!==client&&await logsClient.getChainId()!==config.manifest.chainId)throw new Error('Log RPC chain does not match manifest');
  const index=new LogIndex(logsClient,config.manifest,{confirmations:config.confirmations,startBlock:config.startBlock,factory:config.factory,trusted:client});
  return createApi({config,reader,index,keeper:new Keeper(client,reader,config)});
}

export function getApi(){
  api??=build().catch(error=>{api=undefined;throw error;});
  return api;
}
