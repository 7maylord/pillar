export function actionError(error:unknown):string{
  const e=error as {shortMessage?:string;message?:string;details?:string;code?:number};const text=[e.shortMessage,e.message,e.details].filter(Boolean).join(' ');
  if(e.code===4001||/user rejected|user denied/i.test(text))return 'Wallet request rejected.';
  if(/NeedsInventory|insufficient inventory/i.test(text))return 'Insufficient vault inventory for this action.';
  if(/ContributionExceeded|IdleBalanceTooLow/i.test(text))return 'Repair exceeds the configured inventory bounds.';
  if(/InvalidNonce|TickDrift|InvalidDeadline/i.test(text))return 'Chain state changed; refresh and try again.';
  if(/RebalanceUnavailable|Cooldown/i.test(text))return 'Repair is unavailable or cooling down.';
  if(/Unauthorized/i.test(text))return 'Connected wallet is not authorized for this action.';
  if(/CapitalLocked/i.test(text))return 'Capital is locked until the service is terminal.';
  if(/InsufficientGas/i.test(text))return 'Settlement needs more gas than was supplied; retry with a higher gas limit.';
  if(/NotYetExpired/i.test(text))return 'The mandate has not reached its end time.';
  if(/allowance|exceeds balance|SafeERC20/i.test(text))return 'Check the token balance and allowance.';
  return e.shortMessage??e.message??'Transaction failed.';
}
