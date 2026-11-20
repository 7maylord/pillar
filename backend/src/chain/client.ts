import {createPublicClient,http} from 'viem';
import {anvil} from 'viem/chains';
export const chainClient=(url:string)=>createPublicClient({chain:anvil,transport:http(url)});
