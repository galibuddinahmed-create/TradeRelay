// How accounts connect. A connection is nothing more than a receiver using one of a
// sender's channels, so manual setups show up as connections too.

import { platformOfKey } from './protocol';
import type { Account, Link } from './types';

export function deriveLinks(accounts: Account[]): Link[] {
  const links: Link[] = [];
  for (const receiver of accounts) {
    const channel = receiver.receiver.channels[0];
    if (!channel) continue;

    for (const sender of accounts) {
      if (sender.key === receiver.key) continue;
      if (sender.sender.channels.includes(channel)) {
        links.push({ senderKey: sender.key, receiverKey: receiver.key, channel });
      }
    }
  }
  return links;
}

// Why this connection can't be made, or null if it can. Taking a receiver from another
// sender is allowed here: the app asks first.
export function connectionProblem(senderKey: string, receiverKey: string, links: Link[]): string | null {
  if (senderKey === receiverKey) return "An account can't copy itself.";
  if (platformOfKey(senderKey) === 'ctrader') return 'A cTrader account can only receive trades. Senders are MT5 accounts.';
  if (links.some((link) => link.senderKey === senderKey && link.receiverKey === receiverKey)) return 'These accounts are already connected.';

  // Would the sender end up copying its own trades, through other accounts?
  const seen = new Set<string>();
  const stack = [senderKey];
  while (stack.length) {
    const key = stack.pop()!;
    if (key === receiverKey) return 'This would make a loop, with trades copied back to where they started.';
    if (seen.has(key)) continue;
    seen.add(key);
    for (const link of links) {
      if (link.receiverKey === key) stack.push(link.senderKey);
    }
  }
  return null;
}
