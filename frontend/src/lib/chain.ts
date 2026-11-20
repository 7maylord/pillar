import {foundry,type Chain} from 'viem/chains';

export function appChain(chainId:number,rpcUrl:string):Chain{
  if(chainId===31337)return foundry;
  if(chainId===1301)return {id:1301,name:'Unichain Sepolia',nativeCurrency:{name:'Ether',symbol:'ETH',decimals:18},
    rpcUrls:{default:{http:[rpcUrl]}},blockExplorers:{default:{name:'Uniscan',url:'https://sepolia.uniscan.xyz'}}} as Chain;
  return {id:chainId,name:`Chain ${chainId}`,nativeCurrency:{name:'Ether',symbol:'ETH',decimals:18},
    rpcUrls:{default:{http:[rpcUrl]}}} as Chain;
}

export function chainHex(chainId:number):string{return `0x${chainId.toString(16)}`;}
