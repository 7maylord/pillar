import type {Address,Hex} from 'viem';
export type Asset={address:Address;symbol:string;decimals:number};
export type Manifest={
  chainId:number; network:string; mock:boolean; deploymentBlock:string; deploymentBlockHash:Hex;
  factory?:Address; poolManager:Address; poolId:Hex; poolKey:{currency0:Address;currency1:Address;fee:number;tickSpacing:number;hooks:Address};
  hook:Address;vault:Address;escrow:Address;deployer:Address;lens:Address;swapRouter:Address;
  token0:Asset;token1:Asset;paymentToken:Asset;buyer:Address;manager:Address;operator:Address;platform:Address;
  metricVersion:Hex;termsHash:Hex;policyHash:Hex;initialSqrtPriceX96:string;registry?:Address;followerBook?:Address;
  compiler:string;sourceCommit:string;dependencies:unknown;transactions:Hex[];
};
export const json=(value:unknown)=>JSON.stringify(value,(_,v)=>typeof v==='bigint'?v.toString():v);
