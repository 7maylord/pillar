'use client';
import {useState} from 'react';import {createPublicClient,createWalletClient,custom,erc20Abi,http,parseUnits,type Address} from 'viem';
import {PillarVaultAbi,ServiceEscrowAbi} from '../../abi/index';
import {appChain,chainHex} from '../lib/chain';
import {actionError} from '../../shared/errors';
import {lifecycleTiming} from '../../shared/lifecycle';
declare global{interface Window{ethereum?:{request(args:{method:string;params?:unknown[]}):Promise<unknown>}}}
type Props={snapshot:any;refresh:()=>void};
export function Actions({snapshot:s,refresh}:Props){const [account,setAccount]=useState<Address>();const [status,setStatus]=useState('');
  const [amount0,setAmount0]=useState('0'),[amount1,setAmount1]=useState('0'),[nextOperator,setNextOperator]=useState('');
  const rpc=process.env.NEXT_PUBLIC_RPC_HTTP_URL??'http://127.0.0.1:8545',chain=appChain(Number(s.chainId),rpc),target=chainHex(Number(s.chainId));
  const connect=async()=>{if(!window.ethereum)throw new Error('Install an injected wallet');const [a]=await window.ethereum.request({method:'eth_requestAccounts'}) as Address[];const current=await window.ethereum.request({method:'eth_chainId'});if(current!==target)await window.ethereum.request({method:'wallet_switchEthereumChain',params:[{chainId:target}]});setAccount(a);return a;};
  const send=async(address:Address,abi:any,functionName:string,args:any[]=[])=>{try{setStatus('Waiting for wallet…');const a=account??await connect();const wallet=createWalletClient({account:a,chain,transport:custom(window.ethereum!)});const client=createPublicClient({chain,transport:http(rpc)});const {request}=await client.simulateContract({account:a,address,abi,functionName,args});const hash=await wallet.writeContract(request);let confirmed=hash;setStatus('Pending confirmation…');const receipt=await client.waitForTransactionReceipt({hash,onReplaced:r=>{confirmed=r.transaction.hash;setStatus(`Transaction ${r.reason}: ${confirmed.slice(0,10)}…`);}});if(receipt.status!=='success')throw new Error('Transaction failed');setStatus(`Confirmed ${confirmed.slice(0,10)}…`);refresh();}catch(e){setStatus(actionError(e));}};
  const role=account?.toLowerCase()===s.terms.manager.toLowerCase()?'manager':account?.toLowerCase()===s.terms.buyer.toLowerCase()?'buyer':'viewer';
  const timing=lifecycleTiming(s.state,s.terms.activationDeadline,s.clock[0].endTime,s.sourceTimestamp);
  const amounts=()=>[parseUnits(amount0||'0',s.assets.token0.decimals),parseUnits(amount1||'0',s.assets.token1.decimals)];
  const withAmounts=(action:(values:bigint[])=>void)=>{try{action(amounts());}catch{setStatus('Enter valid non-negative token amounts');}};
  return <section className="panel actions" aria-labelledby="actions-title"><div className="section-head"><div><span className="eyebrow">Wallet controls</span><h2 id="actions-title">Authorized actions</h2></div><button className="ghost" onClick={()=>connect().catch(e=>setStatus(e.message))}>{account?`${account.slice(0,6)}…${account.slice(-4)}`:'Connect wallet'}</button></div>
    <p className="muted">Connected role: {role}. Approval and funding are separate confirmations.</p><div className="action-grid">
      <button disabled={role!=='buyer'||!timing.fundingOpen} onClick={async()=>{await send(s.assets.payment.address,erc20Abi,'approve',[s.addresses.escrow,BigInt(s.terms.budget)]);}}>1. Approve budget</button>
      <button disabled={role!=='buyer'||!timing.fundingOpen} onClick={()=>send(s.addresses.escrow,ServiceEscrowAbi,'fund')}>2. Fund mandate</button>
      <button disabled={role!=='buyer'||![0,1].includes(s.state)} onClick={()=>send(s.addresses.escrow,ServiceEscrowAbi,'cancelBeforeActivation')}>Cancel before activation</button>
      <button disabled={!timing.canExpire} onClick={()=>send(s.addresses.escrow,ServiceEscrowAbi,'expireUnactivated')}>Expire unactivated</button>
      <button disabled={role!=='manager'||!timing.activationOpen} onClick={()=>send(s.addresses.escrow,ServiceEscrowAbi,'activate')}>Activate</button>
      <button disabled={role!=='manager'||!timing.canTerminate} onClick={()=>send(s.addresses.escrow,ServiceEscrowAbi,'terminateEarly')}>Terminate early</button>
      <button disabled={!timing.canFinalize} onClick={()=>send(s.addresses.escrow,ServiceEscrowAbi,'finalize')}>Finalize</button>
      <button disabled={![3,4,5].includes(s.state)||BigInt(s.claims.manager)===0n} onClick={()=>send(s.addresses.escrow,ServiceEscrowAbi,'claimFor',[s.terms.managerRecipient])}>Claim manager recipient</button>
      <button disabled={![3,4,5].includes(s.state)||BigInt(s.claims.platform)===0n} onClick={()=>send(s.addresses.escrow,ServiceEscrowAbi,'claimFor',[s.terms.platformRecipient])}>Claim platform recipient</button>
      <button disabled={![3,4,5].includes(s.state)||BigInt(s.claims.buyer)===0n} onClick={()=>send(s.addresses.escrow,ServiceEscrowAbi,'claimFor',[s.terms.buyer])}>Claim buyer refund</button>
      <button disabled={role!=='manager'} onClick={()=>send(s.addresses.vault,PillarVaultAbi,'collectFees')}>Collect fees to vault</button>
    </div>{role==='manager'&&<div className="manager-controls">
      <div className="control"><label>{s.assets.token0.symbol} amount<input inputMode="decimal" value={amount0} onChange={e=>setAmount0(e.target.value)}/></label><label>{s.assets.token1.symbol} amount<input inputMode="decimal" value={amount1} onChange={e=>setAmount1(e.target.value)}/></label><div className="action-grid"><button onClick={()=>withAmounts(a=>void send(s.assets.token0.address,erc20Abi,'approve',[s.addresses.vault,a[0]]))}>Approve {s.assets.token0.symbol}</button><button onClick={()=>withAmounts(a=>void send(s.assets.token1.address,erc20Abi,'approve',[s.addresses.vault,a[1]]))}>Approve {s.assets.token1.symbol}</button><button onClick={()=>withAmounts(a=>void send(s.addresses.vault,PillarVaultAbi,'deposit',a))}>Deposit</button><button onClick={()=>withAmounts(a=>void send(s.addresses.vault,PillarVaultAbi,'withdraw',a))}>Withdraw</button><button onClick={()=>send(s.addresses.vault,PillarVaultAbi,'unwind')}>Unwind positions</button></div></div>
      <div className="control"><label>Replacement operator<input placeholder="0x…; zero address disables" value={nextOperator} onChange={e=>setNextOperator(e.target.value)}/></label><button disabled={!/^0x[0-9a-fA-F]{40}$/.test(nextOperator)} onClick={()=>send(s.addresses.vault,PillarVaultAbi,'setOperator',[nextOperator])}>Set operator</button></div>
    </div>}<p className="tx-status" aria-live="polite">{status}</p></section>}
