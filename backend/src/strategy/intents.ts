import type {Address} from 'viem';

export type Target = {lower:number; upper:number; liquidity:bigint};
export type RebalancePlan = {
  nonce:bigint;
  deadline:bigint;
  expectedTick:number;
  maxTickDrift:number;
  targets:Target[];
  maxAmount0:bigint;
  maxAmount1:bigint;
  minIdle0:bigint;
  minIdle1:bigint;
};

/// @notice Builds the EIP-712 payload that PillarVault.rebalanceWithSignature verifies.
/// The domain version must match the vault's active policy version.
export function rebalanceIntentTypedData(params:{
  chainId:number;
  vault:Address;
  version:number;
  plan:RebalancePlan;
}){
  return {
    domain:{name:'PillarVault',version:String(params.version),chainId:params.chainId,verifyingContract:params.vault} as const,
    types:{
      RebalancePlan:[
        {name:'nonce',type:'uint256'},
        {name:'deadline',type:'uint64'},
        {name:'expectedTick',type:'int24'},
        {name:'maxTickDrift',type:'uint24'},
        {name:'targets',type:'Target[]'},
        {name:'maxAmount0',type:'uint256'},
        {name:'maxAmount1',type:'uint256'},
        {name:'minIdle0',type:'uint256'},
        {name:'minIdle1',type:'uint256'}
      ],
      Target:[
        {name:'lower',type:'int24'},
        {name:'upper',type:'int24'},
        {name:'liquidity',type:'uint128'}
      ]
    } as const,
    primaryType:'RebalancePlan' as const,
    message:params.plan
  };
}
