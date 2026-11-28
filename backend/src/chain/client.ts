import {createPublicClient,defineChain,http} from 'viem';
export const chainClient=(url:string,id=31337)=>createPublicClient({
  chain:defineChain({id,name:id===31337?'Anvil':'Unichain Sepolia',nativeCurrency:{name:'Ether',symbol:'ETH',decimals:18},rpcUrls:{default:{http:[url]}}}),transport:http(url)
});
