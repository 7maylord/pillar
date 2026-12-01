import {getAddress} from '../../frontend/vendor/viem.ts';
import {assertLocal,artifact,manifest,publicClient} from './local.ts';
await assertLocal();const m=await manifest();if(m.chainId!==31337||!m.mock)throw new Error('Expected local mock manifest');
for(const address of [m.poolManager,m.hook,m.vault,m.escrow,m.deployer,m.lens,m.swapRouter,m.token0.address,m.token1.address]){
  getAddress(address);if((await publicClient.getBytecode({address}))==='0x')throw new Error(`Missing code: ${address}`);
}
const hook=await artifact('PillarHook'),vault=await artifact('PillarVault'),escrow=await artifact('ServiceEscrow');
const [boundVault,boundEscrow,hookPool,termsHash,policyHash,operator]=await Promise.all([
  publicClient.readContract({address:m.hook,abi:hook.abi,functionName:'vault'}),publicClient.readContract({address:m.hook,abi:hook.abi,functionName:'escrow'}),
  publicClient.readContract({address:m.hook,abi:hook.abi,functionName:'poolId'}),publicClient.readContract({address:m.escrow,abi:escrow.abi,functionName:'termsHash'}),
  publicClient.readContract({address:m.vault,abi:vault.abi,functionName:'policyHash'}),publicClient.readContract({address:m.vault,abi:vault.abi,functionName:'operator'})]);
if(String(boundVault).toLowerCase()!==m.vault.toLowerCase()||String(boundEscrow).toLowerCase()!==m.escrow.toLowerCase()||hookPool!==m.poolId||termsHash!==m.termsHash||policyHash!==m.policyHash||String(operator).toLowerCase()!==m.operator.toLowerCase())throw new Error('Manifest does not match chain');
if((BigInt(m.hook)&0x3fffn)!==0x2fc0n)throw new Error('Hook permission mask mismatch');
console.log(`Verified Pillar manifest at block ${await publicClient.getBlockNumber()}`);
