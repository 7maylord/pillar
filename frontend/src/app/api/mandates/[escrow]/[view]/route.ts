import {getApi} from '../../../../../server/context.ts';
import {handle,HttpError} from '../../../../../server/api.ts';

const views=['depth','management','timeline','settlement','followers'] as const;

export const GET=(_request:Request,{params}:{params:Promise<{escrow:string;view:string}>})=>
  handle(async()=>{
    const {escrow,view}=await params;
    if(!(views as readonly string[]).includes(view))throw new HttpError(404,'Unknown mandate view');
    return (await getApi()).mandate(escrow,view as typeof views[number]);
  });
