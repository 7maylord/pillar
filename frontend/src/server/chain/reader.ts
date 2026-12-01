import {erc20Abi,type PublicClient} from 'viem';
import {PillarHookAbi,PillarVaultAbi,ServiceEscrowAbi,PillarLensAbi,FollowerBookAbi} from '../../../abi/index.ts';
import type {Manifest} from '../../../shared/types.ts';
export class ChainReader{
  constructor(readonly client:PublicClient,readonly manifest:Manifest){}
  async snapshot(blockNumber?:bigint){
    const sourceBlock=blockNumber??await this.client.getBlockNumber({cacheTime:0});
    const b={blockNumber:sourceBlock} as const,m=this.manifest;
    const terms=await this.client.readContract({address:m.escrow,abi:ServiceEscrowAbi,functionName:'getTerms',...b});
    const contracts=[
      {address:m.escrow,abi:ServiceEscrowAbi,functionName:'state'},
      {address:m.escrow,abi:ServiceEscrowAbi,functionName:'funded'}, {address:m.escrow,abi:ServiceEscrowAbi,functionName:'previewSettlement'},
      {address:m.hook,abi:PillarHookAbi,functionName:'getConfig'}, {address:m.hook,abi:PillarHookAbi,functionName:'getDepth'},
      {address:m.hook,abi:PillarHookAbi,functionName:'getClock'}, {address:m.hook,abi:PillarHookAbi,functionName:'getPositions'},
      {address:m.vault,abi:PillarVaultAbi,functionName:'canRebalance'}, {address:m.vault,abi:PillarVaultAbi,functionName:'operator'},
      {address:m.vault,abi:PillarVaultAbi,functionName:'lastRebalanceAt'}, {address:m.vault,abi:PillarVaultAbi,functionName:'policyHash'},
      {address:m.lens,abi:PillarLensAbi,functionName:'slot0',args:[m.poolManager,m.poolId]},
      {address:m.token0.address,abi:erc20Abi,functionName:'balanceOf',args:[m.vault]},
      {address:m.token1.address,abi:erc20Abi,functionName:'balanceOf',args:[m.vault]},
      {address:m.paymentToken.address,abi:erc20Abi,functionName:'balanceOf',args:[m.escrow]},
      {address:m.escrow,abi:ServiceEscrowAbi,functionName:'claimable',args:[terms.buyer]},
      {address:m.escrow,abi:ServiceEscrowAbi,functionName:'claimable',args:[terms.managerRecipient]},
      {address:m.escrow,abi:ServiceEscrowAbi,functionName:'claimable',args:[terms.platformRecipient]}
    ] as const;
    const results=await Promise.all(contracts.map(contract=>this.client.readContract({...contract,blockNumber:sourceBlock} as any)));
    const follower=m.followerBook?await Promise.all([
      this.client.readContract({address:m.followerBook,abi:FollowerBookAbi,functionName:'totalShares',...b}),
      this.client.readContract({address:m.followerBook,abi:FollowerBookAbi,functionName:'idle0',...b}),
      this.client.readContract({address:m.followerBook,abi:FollowerBookAbi,functionName:'idle1',...b}),
      this.client.readContract({address:m.followerBook,abi:FollowerBookAbi,functionName:'pendingYield',...b}),
      this.client.readContract({address:m.followerBook,abi:FollowerBookAbi,functionName:'capacity',...b})
    ] as const):undefined;
    const [state,funded,settlement,config,depth,clock,positions,readiness,operator,lastRebalanceAt,policyHash,slot0,idle0,idle1,escrowBalance,buyerClaim,managerClaim,platformClaim]=results;
    const block=await this.client.getBlock({blockNumber:sourceBlock});
    const lifecycle=Number(state),provisional=!([3,4,5].includes(lifecycle));
    return {chainId:m.chainId,sourceBlock,sourceBlockHash:block.hash,sourceTimestamp:block.timestamp,provisional,
      network:m.network,mock:m.mock,followerActions:Boolean(m.factory&&m.deployer.toLowerCase()===m.factory.toLowerCase()),poolKey:m.poolKey,addresses:{lens:m.lens,swapRouter:m.swapRouter,followerBook:m.followerBook,hook:m.hook,vault:m.vault,escrow:m.escrow,poolManager:m.poolManager},assets:{token0:m.token0,token1:m.token1,payment:m.paymentToken},
      codeVersion:{compiler:m.compiler,sourceCommit:m.sourceCommit,termsHash:m.termsHash,policyHash:m.policyHash},terms,state:lifecycle,funded,settlement,config,depth,clock,positions,readiness,operator,lastRebalanceAt,policyHash,slot0,
      balances:{idle0,idle1,escrow:escrowBalance},claims:{buyer:buyerClaim,manager:managerClaim,platform:platformClaim},
      follower:follower?{shares:follower[0],idle0:follower[1],idle1:follower[2],pendingYield:follower[3],capacity:follower[4]}:undefined};
  }
}
