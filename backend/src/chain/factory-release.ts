import {readFileSync} from 'node:fs';
import {keccak256,isAddressEqual,type Address,type Hex,type PublicClient} from 'viem';
import {PillarFactoryAbi} from '../../abi/index.ts';
import {fromRoot} from '../paths.ts';

const components = ['PillarHook','PillarVault','ServiceEscrow','CuratorRegistry','FollowerBook'] as const;

function artifact(name:string):{bytecode:{object:Hex};deployedBytecode:{object:Hex}} {
  return JSON.parse(readFileSync(fromRoot(`contracts/out/${name}.sol/${name}.json`),'utf8'));
}

export function factoryRelease() {
  const codes = components.map(name=>artifact(name).bytecode.object);
  const [hook,vault,escrow,registry,follower] = codes;
  return {
    bytecodes:{hook,vault,escrow,registry,follower},
    hashes:codes.map(code=>keccak256(code)) as [Hex,Hex,Hex,Hex,Hex],
    runtimeHash:keccak256(artifact('PillarFactory').deployedBytecode.object)
  };
}

export async function verifyFactory(client:PublicClient,address:Address,chainId:number,poolManager:Address,release:ReturnType<typeof factoryRelease>) {
  if (await client.getChainId()!==chainId) throw new Error('Factory RPC differs from the configured chain');
  const code = await client.getBytecode({address});
  if (!code || keccak256(code)!==release.runtimeHash) throw new Error('Factory runtime differs from this Pillar release');
  const pinnedManager = await client.readContract({address,abi:PillarFactoryAbi,functionName:'poolManager'});
  if (!isAddressEqual(pinnedManager,poolManager)) throw new Error('Factory PoolManager differs from the chain configuration');
  const hashes = await Promise.all(release.hashes.map((_,i)=>client.readContract({
    address,abi:PillarFactoryAbi,functionName:'approvedCreationCodeHashes',args:[BigInt(i)]
  })));
  if (hashes.some((hash,i)=>hash!==release.hashes[i])) throw new Error('Factory component approvals differ from this Pillar release');
}
