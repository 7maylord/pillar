import {loadConfig} from './config.ts';import {chainClient} from './chain/client.ts';import {ChainReader} from './chain/reader.ts';import {Indexer} from './indexer/indexer.ts';import {Keeper} from './keeper/keeper.ts';import {buildServer} from './http/server.ts';
const config=loadConfig(),client=chainClient(config.rpcUrl,config.manifest.chainId);if(await client.getChainId()!==config.manifest.chainId)throw new Error('RPC chain does not match manifest');
const reader=new ChainReader(client,config.manifest),indexer=new Indexer(client,config.manifest,config.dbPath,config.confirmations,config.startBlock,config.factory,config.skipToHead),keeper=new Keeper(client,reader,config);
await indexer.sync();const app=buildServer(config,reader,indexer,keeper);let running=false;
const timer=setInterval(async()=>{if(running)return;running=true;try{await indexer.sync();await keeper.cycle();}catch(e){app.log.error(e);}finally{running=false;}},config.pollMs);timer.unref();
await app.listen({host:process.env.HOST??'127.0.0.1',port:config.port});
const stop=async()=>{clearInterval(timer);indexer.close();keeper.close();await app.close();};process.once('SIGINT',stop);process.once('SIGTERM',stop);
