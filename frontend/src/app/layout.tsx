import type {Metadata} from 'next';import './globals.css';import {Toaster} from 'sonner';
export const metadata:Metadata={title:'Pillar | Liquidity service',description:'Measured Uniswap v4 liquidity commitments'};
export default function Layout({children}:{children:React.ReactNode}){return <html lang="en"><body>{children}<Toaster theme="dark" richColors closeButton position="top-center"/></body></html>}
