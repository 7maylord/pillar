import test from 'node:test';import assert from 'node:assert/strict';
import {loadConfig} from '../src/server/config.ts';
const base={CHAIN_ID:'1301',RPC_HTTP_URL:'https://reads.example'} as any;
test('log scans use their own RPC when set and the main RPC otherwise',()=>{
  assert.equal(loadConfig(base).logsRpcUrl,'https://reads.example');
  assert.equal(loadConfig({...base,LOGS_RPC_HTTP_URL:''}).logsRpcUrl,'https://reads.example','an empty value falls back');
  assert.equal(loadConfig({...base,LOGS_RPC_HTTP_URL:'https://logs.example'}).logsRpcUrl,'https://logs.example');
  assert.equal(loadConfig(base).rpcUrl,'https://reads.example','reads never move to the logs RPC');
});
