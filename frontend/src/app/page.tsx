import {Dashboard} from '../components/dashboard';
import {Landing} from '../components/landing';

export default async function Page({searchParams}:{searchParams:Promise<{mandate?:string}>}){
  const {mandate}=await searchParams;
  return mandate ? <Dashboard/> : <Landing/>;
}
