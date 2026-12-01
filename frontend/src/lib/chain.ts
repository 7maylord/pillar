import {foundry,type Chain} from 'viem/chains';

export function appChain(chainId:number,rpcUrl:string):Chain{
  if(chainId===31337)return foundry;
  if(chainId===1301)return {id:1301,name:'Unichain Sepolia',nativeCurrency:{name:'Ether',symbol:'ETH',decimals:18},
    rpcUrls:{default:{http:[rpcUrl]}},blockExplorers:{default:{name:'Uniscan',url:'https://sepolia.uniscan.xyz'}}} as Chain;
  return {id:chainId,name:`Chain ${chainId}`,nativeCurrency:{name:'Ether',symbol:'ETH',decimals:18},
    rpcUrls:{default:{http:[rpcUrl]}}} as Chain;
}

export function chainHex(chainId:number):string{return `0x${chainId.toString(16)}`;}

type Eip1193={request(args:{method:string;params?:unknown[]}):Promise<unknown>};
/** Switches the wallet to `chain`, adding it first when the wallet has never seen it (EIP-3085, code 4902). */
export async function ensureChain(provider:Eip1193,chain:Chain){
  const chainId=chainHex(chain.id);
  if(await provider.request({method:'eth_chainId'})===chainId)return;
  try{await provider.request({method:'wallet_switchEthereumChain',params:[{chainId}]});}
  catch(error){
    const e=error as {code?:number;data?:{originalError?:{code?:number}}};
    if(e.code!==4902&&e.data?.originalError?.code!==4902)throw error;
    await provider.request({method:'wallet_addEthereumChain',params:[{chainId,chainName:chain.name,nativeCurrency:chain.nativeCurrency,
      rpcUrls:chain.rpcUrls.default.http,...(chain.blockExplorers?{blockExplorerUrls:[chain.blockExplorers.default.url]}:{})}]});
  }
}
