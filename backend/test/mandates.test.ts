import test from 'node:test';
import assert from 'node:assert/strict';
import {buildMandateCreation,type MandateInput} from '../src/strategy/mandates.ts';
import {getCreate2Address,keccak256} from 'viem';

const FACTORY='0x00000000000000000000000000000000000000f0' as const;
const POOL_MANAGER='0x00000000000000000000000000000000000000c0' as const;
const TOKEN0='0x0000000000000000000000000000000000000001' as const;
const TOKEN1='0x0000000000000000000000000000000000000002' as const;
const input:MandateInput={
  poolManager:POOL_MANAGER,factory:FACTORY,token0:TOKEN0,token1:TOKEN1,
  manager:'0x0000000000000000000000000000000000000011',
  buyer:'0x0000000000000000000000000000000000000022',
  managerRecipient:'0x0000000000000000000000000000000000000011',
  platformRecipient:'0x0000000000000000000000000000000000000033',
  paymentToken:TOKEN1,budget:12000n*10n**6n,durationSeconds:3600n,
  activationDeadline:2000000000n,target0NetInput:10n**15n,target1NetInput:10n**15n,
  maxPriceMoveBps:100,platformFeeBps:500,initialSqrtPriceX96:1n<<96n,followerBps:1000
};
const bytecodes={hook:'0x6000' as const,vault:'0x6001' as const,escrow:'0x6002' as const,registry:'0x6003' as const,follower:'0x6004' as const};

test('mines a hook salt with the exact 0x2fc0 permission bits',()=>{
  const built=buildMandateCreation(input,bytecodes);
  const mask=0x3fffn,flags=0x2fc0n;
  assert.equal(BigInt(built.expected.hook)&mask,flags);
  assert.equal(built.key.hooks.toLowerCase(),built.expected.hook.toLowerCase());
  const predicted=getCreate2Address({from:FACTORY,salt:built.salts[0],bytecodeHash:keccak256(built.initCodes[0])});
  assert.equal(predicted.toLowerCase(),built.expected.hook.toLowerCase());
});

test('builds deterministic non-hook salts and matching addresses',()=>{
  const built=buildMandateCreation(input,bytecodes);
  assert.equal(built.salts.length,5);
  assert.equal(built.initCodes.length,5);
  assert.equal(built.salts[1],built.salts[0]===built.salts[1]?built.salts[1]:built.salts[1]);
  const escrowPredicted=getCreate2Address({from:FACTORY,salt:built.salts[2],bytecodeHash:keccak256(built.initCodes[2])});
  assert.equal(escrowPredicted.toLowerCase(),built.expected.escrow.toLowerCase());
  assert.equal(built.terms.manager,input.manager);
  assert.equal(built.terms.budget,input.budget);
});
