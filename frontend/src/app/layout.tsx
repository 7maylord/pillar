import type {Metadata} from 'next';import './globals.css';
export const metadata:Metadata={title:'Pillar | Liquidity service',description:'Measured Uniswap v4 liquidity commitments'};
export default function Layout({children}:{children:React.ReactNode}){return <html lang="en"><body>{children}</body></html>}
