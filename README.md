# TradeRelay

A local trade copier for MetaTrader 5. **TradeRelay Sender** publishes one account's trades, and **TradeRelay Receiver** copies them into other MT5 terminals on the same PC: opens, closes, partial closes, s/l and t/p changes, and pending orders. A cBot of the same name copies them into **cTrader** accounts too.

Its settings follow the FX Blue Personal Trade Copier, under the same names, so existing settings carry over. On top of that, the receiver adjusts each copy for its own costs: it moves the **stop loss further** by the extra spread it pays over the sender plus its commission, and the **take profit closer** by the extra spread. That way a copy isn't stopped out earlier, or kept from its target longer, than the original just because of costs.

> Test on a demo account before using it on a live or funded account. Copying involves real orders on real money; you are responsible for how you configure and use it.

## What's in this folder

| | |
|---|---|
| **`TradeRelay-Setup.exe`** | **The app's installer. Double-click it once, then open TradeRelay from the Start Menu or your desktop.** Made by `npm run dist` and too big for GitHub, so it isn't in the repository: download it from [Releases](../../releases) |
| `EAs` | TradeRelay Sender and Receiver, as source and compiled, and the compiled cTrader cBot |
| `cTrader` | The cTrader receiver cBot's source: a port of the MT5 receiver, with its tests |
| `installer` | Installs the EAs into your terminals without the app |
| `app` | The app's source code. You only need this to change the app |
| `scripts` | Builds the EAs and publishes releases |
| `releases` | Past releases, made by `scripts\release.ps1`. Not in the repository |
| `fx-blue-reference` | FX Blue's filter libraries, for reference. Licensed for personal use, so not in the repository |

## Desktop app

The TradeRelay app shows your MT5 accounts on one screen. Drag from one account to another to copy its trades, and change every setting from a side panel instead of each EA's inputs. It is optional: the EAs still work on their own, from their inputs.

1. Download **`TradeRelay-Setup.exe`** from the latest release under [Releases](../../releases), if it isn't in your folder already, and double-click it. Windows may warn that it comes from an unknown publisher, as it isn't code-signed: choose **More info**, then **Run anyway**. It installs without asking for administrator rights and opens TradeRelay. From then on, open it from the Start Menu or your desktop, and remove it from Windows' **Installed apps** if you no longer want it. Removing it keeps your layout and account names.
2. It finds every MT5 terminal on the PC, and the account each last logged in to. Click **Install EAs in N terminals** at the top to install or update the EAs.
3. Drag from an account's **right dot** (sends trades) to another account's **left dot** (receives them). The app asks first, saying what will happen, and whether to also copy trades already open. By default only new ones are copied.
4. Click an account to see what it needs. Each one needs its EA attached once: in the terminal, drag **TradeRelay Sender** or **TradeRelay Receiver** from the Navigator onto any chart, with Algo Trading on for a receiver. From then on the EA takes its settings from the app, so you never have to open its inputs again. An account that is both a receiver and a sender needs both EAs, on separate charts.

A sender can feed any number of receivers, and a receiver can pass trades on as a sender in turn, but a receiver copies from one sender at a time, and the app won't let you make a loop.

- **Colours.** A green line with moving dots is copying. Amber is paused or waiting, red is blocked, and a grey dashed line means the receiver's EA isn't running. Each line is labelled with its lot sizing.
- **Settings.** The panel has every input of both EAs under the same names and groups, and shows only the values for the chosen lot sizing method. Click **Apply** and the EA takes the change up within a couple of seconds, without restarting. If a change would affect open trades, e.g. **InvertTrades** or the sender's filters, the app says how before applying it.
- **Copy from.** Copies all of another account's settings for the same role into the panel, for you to review and apply, apart from its channel, magic number and description.
- **Pause.** **Pause all**, or **Pause new trades** on one receiver, stops new trades being copied. Existing copies are still managed. A trade opened while paused stays uncopied, as with `IgnoreNewEntrySignals`.
- **Disconnecting** a receiver leaves its open copies at their own s/l and t/p, with nothing managing them, including trailing stops and account protection. Connecting the same sender again takes them back up.

### How the app and the EAs talk

The app never touches a terminal directly. It writes each account's settings to a small file in `Common\Files\TradeRelay\app`, which the EA checks once a second, and the EA reports what it's doing in a file beside it. Nothing leaves the PC.

- A connection is just a receiver using one of a sender's channels, so a setup you made by hand shows up as a connection already.
- An EA with no settings from the app keeps using its inputs, and the app shows those. The first time you change it in the app, its current settings move across as they are, keeping its channel so that it goes on managing its copies.
- Settings go by account, not terminal. A terminal logged in to a different account shows as a different account, so a connection never starts copying to the wrong one.
- To keep an EA out of the app's hands, turn off its `UseAppSettings` input. The app then shows it, but won't change it.

## cTrader

A cTrader account can receive trades from your MT5 senders, through the **TradeRelay Receiver** cBot. It runs in cTrader desktop on the same PC, reads the sender's file as the MT5 receiver does, and has every one of its settings. cTrader accounts can't send.

1. Install cTrader desktop and log in to the account, if you haven't. Try it on a demo account first.
2. In the app, click **Add cTrader account**, then **Install the cBot**. cTrader opens `TradeRelay Receiver.algo` and adds it to its cBots. Without the app, double-click the `.algo` file from a release.
3. In cTrader, add an instance of **TradeRelay Receiver** on any chart and start it. Allow it **full access** when cTrader asks: it needs that to read the sender's file in MT5's `Common\Files` folder and to write its status beside it.
4. The account appears in the app within a few seconds, with a cTrader tag. Drag an MT5 account's right dot onto it.

Leave cTrader open while it copies, as you do MT5. What differs from the MT5 receiver:

- **Trading hours and "today"** go by the time cTrader shows (its time zone setting), as cTrader has no broker server time.
- **Email alerts** need an address in `AlertEmailAddress`, the one setting only the cTrader receiver has, and email set up in cTrader's own settings.
- **Copies are marked** with a label, `TR<magic>|<sender id>`, instead of a magic number. The magic number is worked out from the channel as in MT5, so reconnecting the same sender takes its copies back up. A `MagicNumber` typed into cTrader's own parameters, rather than set in the app, can be at most 2,147,483,647.
- **Its records** of what it has copied, which the MT5 receiver keeps in the terminal's global variables, are in `Common\Files\TradeRelay\ctrader`.
- **Market orders** go in with the s/l and t/p as distances, as cTrader needs, and the exact prices are set as soon as they fill.
- **Commission** on a symbol with no closed trades yet is the one cTrader states for it, rather than `DefaultCommissionPerLot`, so a new account sizes its first trades right. The cBot's log shows the figure it worked out ("Commission on EURUSD: ..."), and says so if a later closed trade charged noticeably differently.
- `BalanceDateForDrawdown` is typed as a date, e.g. `2026.01.31`, as cTrader has no blank date.

## Install only the EAs, without the app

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
5. Set **DefaultCommissionPerLot** on the receiver (group 4) to its round-turn commission per lot. It is only used for a symbol with no closed trades in the last 90 days; otherwise the commission is read from the account's history.

Each EA logs every action in the terminal's Experts tab and shows a dashboard on its chart:

- **Header:** the EA's name and version, your `UserDescription`, the account, and a status badge: green when copying or live, amber when paused or waiting, red when stopped, offline or blocked.
- **Live:** what it's doing now. On the receiver: the sender's account and when it last updated, how many trades are copied, open P/L of the copies and their closed P/L today. On the sender: how many trades it is publishing, and any it is holding back (waiting for a s/l or a delay, or already open when it started).
- **Settings:** the main settings you chose, in words and in the same order as the input groups, e.g. lot size, stop loss and take profit, cost adjustments, entry and slippage, which trades to copy, trading hours and account protection.
- **Last action** (receiver) or **Warning** (sender).

Click the dashboard to collapse it to the header, and again to expand it. Under **Dashboard** in the EA's inputs (group 12 on the receiver, 7 on the sender) you can hide it (`ShowDashboard`), move it to another corner (`DashboardCorner`), enlarge it on high-resolution screens (`DashboardScale`, e.g. 125 or 150), and change its colours.

## How copying works

The sender writes its open positions and pending orders to a small file in the terminals' shared `Common\Files\TradeRelay` folder several times a second. The receiver reads it and makes its own account match.

Safety rules:

- The receiver **pauses** without opening or closing anything if the sender stops, is disconnected, hasn't updated for `MaxHeartbeatAgeSeconds`, or switches to a different account.
- After connecting, the sender waits `StartupDelaySeconds` before publishing, because MT5 can briefly report no positions just after connecting.
- A copy that has closed on the receiver, e.g. at its own s/l, is never reopened while the sender's trade is still open.
- Trades already open when the sender starts aren't copied again (unless `AllowExistingOrders` is on), but existing copies are still managed.

## Spread and commission adjustments

The receiver adjusts each copy's s/l and t/p for its own costs:

| | Moves | By default | Settings |
|---|---|---|---|
| Stop loss | further from the entry | the extra spread over the sender, plus this account's commission | `SpreadBuffer`, `CommissionBuffer` |
| Take profit | closer to the entry | the extra spread over the sender | `TPSpreadAdjust` |

- **Extra spread** is the receiver's current spread minus the sender's, never less than zero. Either adjustment can instead use the receiver's full spread, or nothing.
- **Commission** is converted into a price distance. It comes from the receiver's own closed trades on the symbol, or `DefaultCommissionPerLot` if there are none (in cTrader, the commission cTrader states comes first). It can instead be only the amount above the sender's commission, or nothing.
- The adjustments are **worked out once**, when a trade is copied, and kept when the sender moves its s/l or t/p (`BufferOnSenderModify`), so the copy's levels don't shift as the spread changes. A t/p is never moved past the entry.
- **Buys and sells:** a sell's s/l and t/p trigger on the ask, which a wider spread moves; a buy's trigger on the bid, which it doesn't. The default applies the spread adjustments to both, treating the spread as a cost on every trade. `SpreadAdjustSides = Sells only` applies them only where the spread changes when the levels are hit. Commission applies to both either way.
- The Experts tab shows the breakdown for each trade.

## Settings

Both EAs' inputs are in numbered groups, in the order you'd normally set them. In MT5 each input shows a plain description. The names below are the ones `.set` files use, and match FX Blue's where the setting does the same thing.

### Sender

| Group | What it covers | Settings |
|---|---|---|
| 1. Connection | Channel and timing | `Channel` (comma-separated for several receivers), `UseAppSettings`, `TradeWatchFrequencyMS`, `StartupDelaySeconds` |
| 2. Which trades to send | Pending orders; symbol, magic number and comment filters | `IncludePendingOrders`, `IncludeSymbols`, `IncludeMagicNumbers` (ranges, `!` to exclude, `file:name.txt`), `IncludeOrderComments`, `CopyMT5WorkingMarketOrders` |
| 3. When to send new trades | Waiting for a s/l, a delay or a profit; trades open before the sender started | `RequireStopLoss`, `WaitForSeconds`, `WaitForProfitPips`, `AllowExistingOrders`, `BroadcastAllOrdersAtMarket` |
| 4. Lot size sent | Changing the size receivers see | `UseFixedLotSize`, `LotSizeMultiplier`, `SymbolMultipliers` |
| 5. Stop loss and take profit sent | Hiding or moving the levels receivers see | `HideSLandTP`, `AddPipsToSL`, `AddPipsToTP`, `FixedSLPipsIfNone` |
| 6. Costs and pip sizes | | `DefaultCommissionPerLot`, `CustomPipSizes` |
| 7. Dashboard | | `ShowDashboard`, `DashboardCorner`, `DashboardScale`, `UserDescription`, colours |
| 8. Warnings | | `SendWarningsByEmail`, `WarningEmailSubjectLine` |
| 9. Advanced | | `SendOrderComments`, `AllowMT5NettingAccount` |

### Receiver

| Group | What it covers | Settings |
|---|---|---|
| 1. Connection | Channel, magic number, when to pause | `Channel`, `UseAppSettings`, `MagicNumber` (0 = automatic from the channel), `MaxHeartbeatAgeSeconds`, `PollIntervalMs` |
| 2. Lot size | One sizing method and its value, then limits. Each value's description starts with the method it belongs to, e.g. **[% risk]**. | `LotSizing`, `FixedLotSize`, `LotSizeMultiplier`, `RiskFactor`, `CalculateRiskFactorFromBalance`, `EquityPerLot`, `BalancePerLot`, `CashRiskFixed`, `CashRiskPercent`, `NotionalDepositVolume`, `MinLots`, `MaxLots`, `RoundUpToBrokerMinimum`, `LotSizingAlwaysRoundDown`, `CentAccount`, `CustomLotMultipliers` |
| 3. Stop loss and take profit | The sender's levels or your own, limits, trailing | `MirrorSLandTPChanges`, `FixedSLPips`, `FixedTPPips`, `MinSLPips`, `MaxSLPips`, `MaxTPPips`, `TrailingStopPips` |
| 4. Spread and commission adjustments | See above | `SpreadBuffer`, `CommissionBuffer`, `TPSpreadAdjust`, `SpreadAdjustSides`, `BufferOnSenderModify`, `DefaultCommissionPerLot` |
| 5. Entry and slippage | How a copy enters when price has moved | `TradeAllOrdersAtMarket`, `AllowSlippagePips`, `PlaceLimitOrderIfSlipped`, `LimitOrderExpirationMinutes`, `EntryOffsetPips`, `ImmediateCloseOnSlippagePips`, `TrimLotsAfterSlippage`, `MarketOrderSlippageParameter`, `OrderRetries`, `MaxSignalAgeSeconds` |
| 6. Which trades to copy | Filters | `IgnoreNewEntrySignals`, `CopyPendingOrders`, `BuySellOnly`, `PermittedSymbols`, `MinSenderLotSize`, `MaxSenderLotSize`, `IgnoreOrdersSmallerThanLots`, `IgnoreOrdersLargerThanLots`, `MaxSpreadPips`, `CheckForExistingPosition`, `InvertTrades` |
| 7. Trading hours | Broker time, every day and per weekday, e.g. `7:15-11,14,22-2` | `IncludeTradingTimes`, `Monday_TradingTimes` to `Sunday_TradingTimes` |
| 8. When the sender closes | Full and partial closes | `IgnoreAllExitSignals`, `PreventPartialExits`, `IgnorePartialExits`, `RequireSenderFillWithinMinutes`, `IgnoreExitSignalsForTicketIds` |
| 9. Account protection | Equity and drawdown stops, risk and trade-count limits | `StopTradingBelowEquity`, `StopTradingAtDrawdownPercent`, `CalculateProfitFromOwnOrdersOnly`, `BalanceDateForDrawdown`, `MaxCashRiskPerTrade`, `MaxOpenOrders_*`, `MaxTradesPerDay_*`, `MaxLosingTradesPerDay_*` |
| 10. Symbol names and pip sizes | Usually automatic, e.g. `EURUSDC` → `EURUSD`, `US30` → `US30.cash` | `CustomSymbolMappings`, `ForexSymbolSuffix`, `CustomPipSizes` |
| 11. Order comments | | `UseOriginalOrderComments`, `UseCustomOrderComment` |
| 12. Dashboard | | `ShowDashboard`, `DashboardCorner`, `DashboardScale`, `UserDescription`, colours |
| 13. Alerts | Pop-ups and emails | `NewOrders_*`, `ClosedOrders_*`, `RejectedOrders_*`, `Problems_AlertByEmail`, `AlertIfHeartbeatMissingSeconds`, `NoHeartbeat_*` |
| 14. Alert text | Templates using FX Blue's `{PLACEHOLDERS}` | `OrderOpen_*`, `OrderClose_*`, `NoHeartbeat_*` texts |

Cash-risk sizing and `MaxCashRiskPerTrade` include the receiver's commission in the loss at the s/l.

Cash-risk lots are worked out from the price quoted just before the order goes in, but a market order can fill a little worse, which on a tight s/l adds noticeably to the risk. With `TrimLotsAfterSlippage` on, a copy that fills worse has the lots it wouldn't have traded at its fill price closed straight away, so it risks no more than intended. It is off by default, as it closes part of a trade seconds after opening it, which some prop firms' rules may count against you. A copy that fills better is left as it is, risking a little less.

Points to know:

- **Pip sizes.** A pip is 10 points on 3- and 5-digit prices and 1 point otherwise, so on gold and most indices it is very small. Set `CustomPipSizes` (e.g. `XAUUSD=0.1,US30.cash=1`) so that `AllowSlippagePips` and the other pip settings make sense there.
- **Existing sender trades.** When a receiver is first attached, it copies the sender's open trades that it doesn't have yet, subject to the slippage settings. Set `MaxSignalAgeSeconds` to copy only fresh trades.
- **Rejected trades stay rejected.** A trade turned down by a filter, or by the broker after `OrderRetries`, is not retried later. A pop-up says why (`RejectedOrders_AlertOnScreen`).
- **Trailing stops** move at most once a second, in steps of a tenth of the distance (at least a pip), to avoid flooding the broker with modifications.

Not included from FX Blue: external filter libraries (edit the source instead), netting accounts on the receiver, and the undocumented `NotionalRiskBalance` and `NoDepositConversion`.

## Build and release

The repository holds the source; the compiled `.ex5` files ship in releases. To build and install on this PC:

```powershell
.\scripts\build.ps1
.\installer\install.ps1
```

`scripts\build.ps1` compiles with MetaEditor from an MT5 terminal on the PC. The EAs' settings code in `TradeRelaySenderSettings.mqh` and `TradeRelayReceiverSettings.mqh` is generated from their inputs, as are the app's list of settings and the cTrader cBot's settings and parameters, so to add a setting, add the input and run `scripts\build.ps1`.

It then runs the cBot's tests and builds `TradeRelay Receiver.algo` into `EAs`, which needs the .NET SDK (`winget install Microsoft.DotNet.SDK.10`); `-SkipCtrader` leaves the cBot out. The receiver's logic is in `cTrader\Core`, a port of `TradeRelay Receiver.mq5` that keeps its sections and names, so a change to one belongs in the other. `cTrader\Tests` runs it against a simulated cTrader account, without cTrader:

```powershell
dotnet test cTrader\Tests
```

To run the app from source, with Node.js installed:

```powershell
cd app
npm install
npm run dev
```

To try it without real terminals, the simulator pretends to be five of them and a cTrader account in a folder of its own, and places no trades:

```powershell
cd app
node tools/simulate-terminals.mjs "$env:TEMP\traderelay-sim"
$env:TRADERELAY_SANDBOX = "$env:TEMP\traderelay-sim"; npm run dev
```

`npm test` runs the unit tests, `npm run e2e` drives the real app against the simulator with real mouse input, and `npm run dist` builds `TradeRelay-Setup.exe` in the top folder, with the compiled EAs inside. Run `scripts\build.ps1` first if the EAs have changed.

To publish a release, raise `#property version` in both EAs, `TR_VERSION` in `TradeRelayCommon.mqh` and `TR_VERSION` in `cTrader\Core\Protocol.cs` (all four must match), commit and push, then run:

```powershell
.\scripts\release.ps1
```

It builds the EAs and the cBot, packages `releases\TradeRelay-v<version>.zip`, builds `TradeRelay-Setup.exe`, and publishes them with `TradeRelay Receiver.algo` as GitHub release `v<version>` from the pushed commit. `-Draft` creates a draft release to check first; `-PackageOnly` only builds them.

| File | Contents |
|---|---|
| `EAs/TradeRelay Sender.mq5` | Sender EA |
| `EAs/TradeRelay Receiver.mq5` | Receiver EA |
| `EAs/TradeRelayCommon.mqh` | Shared code: snapshot format, the files shared with the app, commission detection, settings lists, chart panel |
| `EAs/TradeRelay*Settings.mqh` | Generated: the settings the app can change while an EA runs |
| `app/` | Desktop app: Electron, React, and the settings list generated from the EAs |
| `installer/install.ps1`, `installer/*.cmd` | Installer and uninstaller |
| `scripts/build.ps1` | Build script |
| `scripts/release.ps1` | Packages and publishes a release |

TradeRelay is independent software and isn't affiliated with FX Blue.
