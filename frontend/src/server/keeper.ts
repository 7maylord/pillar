import {createWalletClient,http,type PublicClient} from 'viem';
import {privateKeyToAccount} from 'viem/accounts';
import {PillarVaultAbi} from '../../abi/index.ts';
import type {Config} from './config.ts';
import type {ChainReader} from './chain/reader.ts';
import {evaluateRepair} from './strategy/planner.ts';

/**
 * One repair attempt per call, for a cron trigger. It holds no state between calls: an
 * unconfirmed transaction from the keeper key shows up as pending nonce > latest nonce, which is
 * the same signal the previous SQLite bookkeeping was approximating.
 */
export class Keeper{
  status='disabled';
  constructor(readonly client:PublicClient,readonly reader:ChainReader,readonly config:Config){
    if(config.keeperEnabled)this.status='idle';
  }
  /** Returns the repair transaction hash, or a status string when no transaction was sent. */
  async cycle():Promise<string>{
    if(!this.config.keeperEnabled)return 'disabled';
    const account=privateKeyToAccount(this.config.keeperPrivateKey!);
    const [latest,pending]=await Promise.all([
      this.client.getTransactionCount({address:account.address,blockTag:'latest'}),
      this.client.getTransactionCount({address:account.address,blockTag:'pending'})
    ]);
    if(pending>latest)return this.status='pending';
    const decision=await evaluateRepair(this.reader),plan=decision.plan;
    if(!plan)return this.status=decision.status;
    const operator=await this.client.readContract({address:this.config.manifest.vault,abi:PillarVaultAbi,functionName:'operator'});
    if(account.address.toLowerCase()!==operator.toLowerCase())throw new Error('Keeper key is not the configured operator');
    const gasPrice=await this.client.getGasPrice();
    if(this.config.maxGasPrice&&gasPrice>this.config.maxGasPrice)return this.status='gas-price';
    const {request}=await this.client.simulateContract({account,address:this.config.manifest.vault,abi:PillarVaultAbi,functionName:'rebalance',args:[plan]});
    const wallet=createWalletClient({account,chain:this.client.chain,transport:http(this.config.rpcUrl)});
    const hash=await wallet.writeContract({...request,nonce:pending});
    this.status='pending';
    return hash;
  }
}
