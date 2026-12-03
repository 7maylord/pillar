"use client";
import { useState } from "react";
import {
  createPublicClient,
  createWalletClient,
  custom,
  http,
  getAddress,
  parseEventLogs,
  parseUnits,
  type Address,
} from "viem";
import { toast } from "sonner";
import { PillarFactoryAbi } from "../../abi/index";
import { json } from "../../shared/types";
import { actionError } from "../../shared/errors";
import { appChain, ensureChain } from "../lib/chain";
import { sqrt, Q96 } from "../../shared/math";
import { short } from "../lib/format";

const API = "/api";
// Unichain Sepolia applies EIP-7825 to ordinary wallet transactions.
const SEPOLIA_TRANSACTION_GAS_CAP = 2n ** 24n;
const CORE_GAS_LIMIT = 16_500_000n;
const SUPPORT_GAS_LIMIT = 3_000_000n;
const GAS_TIP_LIMIT = "16,000,000";
declare global {
  interface Window {
    ethereum?: {
      request(args: { method: string; params?: unknown[] }): Promise<unknown>;
    };
  }
}

export function CreateMandate({
  chainId,
  factory,
  tokens,
  payment,
  platform,
  onCreated,
}: {
  chainId: number;
  factory: Address | null;
  tokens: readonly { address: Address; symbol: string; decimals: number }[];
  payment: { address: Address; symbol: string; decimals: number };
  platform: Address;
  onCreated: (escrow: Address) => void;
}) {
  const [open, setOpen] = useState(false),
    [status, setStatus] = useState(""),
    [submitting, setSubmitting] = useState(false);
  const [buyer, setBuyer] = useState(""),
    [price, setPrice] = useState("1"),
    [target0, setTarget0] = useState("1"),
    [target1, setTarget1] = useState("1");
  const [budget, setBudget] = useState("12000"),
    [duration, setDuration] = useState("180"),
    [activationWindow, setActivationWindow] = useState("86400");
  const rpc =
    process.env.NEXT_PUBLIC_RPC_HTTP_URL ??
    "https://unichain-sepolia-rpc.publicnode.com";
  const chain = appChain(chainId, rpc);
  const [pending, setPending] = useState<{
    mandateId: bigint;
    escrow: Address;
    built: any;
  }>();
  const connect = async () => {
    if (!window.ethereum) throw new Error("Install an injected wallet");
    const [a] = (await window.ethereum.request({
      method: "eth_requestAccounts",
    })) as Address[];
    await ensureChain(window.ethereum, chain);
    return a;
  };
  const same = (x: unknown, y: unknown) =>
    String(x).toLowerCase() === String(y).toLowerCase();
  // The setup service only prepares calldata, but the wallet signs it. Refuse anything that differs from what was asked.
  const verifyBuilt = (built: any, input: Record<string, any>) => {
    const t = built?.terms,
      k = built?.key;
    const ok =
      t &&
      k &&
      same(t.manager, input.manager) &&
      same(t.buyer, input.buyer) &&
      same(t.managerRecipient, input.managerRecipient) &&
      same(t.platformRecipient, input.platformRecipient) &&
      same(t.paymentToken, input.paymentToken) &&
      same(t.budget, input.budget) &&
      same(t.durationSeconds, input.durationSeconds) &&
      same(t.activationDeadline, input.activationDeadline) &&
      same(t.target0NetInput, input.target0NetInput) &&
      same(t.target1NetInput, input.target1NetInput) &&
      Number(t.maxPriceMoveBps) === input.maxPriceMoveBps &&
      Number(t.platformFeeBps) === input.platformFeeBps &&
      same(k.currency0, input.token0) &&
      same(k.currency1, input.token1) &&
      same(built.price, input.initialSqrtPriceX96) &&
      Number(built.followerBps) === input.followerBps &&
      built.creationCodes?.length === 5 &&
      built.salts?.length === 5;
    if (!ok)
      throw new Error(
        "The setup service returned terms that differ from your request. Nothing was sent.",
      );
  };
  const positive = (label: string, value: string) => {
    if (!/^\d*\.?\d+$/.test(value) || Number(value) <= 0)
      throw new Error(`${label} must be a positive number.`);
  };

  const submit = async () => {
    if (submitting) return;
    setSubmitting(true);
    let stage = pending;
    try {
      if (!factory) throw new Error("No factory is configured");
      if (tokens.length !== 2) throw new Error("Two pool tokens are required");
      const a = await connect();
      const publicClient = createPublicClient({ chain, transport: http(rpc) });
      const block = await publicClient.getBlock();
      const wallet = createWalletClient({
        account: a,
        chain,
        transport: custom(window.ethereum!),
      });
      const limit =
        chainId === 1301 && SEPOLIA_TRANSACTION_GAS_CAP < block.gasLimit
          ? SEPOLIA_TRANSACTION_GAS_CAP
          : block.gasLimit;
      const sendCapped = async (call: any, label: string, gasLimit: bigint) => {
        const gas = await publicClient.estimateContractGas(call);
        if (gas > gasLimit)
          throw new Error(
            `${label} needs ${gas.toLocaleString()} gas; the fixed wallet limit is ${gasLimit.toLocaleString()}.`,
          );
        if (gasLimit >= limit)
          throw new Error(
            `${label} gas limit must remain below the chain cap of ${limit.toLocaleString()}.`,
          );
        const { request } = await publicClient.simulateContract({
          ...call,
          gas: gasLimit,
        });
        setStatus(
          `Confirm in your wallet: ${label} (gas limit ${gasLimit.toLocaleString()}).`,
        );
        const hash = await wallet.writeContract(request);
        setStatus(`Pending ${label}: ${hash.slice(0, 10)}…`);
        const receipt = await publicClient.waitForTransactionReceipt({ hash });
        if (receipt.status !== "success")
          throw new Error(`${label} transaction failed`);
        return receipt;
      };
      if (!stage) {
        positive("Budget", budget);
        positive("Price", price);
        positive("Depth target " + tokens[0].symbol, target0);
        positive("Depth target " + tokens[1].symbol, target1);
        if (
          !/^\d+$/.test(duration) ||
          Number(duration) < 60 ||
          Number(duration) > 2_592_000
        )
          throw new Error(
            "Service duration must be between 60 and 2,592,000 seconds.",
          );
        if (!/^\d+$/.test(activationWindow) || Number(activationWindow) < 60)
          throw new Error("Activation window must be at least 60 seconds.");
        const buyerAddress = buyer ? getAddress(buyer) : a;
        setStatus("Mining hook address…");
        const now = Number(block.timestamp);
        const [t0, t1] =
          BigInt(tokens[0].address) < BigInt(tokens[1].address)
            ? [tokens[0], tokens[1]]
            : [tokens[1], tokens[0]];
        const rawPrice = sqrt(
          (parseUnits(price, 18) * 10n ** BigInt(t1.decimals) * Q96 * Q96) /
            (10n ** 18n * 10n ** BigInt(t0.decimals)),
        );
        const input = {
          token0: t0.address,
          token1: t1.address,
          manager: a,
          buyer: buyerAddress,
          managerRecipient: a,
          platformRecipient: platform,
          paymentToken: payment.address,
          budget: parseUnits(budget, payment.decimals),
          durationSeconds: BigInt(duration),
          activationDeadline: BigInt(now + Number(activationWindow)),
          target0NetInput: parseUnits(target0, t0.decimals),
          target1NetInput: parseUnits(target1, t1.decimals),
          maxPriceMoveBps: 100,
          platformFeeBps: 500,
          initialSqrtPriceX96: rawPrice,
          followerBps: 1000,
        };
        const response = await fetch(`${API}/factory/build`, {
          method: "POST",
          headers: { "content-type": "application/json" },
          body: json({ input }),
        });
        if (!response.ok)
          throw new Error(
            (await response.json().catch(() => ({}))).error ?? "Build failed",
          );
        const built = await response.json();
        verifyBuilt(built, input);
        setStatus("Checking the gas needed to deploy the mandate core…");
        const coreReceipt = await sendCapped(
          {
            account: a,
            address: factory,
            abi: PillarFactoryAbi,
            functionName: "createMandateCore",
            args: [
              built.creationCodes.slice(0, 3),
              built.salts.slice(0, 3),
              built.key,
              BigInt(built.price),
              built.terms,
              built.policy,
            ],
          },
          "create mandate core",
          CORE_GAS_LIMIT,
        );
        const created = parseEventLogs({
          abi: PillarFactoryAbi,
          eventName: "MandateCreated",
          logs: coreReceipt.logs,
        }).find(
          (log) => log.address.toLowerCase() === factory.toLowerCase(),
        )?.args;
        if (!created) throw new Error("Missing mandate creation event");
        stage = { mandateId: created.mandateId, escrow: created.escrow, built };
        setPending(stage);
      }
      // Only the manager can attach support, so a failure here is retried from the same button.
      const { built } = stage;
      await sendCapped(
        {
          account: a,
          address: factory,
          abi: PillarFactoryAbi,
          functionName: "attachSupport",
          args: [
            stage.mandateId,
            built.creationCodes.slice(3),
            built.salts.slice(3),
            built.key,
            built.followerBps,
          ],
        },
        "attach curator and follower book",
        SUPPORT_GAS_LIMIT,
      );
      setPending(undefined);
      setStatus(`Mandate created · escrow ${short(String(stage.escrow))}`);
      onCreated(stage.escrow);
    } catch (e) {
      const message = actionError(e);
      setStatus(
        stage
          ? `${message} The mandate exists but setup is unfinished: press the button again to finish it before the buyer funds.`
          : message,
      );
      // Wallets often pad the gas limit above the chain's per-transaction cap, so every failure here carries the fix.
      toast.error(message, {
        description: `If your wallet shows a gas limit above ${GAS_TIP_LIMIT}, lower it to about ${GAS_TIP_LIMIT} in the signing window and try again.`,
        duration: 15000,
      });
    } finally {
      setSubmitting(false);
    }
  };

  if (!open)
    return (
      <button
        className="ghost"
        disabled={!factory}
        onClick={() => setOpen(true)}
      >
        Create mandate
      </button>
    );
  return (
    <section className="panel">
      <div className="section-head">
        <div>
          <span className="eyebrow">Factory</span>
          <h2>Create a new mandate</h2>
        </div>
        <button className="ghost" onClick={() => setOpen(false)}>
          Close
        </button>
      </div>
      <p className="muted">
        One factory transaction deploys a fresh hook, vault, escrow, registry
        and follower book. The hook address is mined off-chain for the required
        permissions.
      </p>
      <div className="control">
        <label>
          Budget ({payment.symbol})
          <input
            value={budget}
            onChange={(e) => setBudget(e.target.value)}
            inputMode="decimal"
          />
        </label>
        <label>
          Buyer wallet (defaults to connected wallet)
          <input value={buyer} onChange={(e) => setBuyer(e.target.value)} />
        </label>
        <label>
          Initial price ({tokens[1]?.symbol} per {tokens[0]?.symbol})
          <input value={price} onChange={(e) => setPrice(e.target.value)} />
        </label>
        <label>
          Depth target ({tokens[0]?.symbol})
          <input value={target0} onChange={(e) => setTarget0(e.target.value)} />
        </label>
        <label>
          Depth target ({tokens[1]?.symbol})
          <input value={target1} onChange={(e) => setTarget1(e.target.value)} />
        </label>
        <label>
          Service duration (seconds)
          <input
            value={duration}
            onChange={(e) => setDuration(e.target.value)}
            inputMode="numeric"
          />
        </label>
        <label>
          Activation window (seconds)
          <input
            value={activationWindow}
            onChange={(e) => setActivationWindow(e.target.value)}
            inputMode="numeric"
          />
        </label>
      </div>
      <button disabled={!factory || submitting} onClick={() => void submit()}>
        {pending ? "Finish setup" : "Mine & create"}
      </button>
      <p className="tx-status" aria-live="polite">
        {status || "Connect a wallet, then mine and create."}
      </p>
    </section>
  );
}
