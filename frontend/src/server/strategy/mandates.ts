import {randomBytes} from 'node:crypto';
import {
  concat,encodeDeployData,getAddress,getCreate2Address,keccak256,padHex,toHex,
  type Abi,type Address,type Hex
} from 'viem';
import {
  PillarHookAbi,PillarVaultAbi,ServiceEscrowAbi
} from '../../../abi/index.ts';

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

const ADDRESS_FIELDS=['token0','token1','manager','buyer','managerRecipient','platformRecipient','paymentToken'] as const;
const AMOUNT_FIELDS=['budget','durationSeconds','activationDeadline','target0NetInput','target1NetInput','initialSqrtPriceX96'] as const;
const BPS_FIELDS=['maxPriceMoveBps','platformFeeBps','followerBps'] as const;

/// @notice Validate the untrusted JSON body of the build endpoint. Amounts arrive as decimal strings.
/// The factory and PoolManager are fixed by the server and never taken from the request.
export function parseMandateInput(raw:Record<string,unknown>,factory:Address,poolManager:Address):MandateInput{
  const out:Record<string,unknown>={factory,poolManager};
  for(const key of ADDRESS_FIELDS){
    try{out[key]=getAddress(String(raw[key]));}catch{throw new Error(`${key} must be an address`);}
  }
  for(const key of AMOUNT_FIELDS){
    const value=raw[key];
    if(typeof value!=='string'&&typeof value!=='number'||!/^\d{1,78}$/.test(String(value)))throw new Error(`${key} must be a non-negative integer`);
    out[key]=BigInt(value);
  }
  for(const key of BPS_FIELDS){
    const value=raw[key];
    if(!Number.isInteger(value)||(value as number)<0||(value as number)>10_000)throw new Error(`${key} must be between 0 and 10000`);
    out[key]=value;
  }
  if(String(out.token0).toLowerCase()===String(out.token1).toLowerCase())throw new Error('token0 and token1 must differ');
  return out as MandateInput;
}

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
  const saltBase=BigInt(toHex(randomBytes(24)))<<32n;
  for(let i=0;i<MAX_SALT_ATTEMPTS;i++){
    const salt=padHex(toHex(saltBase+BigInt(i)),{size:32});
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
  const escrowAddress=getCreate2Address({from:input.factory,salt:keccak256(toHex('ESCROW')),bytecodeHash:keccak256(escrowInit)});
  return {
    creationCodes:[bytecodes.hook,bytecodes.vault,bytecodes.escrow,bytecodes.registry,bytecodes.follower] as const,
    salts:[hookSalt,keccak256(toHex('VAULT')),keccak256(toHex('ESCROW')),keccak256(toHex('REGISTRY')),keccak256(toHex('FOLLOWER'))] as const,
    key,terms,policy,price:input.initialSqrtPriceX96,followerBps:input.followerBps,
    expected:{hook:hookAddress,vault:vaultAddress,escrow:escrowAddress}
  };
}
