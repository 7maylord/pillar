import {existsSync,readFileSync} from 'node:fs';
import {isAbsolute} from 'node:path';
import {getAddress,type Address,type Hex} from 'viem';
import {fromRoot} from './paths.ts';
import type {Manifest} from '../shared/types.ts';
export type Config={rpcUrl:string;manifestPath:string;manifest:Manifest;port:number;confirmations:number;dbPath:string;
  startBlock?:bigint;skipToHead?:boolean;factory?:Address;keeperEnabled:boolean;keeperPrivateKey?:Hex;pollMs:number;maxGasPrice?:bigint};
export function loadConfig(env=process.env):Config{
  const chainId=Number(env.CHAIN_ID??31337);
  const manifestPath=env.DEPLOYMENT_MANIFEST??`deployments/${chainId}.json`;
  const manifest=JSON.parse(readFileSync(isAbsolute(manifestPath)?manifestPath:fromRoot(manifestPath),'utf8')) as Manifest;
  if(!Number.isSafeInteger(manifest.chainId)||manifest.chainId<1)throw new Error('Invalid manifest chain ID');
  for(const address of [manifest.hook,manifest.vault,manifest.escrow])getAddress(address);
  const keeperEnabled=env.KEEPER_ENABLED==='true';
  if(env.NEXT_PUBLIC_KEEPER_PRIVATE_KEY)throw new Error('Keeper key must never use NEXT_PUBLIC_');
  const keeperPrivateKey=env.KEEPER_PRIVATE_KEY as Hex|undefined;
  if(keeperEnabled&&!/^0x[0-9a-fA-F]{64}$/.test(keeperPrivateKey??''))throw new Error('KEEPER_PRIVATE_KEY is required when keeper is enabled');
  const confirmations=Number(env.INDEXER_CONFIRMATIONS??0),pollMs=Number(env.KEEPER_POLL_MS??5000);
  if(!Number.isSafeInteger(confirmations)||confirmations<0||!Number.isSafeInteger(pollMs)||pollMs<250)throw new Error('Invalid timing configuration');
  const recordPath=fromRoot(`deployments/factory-${manifest.chainId}.json`);
  const record=existsSync(recordPath)?JSON.parse(readFileSync(recordPath,'utf8')):undefined;
  const verifiedRecord=record?.chainId===manifest.chainId&&record?.factoryRuntimeHash?record:undefined;
  const factory=env.FACTORY_ADDRESS||manifest.factory||verifiedRecord?.address;
  const firstBlock=verifiedRecord?.address?.toLowerCase()===factory?.toLowerCase()?verifiedRecord?.deploymentBlock:undefined;
  return {rpcUrl:env.RPC_HTTP_URL??'http://127.0.0.1:8545',manifestPath,manifest,port:Number(env.PORT??3001),confirmations,
    dbPath:fromRoot(env.INDEXER_DB_PATH??`data/pillar-${manifest.chainId}.sqlite`),
    startBlock:env.INDEXER_START_BLOCK?BigInt(env.INDEXER_START_BLOCK):firstBlock?BigInt(firstBlock):undefined,
    skipToHead:env.INDEXER_SKIP_TO_HEAD==='true',
    factory:factory?getAddress(factory):undefined,
    keeperEnabled,keeperPrivateKey,pollMs,
    maxGasPrice:env.KEEPER_MAX_GAS_PRICE_WEI?BigInt(env.KEEPER_MAX_GAS_PRICE_WEI):undefined};
}
