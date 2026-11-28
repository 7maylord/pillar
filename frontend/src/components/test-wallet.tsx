'use client';

import {useEffect,useMemo,useState} from 'react';
import {createPublicClient,createWalletClient,custom,erc20Abi,getAddress,http,parseUnits,type Address,type Hex} from 'viem';
import type {Asset} from '../../shared/types';
import {TestTokenAbi} from '../../abi/index';
import {actionError} from '../../shared/errors';
import {appChain,chainHex} from '../lib/chain';
import {short,units} from '../lib/format';

type Provider=NonNullable<Window['ethereum']>&{
  on?(event:'accountsChanged',cb:(accounts:Address[])=>void):void;
  removeListener?(event:'accountsChanged',cb:(accounts:Address[])=>void):void;
};

export function TestWallet({chainId,mock,token0,token1}:{chainId:number;mock:boolean;token0:Asset;token1:Asset}){
  const [account,setAccount]=useState<Address>();
  const [balances,setBalances]=useState<{wallet:Address;amounts:bigint[]}>();
  const [busy,setBusy]=useState(false),[status,setStatus]=useState(''),[receipt,setReceipt]=useState<Hex>();
  const [refresh,setRefresh]=useState(0),[balanceError,setBalanceError]=useState(false);
  const rpc=process.env.NEXT_PUBLIC_RPC_HTTP_URL??'http://127.0.0.1:8545';
  const chain=useMemo(()=>appChain(chainId,rpc),[chainId,rpc]);
  const client=useMemo(()=>createPublicClient({chain,transport:http(rpc)}),[chain,rpc]);
  useEffect(()=>{
    const provider=window.ethereum as Provider|undefined;
    let current=true;
    const changed=(accounts:Address[])=>{if(current){setAccount(accounts[0]);setStatus('');setReceipt(undefined);}};
    provider?.request({method:'eth_accounts'}).then(result=>changed(result as Address[])).catch(()=>{});
    provider?.on?.('accountsChanged',changed);
    return ()=>{current=false;provider?.removeListener?.('accountsChanged',changed);};
  },[]);
  useEffect(()=>{
    if(!account)return;
    let current=true;
    setBalanceError(false);
    Promise.all([token0.address,token1.address].map(address=>client.readContract({address,abi:erc20Abi,functionName:'balanceOf',args:[account]})))
      .then(amounts=>{if(current)setBalances({wallet:account,amounts});})
      .catch(()=>{if(current)setBalanceError(true);});
    return ()=>{current=false;};
  },[account,client,token0.address,token1.address,refresh]);

  async function perform(asset?:Asset){
    if(busy)return;
    setBusy(true);setStatus('');setReceipt(undefined);
    try{
      const provider=window.ethereum;
      if(!provider)throw Error('Open this page in a browser with an Ethereum wallet.');
      const accounts=await provider.request({method:'eth_requestAccounts'}) as Address[];
      if(!accounts.length)throw Error('Select a wallet account to continue.');
      if(await provider.request({method:'eth_chainId'})!==chainHex(chainId))await provider.request({method:'wallet_switchEthereumChain',params:[{chainId:chainHex(chainId)}]});
      const [selected]=await provider.request({method:'eth_accounts'}) as Address[];
      const recipient=getAddress(selected);
      setAccount(recipient);
      if(!asset)return;
      setStatus('Confirm the mint in your wallet.');
      const {request}=await client.simulateContract({account:recipient,address:asset.address,abi:TestTokenAbi,functionName:'mint',args:[recipient,parseUnits('20000',asset.decimals)]});
      const wallet=createWalletClient({chain,account:recipient,transport:custom(provider)});
      const hash=await wallet.writeContract(request);
      setStatus('Waiting for the mint to confirm…');
      const mined=await client.waitForTransactionReceipt({hash});
      if(mined.status!=='success')throw Error('The mint transaction reverted.');
      setReceipt(mined.transactionHash);setStatus('Minted 20,000 mock '+asset.symbol+' to '+short(recipient)+'.');setRefresh(n=>n+1);
    }catch(e){setStatus(actionError(e));}finally{setBusy(false);}
  }
  const mintable=mock&&(chainId===1301||chainId===31337);
  const assets=[token0,token1];
  return <div className="wallet-prep">
    <button className="wallet-connect" disabled={busy} onClick={()=>void perform()}>{account?'Connected · '+short(account):'Connect wallet'}</button>
    {chainId===31337&&mock&&<small>On Anvil, only the local token owner can mint. Other demo wallets can use their funded balances.</small>}
    <div className="token-list">{assets.map((asset,index)=><div className="token-row" key={asset.address}>
      <span className="token-icon" aria-hidden="true">{asset.symbol==='USDC'?'$':asset.symbol.slice(0,1)}</span>
      <div><strong>Mock {asset.symbol}</strong><small>{account?(balanceError?'Balance unavailable':balances?.wallet===account?'Balance '+units(balances.amounts[index],asset.decimals):'Reading balance…'):'Connect to see balance'}</small></div>
      {mintable&&<button className="ghost" disabled={!account||busy} onClick={()=>void perform(asset)}>Mint 20,000 {asset.symbol}</button>}
    </div>)}</div>
    <div className="wallet-feedback" role="status">{status} {receipt&&(chainId===1301?<a href={'https://sepolia.uniscan.xyz/tx/'+receipt}>View receipt</a>:<code>{receipt}</code>)}</div>
  </div>;
}
