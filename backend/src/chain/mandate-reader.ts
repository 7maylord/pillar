import {erc20Abi,getAddress,type Address} from 'viem';
import {PillarHookAbi,ServiceEscrowAbi,PillarVaultAbi} from '../../abi/index.ts';
import {ChainReader} from './reader.ts';
import type {Indexer} from '../indexer/indexer.ts';

export async function mandateReader(base:ChainReader,row:ReturnType<Indexer['factoryMandates']>[number],factory:Address){
  const escrow=getAddress(row.escrow);
  const client=base.client;
  const [config,terms,termsHash,policyHash]=await Promise.all([
    client.readContract({address:row.hook,abi:PillarHookAbi,functionName:'getConfig'}),
    client.readContract({address:escrow,abi:ServiceEscrowAbi,functionName:'getTerms'}),
    client.readContract({address:escrow,abi:ServiceEscrowAbi,functionName:'termsHash'}),
    client.readContract({address:row.vault,abi:PillarVaultAbi,functionName:'policyHash'})
  ]);
  const asset=async(address:Address)=>{
    const [symbol,decimals]=await Promise.all([
      client.readContract({address,abi:erc20Abi,functionName:'symbol'}),
      client.readContract({address,abi:erc20Abi,functionName:'decimals'})
    ]);
    return {address,symbol,decimals};
  };
  const [token0,token1]=await Promise.all([asset(config.currency0),asset(config.currency1)]);
  const m=base.manifest;
  return new ChainReader(client,{...m,...row,factory,deployer:factory,escrow,token0,token1,paymentToken:terms.paymentToken.toLowerCase()===token0.address.toLowerCase()?token0:token1,
    mock:m.mock&&[m.token0.address,m.token1.address].every(a=>[token0.address,token1.address].some(b=>a.toLowerCase()===b.toLowerCase())),
    poolKey:{currency0:token0.address,currency1:token1.address,fee:config.fee,tickSpacing:config.tickSpacing,hooks:row.hook},
    buyer:terms.buyer,manager:terms.manager,platform:terms.platformRecipient,termsHash,policyHash,metricVersion:terms.metricVersion,
    initialSqrtPriceX96:String(config.initialSqrtPriceX96),deploymentBlock:String(row.blockNumber)});
}
