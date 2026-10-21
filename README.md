# TradeRelay

A local trade copier for MetaTrader 5. **TradeRelay Sender** publishes one account's trades, and **TradeRelay Receiver** copies them into other MT5 terminals on the same PC: opens, closes, partial closes, s/l and t/p changes, and pending orders.

Its settings follow the FX Blue Personal Trade Copier, under the same names, so existing settings carry over. On top of that, the receiver can widen each copied stop by the **extra spread it pays over the sender, plus its commission**, so that a copy isn't stopped out earlier than the original because of costs.

> Test on a demo account before using it on a live or funded account. Copying involves real orders on real money; you are responsible for how you configure and use it.

## Install

1. Download **`TradeRelay-vX.XX.zip`** from the latest release under [Releases](../../releases) and extract it. (The repository's own **Download ZIP** has only the source, not the compiled EAs.)
2. Double-click **`Install TradeRelay.cmd`**. It finds every MetaTrader 5 terminal on the PC, both normal and portable installs, and copies the EAs into `MQL5\Experts\TradeRelay` in each one. MT4 terminals are skipped.
3. In each terminal, open **Navigator → Expert Advisors → TradeRelay** (right-click → Refresh if it isn't shown yet).

To remove it again, double-click **`Uninstall TradeRelay.cmd`**. If Windows blocks the files, right-click the ZIP, choose **Properties**, tick **Unblock**, and extract it again.

From PowerShell, `install.ps1` also takes:

| Option | Does |
|---|---|
| `-List` | Lists the terminals found, and which have TradeRelay |
| `-WhatIf` | Shows what would be installed or removed, without doing it |
| `-Uninstall` | Removes TradeRelay from every terminal |
| `-AllUsers` | Includes other Windows users' terminals (run as administrator) |
| `-Yes` | Doesn't ask for confirmation |

Running the installer again updates every terminal. Update the sender and receivers together: different versions can't talk to each other.

## Set up

1. Remove any other copier (e.g. FX Blue) from the same accounts, or every trade is copied twice.
2. In the terminal you copy **from**, attach **TradeRelay Sender** to any chart. It never trades, so it can use the read-only investor password.
3. In each terminal you copy **to**, attach **TradeRelay Receiver** to any chart and turn on Algo Trading. The receiver needs a hedging account.
4. Use the same **Channel** on both. A sender can feed several receivers; give it a comma-separated list of channels to send to each one separately.
5. Set **DefaultCommissionPerLot** on the receiver to its round-turn commission per lot. It is only used for a symbol with no closed trades in the last 90 days; otherwise the commission is read from the account's history.

Each EA logs every action in the terminal's Experts tab and shows a dashboard on its chart:

- **Header:** the EA's name and version, your `UserDescription`, the account, and a status badge: green when copying or live, amber when paused or waiting, red when stopped, offline or blocked.
- **Live:** what it's doing now. On the receiver: the sender's account and when it last updated, how many trades are copied, open P/L of the copies and their closed P/L today. On the sender: how many trades it is publishing, and any it is holding back (waiting for a s/l or a delay, or already open when it started).
- **Settings:** the main settings you chose, in words, e.g. lot sizing, stop buffer, entry and slippage, stop loss and take profit, filters, trading hours and account protection.
- **Last action** (receiver) or **Warning** (sender).

Click the dashboard to collapse it to the header, and again to expand it. Under **Dashboard** in the EA's inputs you can hide it (`ShowDashboard`), move it to another corner (`DashboardCorner`), enlarge it on high-resolution screens (`DashboardScale`, e.g. 125 or 150), and change its colours.

## How copying works

The sender writes its open positions and pending orders to a small file in the terminals' shared `Common\Files\TradeRelay` folder several times a second. The receiver reads it and makes its own account match.

Safety rules:

- The receiver **pauses** without opening or closing anything if the sender stops, is disconnected, hasn't updated for `MaxHeartbeatAgeSeconds`, or switches to a different account.
- After connecting, the sender waits `StartupDelaySeconds` before publishing, because MT5 can briefly report no positions just after connecting.
- A copy that has closed on the receiver, e.g. at its own s/l, is never reopened while the sender's trade is still open.
- Trades already open when the sender starts aren't copied again (unless `AllowExistingOrders` is on), but existing copies are still managed.

## S/L cost buffer

When a trade is copied, the receiver moves the s/l further from the entry by:

- **Spread** (`SpreadBuffer`): by default only the difference between the receiver's current spread and the sender's (never less than zero). It can also be off, or the full receiver spread.
- **Commission** (`CommissionBuffer`): by default the receiver's full round-turn commission, converted into a price distance. It can also be off, or only the amount above the sender's commission.

The buffer is worked out once per trade and reused when the sender moves its s/l (`BufferOnSenderModify`), so the copied stop keeps the same extra distance rather than shifting with the spread. The Experts tab shows the breakdown for each trade.

## Settings

### Sender

| Group | Settings |
|---|---|
| Connection | `Channel` (comma-separated for several), `TradeWatchFrequencyMS`, `StartupDelaySeconds` |
| Orders to include | `IncludeSymbols`, `IncludeMagicNumbers` (ranges, `!` to exclude, `file:name.txt`), `IncludeOrderComments`, `IncludePendingOrders`, `RequireStopLoss`, `CopyMT5WorkingMarketOrders`, `AllowExistingOrders` |
| Lot sizing and pricing | `UseFixedLotSize`, `LotSizeMultiplier`, `SymbolMultipliers`, `BroadcastAllOrdersAtMarket`, `HideSLandTP`, `AddPipsToSL`, `AddPipsToTP`, `FixedSLPipsIfNone`, `WaitForProfitPips`, `WaitForSeconds`, `SendOrderComments`, `CustomPipSizes`, `DefaultCommissionPerLot` |
| Alerts and display | `UserDescription`, colours, `SendWarningsByEmail`, `WarningEmailSubjectLine` |
| Advanced | `AllowMT5NettingAccount` |

### Receiver

| Group | Settings |
|---|---|
| Connection | `Channel`, `MagicNumber` (0 = automatic from the channel), `PollIntervalMs`, `MaxHeartbeatAgeSeconds` |
| Symbols | `ForexSymbolSuffix`, `CustomSymbolMappings`, `CustomPipSizes`, `CustomLotMultipliers`. Names such as `EURUSDC` → `EURUSD` or `US30` → `US30.cash` are matched automatically. |
| Entry signals | `IgnoreNewEntrySignals`, `CopyPendingOrders`, `PermittedSymbols`, `BuySellOnly`, `IncludeTradingTimes` and per-day `*_TradingTimes` (broker time, e.g. `7:15-11,14,22-2`), `IgnoreOrdersSmallerThanLots`, `IgnoreOrdersLargerThanLots`, `MinSenderLotSize`, `MaxSenderLotSize`, `MaxSpreadPips`, `CheckForExistingPosition`, `MaxSignalAgeSeconds` |
| Exit signals | `IgnoreAllExitSignals`, `IgnoreExitSignalsForTicketIds` |
| Slippage | `TradeAllOrdersAtMarket`, `AllowSlippagePips`, `PlaceLimitOrderIfSlipped`, `LimitOrderExpirationMinutes`, `ImmediateCloseOnSlippagePips`, `MarketOrderSlippageParameter` |
| Order management | `OrderRetries`, `RequireSenderFillWithinMinutes`, `InvertTrades`, `UseOriginalOrderComments`, `UseCustomOrderComment`, `PreventPartialExits`, `IgnorePartialExits`, `EntryOffsetPips` |
| Lot sizing | `LotSizing` mode: fixed, multiplier, account-size ratio (`RiskFactor`), equity per lot, balance per lot, fixed cash risk, % of equity or balance at risk, notional value |
| Lot limits | `MaxLots`, `MinLots`, `CentAccount`, `RoundUpToBrokerMinimum`, `LotSizingAlwaysRoundDown` |
| S/L and T/P | `FixedSLPips`, `FixedTPPips`, `MirrorSLandTPChanges`, `MinSLPips`, `MaxSLPips`, `MaxCashRiskPerTrade`, `MaxTPPips`, `TrailingStopPips` |
| S/L cost buffer | `SpreadBuffer`, `CommissionBuffer`, `DefaultCommissionPerLot`, `BufferOnSenderModify` |
| Account management | `StopTradingBelowEquity`, `StopTradingAtDrawdownPercent`, `CalculateProfitFromOwnOrdersOnly`, `BalanceDateForDrawdown`, `MaxOpenOrders_*`, `MaxTradesPerDay_*`, `MaxLosingTradesPerDay_*` |
| Alerts | Screen and email alerts for new, closed and rejected trades, problems and a missing heartbeat, with text templates using FX Blue's `{PLACEHOLDERS}` |

Cash-risk sizing and `MaxCashRiskPerTrade` include the receiver's commission in the loss at the s/l.

Points to know:

- **Pip sizes.** A pip is 10 points on 3- and 5-digit prices and 1 point otherwise, so on gold and most indices it is very small. Set `CustomPipSizes` (e.g. `XAUUSD=0.1,US30.cash=1`) so that `AllowSlippagePips` and the other pip settings make sense there.
- **Existing sender trades.** When a receiver is first attached, it copies the sender's open trades that it doesn't have yet, subject to the slippage settings. Set `MaxSignalAgeSeconds` to copy only fresh trades.
- **Rejected trades stay rejected.** A trade turned down by a filter, or by the broker after `OrderRetries`, is not retried later. A pop-up says why (`RejectedOrders_AlertOnScreen`).
- **Trailing stops** move at most once a second, in steps of a tenth of the distance (at least a pip), to avoid flooding the broker with modifications.

Not included from FX Blue: external filter libraries (edit the source instead), netting accounts on the receiver, and the undocumented `NotionalRiskBalance` and `NoDepositConversion`.

## Build and release

The repository holds the source; the compiled `.ex5` files ship in releases. To build and install on this PC:

```powershell
.\build.ps1
.\install.ps1
```

`build.ps1` compiles with MetaEditor from an MT5 terminal on the PC.

To publish a release, raise `#property version` in both EAs and `TR_VERSION` in `TradeRelayCommon.mqh` (all three must match), commit and push, then run:

```powershell
.\release.ps1
```

It builds the EAs, packages `dist\TradeRelay-v<version>.zip` with the installer, and publishes it as GitHub release `v<version>` from the pushed commit. `-Draft` creates a draft release to check first; `-PackageOnly` only builds the ZIP.

| File | Contents |
|---|---|
| `TradeRelay/TradeRelay Sender.mq5` | Sender EA |
| `TradeRelay/TradeRelay Receiver.mq5` | Receiver EA |
| `TradeRelay/TradeRelayCommon.mqh` | Shared code: snapshot format, commission detection, settings lists, chart panel |
| `install.ps1`, `*.cmd` | Installer and uninstaller |
| `build.ps1` | Build script |
| `release.ps1` | Packages and publishes a release |

TradeRelay is independent software and isn't affiliated with FX Blue.
