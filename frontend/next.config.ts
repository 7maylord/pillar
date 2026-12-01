import type {NextConfig} from 'next';
// This app signs real wallet transactions, so it must never be framed by another site.
const headers=[{key:'X-Frame-Options',value:'DENY'},{key:'Content-Security-Policy',value:"frame-ancestors 'none'"},
  {key:'X-Content-Type-Options',value:'nosniff'},{key:'Referrer-Policy',value:'strict-origin-when-cross-origin'}];
const config:NextConfig={async headers(){return [{source:'/:path*',headers}];}};
export default config;
