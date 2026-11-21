import {
  concat,encodeDeployData,getCreate2Address,keccak256,padHex,toHex,
  type Abi,type Address,type Hex
} from 'viem';
import {
  PillarHookAbi,PillarVaultAbi,ServiceEscrowAbi,CuratorRegistryAbi,FollowerBookAbi,PillarFactoryAbi
} from '../../abi/index.ts';

export type MandateInput={
  poolManager:Address;
  factory:Address;
  token0:Address;
  token1:Address;
  manager:Address;
  buyer:Address;
  managerRecipient:Address;
  platformRecipient:Address;
  paymentToken:Address;
  budget:bigint;
  durationSeconds:bigint;
  activationDeadline:bigint;
  target0NetInput:bigint;
  target1NetInput:bigint;
  maxPriceMoveBps:number;
  platformFeeBps:number;
  initialSqrtPriceX96:bigint;
  followerBps:number;
};

const FLAGS=0x2fc0n;
const MASK=0x3fffn;
const MAX_SALT_ATTEMPTS=400_000;

/// @notice Build CREATE2 init codes and mine a hook salt for a new mandate.
export function buildMandateCreation(input:MandateInput,bytecodes:{
  hook:Hex;vault:Hex;escrow:Hex;registry:Hex;follower:Hex;
}){
  const fee=3000,tickSpacing=60;
  const [t0,t1]=BigInt(input.token0)<BigInt(input.token1)?[input.token0,input.token1]:[input.token1,input.token0];
  const config={currency0:t0,currency1:t1,fee,tickSpacing,initialSqrtPriceX96:input.initialSqrtPriceX96,
    target0NetInput:input.target0NetInput,target1NetInput:input.target1NetInput,
    maxPriceMoveBps:input.maxPriceMoveBps,durationSeconds:input.durationSeconds};
  const hookInit=encodeDeployData({abi:PillarHookAbi as Abi,bytecode:bytecodes.hook,args:[input.poolManager,input.factory,config]});
  const initHash=keccak256(hookInit);
  let hookSalt:Hex='0x'+'00'.repeat(32) as Hex,hookAddress:Address=input.factory;
  for(let i=0;i<MAX_SALT_ATTEMPTS;i++){
    const salt=padHex(toHex(i),{size:32});
    const candidate=getCreate2Address({from:input.factory,salt,bytecodeHash:initHash});
    if((BigInt(candidate)&MASK)===FLAGS){hookSalt=salt;hookAddress=candidate;break;}
  }
  if(hookAddress.toLowerCase()===input.factory.toLowerCase())throw new Error('Could not mine hook permissions');
  const key={currency0:t0,currency1:t1,fee,tickSpacing,hooks:hookAddress};
  const poolId=keccak256(concat([padHex(t0,{size:32}),padHex(t1,{size:32}),padHex(toHex(fee),{size:32}),padHex(toHex(tickSpacing),{size:32}),padHex(hookAddress,{size:32})]));
  const metricVersion=keccak256(toHex('POOL_RELATIVE_NET_INPUT_V1'));
  const terms={buyer:input.buyer,manager:input.manager,managerRecipient:input.managerRecipient,
    platformRecipient:input.platformRecipient,paymentToken:input.paymentToken,budget:input.budget,
    durationSeconds:input.durationSeconds,activationDeadline:input.activationDeadline,
    target0NetInput:input.target0NetInput,target1NetInput:input.target1NetInput,
    maxPriceMoveBps:input.maxPriceMoveBps,platformFeeBps:input.platformFeeBps,metricVersion,poolId};
  const policy={minWidth:240,maxWidth:12000,maxCenterShift:600,maxTickDrift:60,cooldown:60,
    maxPlanLifetime:60,maxFractionMoved:10000,approvedPool:poolId,version:1};
  const vaultInit=encodeDeployData({abi:PillarVaultAbi as Abi,bytecode:bytecodes.vault,args:[input.poolManager,hookAddress,input.manager,input.factory,policy]});
  const vaultAddress=getCreate2Address({from:input.factory,salt:padHex(keccak256(toHex('VAULT')),{size:32}),bytecodeHash:keccak256(vaultInit)});
  const escrowInit=encodeDeployData({abi:ServiceEscrowAbi as Abi,bytecode:bytecodes.escrow,args:[terms,hookAddress,vaultAddress,input.factory]});
  const registryInit=encodeDeployData({abi:CuratorRegistryAbi as Abi,bytecode:bytecodes.registry,args:[getCreate2Address({from:input.factory,salt:padHex(keccak256(toHex('ESCROW')),{size:32}),bytecodeHash:keccak256(escrowInit)})]});
  const followerInit=encodeDeployData({abi:FollowerBookAbi as Abi,bytecode:bytecodes.follower,args:[t0,t1,getCreate2Address({from:input.factory,salt:padHex(keccak256(toHex('ESCROW')),{size:32}),bytecodeHash:keccak256(escrowInit)})]});
  return {
    initCodes:[hookInit,vaultInit,escrowInit,registryInit,followerInit] as [Hex,Hex,Hex,Hex,Hex],
    salts:[hookSalt,padHex(keccak256(toHex('VAULT')),{size:32}),padHex(keccak256(toHex('ESCROW')),{size:32}),
      padHex(keccak256(toHex('REGISTRY')),{size:32}),padHex(keccak256(toHex('FOLLOWER')),{size:32})] as [Hex,Hex,Hex,Hex,Hex],
    key,terms,expected:{hook:hookAddress,vault:vaultAddress,escrow:getCreate2Address({from:input.factory,salt:padHex(keccak256(toHex('ESCROW')),{size:32}),bytecodeHash:keccak256(escrowInit)})},
    factoryAbi:PillarFactoryAbi
  };
}
