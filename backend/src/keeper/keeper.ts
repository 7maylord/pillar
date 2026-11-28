import {mkdirSync} from 'node:fs';import {dirname} from 'node:path';import {DatabaseSync} from 'node:sqlite';
import {createWalletClient,http,TransactionReceiptNotFoundError,type PublicClient} from 'viem';import {privateKeyToAccount} from 'viem/accounts';
import {PillarVaultAbi} from '../../abi/index.ts';import type {Config} from '../config.ts';import type {ChainReader} from '../chain/reader.ts';import {evaluateRepair} from '../strategy/planner.ts';
export class Keeper{
  readonly db:DatabaseSync;status='disabled';
  constructor(readonly client:PublicClient,readonly reader:ChainReader,readonly config:Config){
    if(config.dbPath!==':memory:')mkdirSync(dirname(config.dbPath),{recursive:true});this.db=new DatabaseSync(config.dbPath);
    this.db.exec('CREATE TABLE IF NOT EXISTS keeper_pending(vault TEXT PRIMARY KEY,tx_hash TEXT NOT NULL,plan_nonce TEXT NOT NULL,tx_nonce INTEGER NOT NULL,status TEXT NOT NULL)');
    if(config.keeperEnabled)this.status='idle';
  }
  async cycle(){if(!this.config.keeperEnabled)return 'disabled';if(await this.resolvePending())return this.status='pending';
    const decision=await evaluateRepair(this.reader),plan=decision.plan;if(!plan)return this.status=decision.status;
    const account=privateKeyToAccount(this.config.keeperPrivateKey!);if(account.address.toLowerCase()!==(await this.client.readContract({address:this.config.manifest.vault,abi:PillarVaultAbi,functionName:'operator'})).toLowerCase())throw new Error('Keeper key is not the configured operator');
    const gasPrice=await this.client.getGasPrice();if(this.config.maxGasPrice&&gasPrice>this.config.maxGasPrice)return this.status='gas-price';
    const {request}=await this.client.simulateContract({account,address:this.config.manifest.vault,abi:PillarVaultAbi,functionName:'rebalance',args:[plan]});
    const txNonce=await this.client.getTransactionCount({address:account.address,blockTag:'pending'});const wallet=createWalletClient({account,chain:this.client.chain,transport:http(this.config.rpcUrl)});
    const hash=await wallet.writeContract(request);this.db.prepare('INSERT OR REPLACE INTO keeper_pending VALUES(?,?,?,?,?)').run(this.config.manifest.vault,hash,plan.nonce.toString(),txNonce,'pending');
    this.status='pending';return hash;
  }
  async resolvePending(){const row=this.db.prepare('SELECT * FROM keeper_pending WHERE vault=? AND status=?').get(this.config.manifest.vault,'pending') as any;if(!row)return false;
    try{const receipt=await this.client.getTransactionReceipt({hash:row.tx_hash});this.db.prepare('UPDATE keeper_pending SET status=? WHERE vault=?').run(receipt.status,this.config.manifest.vault);this.status=receipt.status;return false;
    }catch(e){if(!(e instanceof TransactionReceiptNotFoundError))throw e;}
    const account=privateKeyToAccount(this.config.keeperPrivateKey!);const current=await this.client.getTransactionCount({address:account.address});
    if(current>row.tx_nonce){this.db.prepare('UPDATE keeper_pending SET status=? WHERE vault=?').run('replaced',this.config.manifest.vault);this.status='replaced';return false;}
    return true;
  }
  close(){this.db.close();}
}
