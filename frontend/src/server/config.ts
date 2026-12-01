import {existsSync,readFileSync} from 'node:fs';
import {isAbsolute,resolve} from 'node:path';
import {getAddress,type Address,type Hex} from 'viem';
import type {Manifest} from '../../shared/types.ts';
import manifest1301 from '../../deployments/1301.json';
import factory1301 from '../../deployments/factory-1301.json';

export type Config={rpcUrl:string;logsRpcUrl:string;manifest:Manifest;confirmations:number;startBlock?:bigint;factory?:Address;
  keeperEnabled:boolean;keeperPrivateKey?:Hex;maxGasPrice?:bigint};
type FactoryRecord={chainId:number;address:string;deploymentBlock:string;factoryRuntimeHash?:string};

// Deployments committed with the app, so a serverless host needs no files outside this package.
// `pnpm abi:export` refreshes them from the repository's deployments/ directory.
const bundled:Record<number,{manifest:Manifest;factory:FactoryRecord}>={
  1301:{manifest:manifest1301 as unknown as Manifest,factory:factory1301 as FactoryRecord}
};

// Local development and scripts run from frontend/; a relative path may also be repo-root relative.
const readJson=(path:string)=>{
  const found=(isAbsolute(path)?[path]:[resolve(/*turbopackIgnore: true*/ process.cwd(),path),resolve(/*turbopackIgnore: true*/ process.cwd(),'..',path)]).find(existsSync);
  return found?JSON.parse(readFileSync(/*turbopackIgnore: true*/ found,'utf8')):undefined;
};

export function loadConfig(env=process.env):Config{
  const chainId=Number(env.CHAIN_ID??env.NEXT_PUBLIC_CHAIN_ID??31337);
  const manifest=(env.DEPLOYMENT_MANIFEST?readJson(env.DEPLOYMENT_MANIFEST):undefined)??bundled[chainId]?.manifest??readJson(`deployments/${chainId}.json`) as Manifest|undefined;
  if(!manifest)throw new Error(`No deployment manifest for chain ${chainId}`);
  if(!Number.isSafeInteger(manifest.chainId)||manifest.chainId<1)throw new Error('Invalid manifest chain ID');
  for(const address of [manifest.hook,manifest.vault,manifest.escrow])getAddress(address);
  const keeperEnabled=env.KEEPER_ENABLED==='true';
  if(env.NEXT_PUBLIC_KEEPER_PRIVATE_KEY)throw new Error('Keeper key must never use NEXT_PUBLIC_');
  const keeperPrivateKey=env.KEEPER_PRIVATE_KEY as Hex|undefined;
  if(keeperEnabled&&!/^0x[0-9a-fA-F]{64}$/.test(keeperPrivateKey??''))throw new Error('KEEPER_PRIVATE_KEY is required when keeper is enabled');
  const confirmations=Number(env.INDEXER_CONFIRMATIONS??0);
  if(!Number.isSafeInteger(confirmations)||confirmations<0)throw new Error('Invalid timing configuration');
  const record=(bundled[manifest.chainId]?.factory??readJson(`deployments/factory-${manifest.chainId}.json`)) as FactoryRecord|undefined;
  const verifiedRecord=record?.chainId===manifest.chainId&&record?.factoryRuntimeHash?record:undefined;
  const factory=env.FACTORY_ADDRESS||manifest.factory||verifiedRecord?.address;
  const firstBlock=verifiedRecord?.address?.toLowerCase()===factory?.toLowerCase()?verifiedRecord?.deploymentBlock:undefined;
  const rpcUrl=env.RPC_HTTP_URL??env.NEXT_PUBLIC_RPC_HTTP_URL??'http://127.0.0.1:8545';
  // Log scans need a wide eth_getLogs range (free tiers cap it at ~10 blocks); reads do not. Defaults to the main RPC.
  return {rpcUrl,logsRpcUrl:env.LOGS_RPC_HTTP_URL||rpcUrl,manifest,confirmations,
    startBlock:env.INDEXER_START_BLOCK?BigInt(env.INDEXER_START_BLOCK):firstBlock?BigInt(firstBlock):undefined,
    factory:factory?getAddress(factory):undefined,keeperEnabled,keeperPrivateKey,
    maxGasPrice:env.KEEPER_MAX_GAS_PRICE_WEI?BigInt(env.KEEPER_MAX_GAS_PRICE_WEI):undefined};
}
