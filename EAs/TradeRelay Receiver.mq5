/* *************************************************************************************
TradeRelay Receiver

Copies the trades published by a TradeRelay Sender in another MT5 terminal on the
same computer: opens, closes, partial closes, s/l and t/p changes, and pending orders.

Each copy's s/l and t/p are adjusted for costs (see "4. Spread and commission
adjustments"). By default the s/l moves further from the entry by the extra spread
this account has over the sender's, plus this account's commission converted into a
price distance; and the t/p moves closer by the extra spread.

Needs a hedging account. Copies are identified by this EA's magic number, and by an
order comment of the form TR|<sender id> (or, with UseOriginalOrderComments or
UseCustomOrderComment, by a record kept in the terminal's global variables).
************************************************************************************* */

#property copyright   "TradeRelay"
#property version     "2.50"
#property description "Copies trades from a TradeRelay Sender on the same computer."

#include <Trade\Trade.mqh>
#include "TradeRelayCommon.mqh"

enum ENUM_LOT_SIZING {
   LOTS_FIXED,                   // Fixed lots
   LOTS_MULTIPLIER,              // Sender lots x multiplier
   LOTS_RISK_FACTOR,             // Sender lots x account size ratio
   LOTS_EQUITY_PER_LOT,          // Equity per lot
   LOTS_BALANCE_PER_LOT,         // Balance per lot
   LOTS_CASH_RISK_FIXED,         // Cash risk: fixed amount at the s/l
   LOTS_CASH_RISK_EQUITY,        // % risk: percent of equity at the s/l
   LOTS_CASH_RISK_BALANCE,       // % risk: percent of balance at the s/l
   LOTS_NOTIONAL                 // Notional: fixed trade value
};

enum ENUM_BUY_SELL {
   BUYSELL_BOTH,                 // Buys and sells
   BUYSELL_BUYS_ONLY,            // Buys only
   BUYSELL_SELLS_ONLY            // Sells only
};

enum ENUM_EXISTING_CHECK {
   EXISTING_OFF,                 // Copy anyway
   EXISTING_ANY,                 // Skip if I have any trade/order on the symbol
   EXISTING_SAME_DIRECTION       // Skip if I have one in the same direction
};

enum ENUM_SPREAD_BUFFER {
   SPREAD_BUFFER_NONE,           // Nothing
   SPREAD_BUFFER_DIFFERENCE,     // My spread minus the sender's spread
   SPREAD_BUFFER_FULL            // My full spread
};

enum ENUM_COMMISSION_BUFFER {
   COMMISSION_BUFFER_NONE,       // Nothing
   COMMISSION_BUFFER_FULL,       // My full commission
   COMMISSION_BUFFER_DIFFERENCE  // My commission minus the sender's commission
};

enum ENUM_ADJUST_SIDES {
   ADJUST_BOTH_SIDES,            // Buys and sells
   ADJUST_SELLS_ONLY             // Sells only (their s/l and t/p trigger on the ask)
};

input group "1. Connection"
input string Channel                          = "main";        // Channel name (the same as on the sender)
input bool   UseAppSettings                   = true;          // Take settings from the TradeRelay app, when it has some for this account, instead of these inputs
input long   MagicNumber                      = 0;             // Magic number for copied trades (0 = automatic, from the channel)
input int    MaxHeartbeatAgeSeconds           = 10;            // Pause if the sender stops updating for this many seconds
input int    PollIntervalMs                   = 100;           // How often to check the sender, in milliseconds

input group "2. Lot size"
input ENUM_LOT_SIZING LotSizing               = LOTS_MULTIPLIER; // Sizing method (uses the setting below marked with its name)
input double FixedLotSize                     = 0.10;          // [Fixed lots] Lots for every trade
input double LotSizeMultiplier                = 1.0;           // [Sender lots x multiplier] Multiplier, e.g. 0.5 = half the sender's lots
input double RiskFactor                       = 1.0;           // [Account size ratio] Factor x (my equity / sender's equity)
input bool   CalculateRiskFactorFromBalance   = false;         // [Account size ratio] Compare balances instead of equity
input double EquityPerLot                     = 10000;         // [Equity per lot] Equity for each 1.00 lot
input double BalancePerLot                    = 10000;         // [Balance per lot] Balance for each 1.00 lot
input double CashRiskFixed                    = 100;           // [Cash risk] Amount to lose at the s/l, incl. commission
input double CashRiskPercent                  = 0.5;           // [% risk] Percent of equity or balance to lose at the s/l, incl. commission
input double NotionalDepositVolume            = 100000;        // [Notional] Trade value in account currency
input double MinLots                          = 0;             // Smallest lots to trade (0 = no minimum; not used with fixed lots)
input double MaxLots                          = 0;             // Largest lots to trade (0 = no limit; not used with fixed lots)
input bool   RoundUpToBrokerMinimum           = false;         // If lots come out below the broker's minimum: true = trade the minimum, false = skip
input bool   LotSizingAlwaysRoundDown         = false;         // Round lots down to the broker's step (false = to the nearest step)
input bool   CentAccount                      = false;         // This is a cent account
input string CustomLotMultipliers             = "";            // Extra multiplier per symbol, applied first, e.g. GER40.cash=0.1

input group "3. Stop loss and take profit"
input bool   MirrorSLandTPChanges             = true;          // Follow the sender when it moves its s/l or t/p
input double FixedSLPips                      = 0;             // My own s/l, this many pips from entry, instead of the sender's (0 = off)
input double FixedTPPips                      = 0;             // My own t/p, this many pips from entry, instead of the sender's (0 = off)
input double MinSLPips                        = 0;             // S/L at least this many pips from entry (0 = off)
input double MaxSLPips                        = 0;             // S/L at most this many pips from entry; also used when the sender has none (0 = off)
input double MaxTPPips                        = 0;             // T/P at most this many pips from entry; also used when the sender has none (0 = off)
input double TrailingStopPips                 = 0;             // Trailing stop in pips, replacing the sender's s/l (0 = off)

input group "4. Spread and commission adjustments"
input ENUM_SPREAD_BUFFER     SpreadBuffer     = SPREAD_BUFFER_DIFFERENCE;  // S/L: move further from entry by
input ENUM_COMMISSION_BUFFER CommissionBuffer = COMMISSION_BUFFER_FULL;    // S/L: also move further by
input ENUM_SPREAD_BUFFER     TPSpreadAdjust   = SPREAD_BUFFER_DIFFERENCE;  // T/P: move closer to entry by
input ENUM_ADJUST_SIDES      SpreadAdjustSides = ADJUST_BOTH_SIDES;        // Apply the spread adjustments to
input bool   BufferOnSenderModify             = true;          // Keep the adjustments when the sender moves its s/l or t/p
input double DefaultCommissionPerLot          = 0.0;           // Round-turn commission per lot, for symbols with no closed trades in this account's history

input group "5. Entry and slippage"
input bool   TradeAllOrdersAtMarket           = false;         // Always enter at market, whatever the price
input double AllowSlippagePips                = 5.0;           // Enter at market if within this many pips of the sender's entry
input bool   PlaceLimitOrderIfSlipped         = true;          // If price has moved further: true = limit order at the sender's entry, false = skip
input int    LimitOrderExpirationMinutes      = 200;           // Cancel that limit order after this many minutes (0 = never)
input double EntryOffsetPips                  = 0;             // Instead of market: a stop (+) or limit (-) order this many pips from the sender's entry (0 = off)
input double ImmediateCloseOnSlippagePips     = 0;             // Close a new trade straight away if it fills this many pips worse than expected (0 = off)
input bool   TrimLotsAfterSlippage            = false;         // [Cash risk, % risk] If a market copy fills worse than the price it was sized on, close the extra lots so it risks no more than intended
input int    MarketOrderSlippageParameter     = 9999;          // Most a market order may fill from the quoted price, in points
input int    OrderRetries                     = 2;             // Retries after a requote or timeout
input int    MaxSignalAgeSeconds              = 0;             // Skip trades the sender offered more than this many seconds ago (0 = any age)

input group "6. Which trades to copy"
input bool   IgnoreNewEntrySignals            = false;         // Pause new trades (existing copies are still managed)
input bool   CopyPendingOrders                = true;          // Copy pending orders
input ENUM_BUY_SELL BuySellOnly               = BUYSELL_BOTH;  // Directions to copy
input string PermittedSymbols                 = "";            // Only these symbols (my names, comma-separated); start with ! to exclude them instead
input double MinSenderLotSize                 = 0;             // Skip if the sender's lots are below this (0 = off)
input double MaxSenderLotSize                 = 0;             // Skip if the sender's lots are above this (0 = off)
input double IgnoreOrdersSmallerThanLots      = 0;             // Skip if my lots would be below this (0 = off)
input double IgnoreOrdersLargerThanLots       = 0;             // Skip if my lots would be above this (0 = off)
input double MaxSpreadPips                    = 0;             // Skip if my spread is wider than this many pips (0 = off)
input ENUM_EXISTING_CHECK CheckForExistingPosition = EXISTING_OFF; // If I already have a trade on the symbol
input bool   InvertTrades                     = false;         // Reverse trades: buys become sells, and s/l and t/p swap

input group "7. Trading hours (broker time; e.g. 7:15-11,14-16; blank = any time)"
input string IncludeTradingTimes              = "";            // Every day
input string Monday_TradingTimes              = "00:00-23:59"; // Monday
input string Tuesday_TradingTimes             = "00:00-23:59"; // Tuesday
input string Wednesday_TradingTimes           = "00:00-23:59"; // Wednesday
input string Thursday_TradingTimes            = "00:00-23:59"; // Thursday
input string Friday_TradingTimes              = "00:00-23:59"; // Friday
input string Saturday_TradingTimes            = "00:00-23:59"; // Saturday
input string Sunday_TradingTimes              = "00:00-23:59"; // Sunday

input group "8. When the sender closes"
input bool   IgnoreAllExitSignals             = false;         // Don't close copies when the sender closes (they close at their own s/l, t/p or by hand)
input bool   PreventPartialExits              = false;         // When the sender partly closes: close the whole copy
input bool   IgnorePartialExits               = false;         // When the sender partly closes: do nothing until it fully closes
input int    RequireSenderFillWithinMinutes   = 0;             // Close my filled pending copy if the sender's hasn't filled within N minutes (0 = off)
input string IgnoreExitSignalsForTicketIds    = "";            // My tickets to leave alone, comma-separated

input group "9. Account protection"
input double   StopTradingBelowEquity           = 0;           // Stop and close all copies if equity falls below this (0 = off)
input double   StopTradingAtDrawdownPercent     = 0;           // Stop and close all copies at this % drawdown, e.g. 5 (0 = off)
input bool     CalculateProfitFromOwnOrdersOnly = false;       // Drawdown counts copied trades only (false = the whole account)
input datetime BalanceDateForDrawdown           = 0;           // Measure drawdown from the balance on this date (blank = current balance)
input double   MaxCashRiskPerTrade              = 0;           // Skip trades that would lose more than this at the s/l, incl. commission (0 = off)
input int      MaxOpenOrders_Total              = 0;           // Most open trades and orders on the whole account (0 = no limit)
input int      MaxOpenOrders_FromCopier         = 0;           // Most open copies (0 = no limit)
input int      MaxTradesPerDay_Total            = 0;           // Most trades a day on the whole account (0 = no limit)
input int      MaxTradesPerDay_FromCopier       = 0;           // Most copies a day (0 = no limit)
input int      MaxLosingTradesPerDay_Total      = 0;           // Stop copying after this many losing trades today, whole account (0 = off)
input int      MaxLosingTradesPerDay_FromCopier = 0;           // Stop copying after this many losing copies today (0 = off)

input group "10. Symbol names and pip sizes"
input string CustomSymbolMappings             = "";            // Sender symbol = my symbol, e.g. EURUSDC=EURUSD,US30C=US30.cash (blank = automatic)
input string ForexSymbolSuffix                = "";            // My forex symbol suffix, e.g. .r (blank = automatic, none = no suffix)
input string CustomPipSizes                   = "";            // Pip sizes, e.g. XAUUSD=0.1,US30.cash=1 (default: 10 points on 3/5-digit prices, else 1 point)

input group "11. Order comments"
input bool   UseOriginalOrderComments         = false;         // Use the sender's order comments
input string UseCustomOrderComment            = "";            // Use this comment on every copy (overrides the above)

input group "12. Dashboard"
input bool   ShowDashboard                    = true;          // Show the dashboard (click it to collapse)
input ENUM_DASHBOARD_CORNER DashboardCorner   = DASHBOARD_TOP_LEFT; // Position
input int    DashboardScale                   = 100;           // Size in %, e.g. 125 or 150 on high-resolution screens
input string UserDescription                  = "";            // Description shown on the dashboard
input color  BackgroundColour                 = C'24,28,36';    // Background colour
input color  LabelColour                      = C'228,232,238'; // Text colour
input color  AccentColour                     = C'32,201,151';  // Accent colour

input group "13. Alerts"
input bool   NewOrders_AlertOnScreen          = false;         // Pop-up when a trade is copied
input bool   NewOrders_AlertByEmail           = false;         // Email when a trade is copied
input bool   ClosedOrders_AlertOnScreen       = false;         // Pop-up when a copy closes
input bool   ClosedOrders_AlertByEmail        = false;         // Email when a copy closes
input bool   RejectedOrders_AlertOnScreen     = true;          // Pop-up when a trade isn't copied, with the reason
input bool   RejectedOrders_AlertByEmail      = false;         // Email when a trade isn't copied
input bool   Problems_AlertByEmail            = false;         // Email other problems (they always show in the Experts log)
input int    AlertIfHeartbeatMissingSeconds   = 0;             // Alert if the sender hasn't updated for this many seconds (0 = off)
input bool   NoHeartbeat_AlertOnScreen        = true;          // Missing sender: pop-up
input bool   NoHeartbeat_AlertByEmail         = false;         // Missing sender: email

input group "14. Alert text ({TICKET} {SYMBOL} {LOTS} {BUYSELL} {OPENPRICE} {SL} {TP} {PNL} {CURR} {ACC}...)"
input string OrderOpen_ScreenAlertText        = "New order opened: ticket #{TICKET} {BUYSELL} {LOTS} lots {SYMBOL} @ {OPENPRICE}"; // Copied: pop-up text
input string OrderOpen_EmailSubjectLine       = "New order opened on a/c {ACC}: ticket #{TICKET} {BUYSELL} {LOTS} lots {SYMBOL} @ {OPENPRICE}"; // Copied: email subject
input string OrderOpen_EmailBody              = "New order opened on a/c {ACC}: ticket #{TICKET} {BUYSELL} {LOTS} lots {SYMBOL} @ {OPENPRICE}. Stop-loss at {SL} and take-profit at {TP}."; // Copied: email text
input string OrderClose_ScreenAlertText       = "Order {CLOSEORDELETE}: ticket #{TICKET} closed at p/l of {CURR} {PNL}"; // Closed: pop-up text
input string OrderClose_EmailSubjectLine      = "Order {CLOSEORDELETE}: ticket #{TICKET} closed at p/l of {CURR} {PNL}"; // Closed: email subject
input string OrderClose_EmailBody             = "Ticket #{TICKET}: {BUYSELL} {LOTS} lots {SYMBOL}. Opened on {OPENTIME} @ {OPENPRICE}, closed on {CLOSETIME} @ {CLOSEPRICE}."; // Closed: email text
input string NoHeartbeat_ScreenAlertText      = "No heartbeat for TradeRelay receiver on account {ACC}"; // Missing sender: pop-up text
input string NoHeartbeat_EmailSubjectLine     = "No heartbeat for TradeRelay receiver on account {ACC}"; // Missing sender: email subject
input string NoHeartbeat_EmailBody            = "No heartbeat for TradeRelay receiver on account {ACC}"; // Missing sender: email text

#include "TradeRelayReceiverSettings.mqh"


struct SenderSymbol {
   string name;
   string profitCurrency;
   double spread;
   double commissionDistance;
   double contractSize;
};

struct SenderItem {
   ulong  id;
   string symbol;
   int    type;
   double volume;
   double initialVolume;
   double price;
   double sl;
   double tp;
   long   signalAge;
   long   expirySeconds;
   string comment;
};

struct ReceiverCopy {
   ulong    ticket;
   long     positionId;
   ulong    senderId;
   bool     isPending;
   bool     isLinkedOrder;     // a limit/stop order standing in for a sender position (slippage or EntryOffsetPips)
   int      type;
   string   symbol;
   double   volume;
   double   price;
   double   sl;
   double   tp;
   datetime openTime;
   string   comment;
   double   profit;            // floating profit + swap, for positions
};

// Details for alert text
struct AlertInfo {
   ulong    ticket;
   long     positionId;
   string   symbol;
   int      type;
   double   lots;
   datetime openTime;
   double   openPrice;
   datetime closeTime;
   double   closePrice;
   bool     deleted;
   double   profit;
   double   swap;
   double   commission;
   string   comment;
   double   sl;
   double   tp;
};

CTrade         glTrade;
long           glMagic = 0;

// Latest snapshot from the sender
long           glSnapSequence = 0;
long           glSnapTime = 0;
bool           glSnapReady = false;
long           glSnapLogin = 0;
double         glSnapBalance = 0;
double         glSnapEquity = 0;
string         glSnapCurrency = "";
bool           glSnapAtMarket = false;
SenderSymbol   glSnapSymbols[];
SenderItem     glSnapItems[];

// This account's copies, collected on each pass, and on the pass before
ReceiverCopy   glCopies[];
ReceiverCopy   glPrevCopies[];
bool           glHavePrevCopies = false;

// The sender account the receiver locked onto when it started
long           glLockedLogin = 0;

// Parsed settings
string         glPermittedSymbols[];
bool           glPermittedExclude = false;
ulong          glIgnoredTickets[];
string         glMapSender[];
string         glMapReceiver[];
string         glPipSymbols[];
double         glPipSizes[];
string         glLotMultiplierSymbols[];
double         glLotMultiplierValues[];

// Trading times: list 0 = IncludeTradingTimes, 1-7 = Sunday-Saturday
int            glTimeList[];
int            glTimeStart[];
int            glTimeEnd[];
bool           glTimeListUsed[8];

string         glResolvedFrom[];
string         glResolvedTo[];

// Throttling of trade requests, keyed by action + ticket/id
string         glRetryKeys[];
ulong          glRetryNext[];
int            glRetryCount[];

bool           glHalted = false;
string         glHaltReason = "";
ulong          glLastProtectionCheck = 0;
bool           glHeartbeatAlerted = false;
datetime       glStartTime = 0;

string         glLogged[];
datetime       glLastCleanup = 0;
datetime       glLastLogReset = 0;
string         glLastAction = "";

// Dashboard
CDashboard     glDashboard;
ulong          glLastPanel = 0;
string         glStatus = "Starting";
string         glStatusBadge = "Starting";
int            glStatusLevel = DASH_NEUTRAL;
double         glClosedToday = 0;
ulong          glClosedTodayTime = 0;
string         glSettingLabels[];
string         glSettingValues[];
int            glTimerMs = 0;


int OnInit()
{
   ResetSettings();
   if (!IsValidChannel(Channel)) {
      Alert("TradeRelay Receiver: the channel name can only contain letters, digits, - and _ (up to 32 characters)");
      return INIT_PARAMETERS_INCORRECT;
   }
   if (!ParseSettings()) return INIT_PARAMETERS_INCORRECT;

   glMagic = (MagicNumber > 0) ? MagicNumber : AutoMagic(Channel);
   glTrade.SetExpertMagicNumber((ulong)glMagic);
   glTrade.SetDeviationInPoints((ulong)MathMax(0, MarketOrderSlippageParameter));
   glTrade.LogLevel(LOG_LEVEL_ERRORS);

   glStartTime = TimeLocal();
   glLastCleanup = TimeLocal();
   glLastLogReset = TimeLocal();
   glTimerMs = MathMax(50, PollIntervalMs);
   EventSetMillisecondTimer(glTimerMs);

   BuildSettingsSummary();
   StartDashboard();
   SetStatus("Starting", "Starting", DASH_NEUTRAL);

   // The app's settings, if it has any for this account, replace the inputs
   FolderCreate(TR_FOLDER + "\\app", FILE_COMMON);
   ResetAppLink(UseAppSettings);
   CheckAppSettings();
   WriteAppStatus();
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   EventKillTimer();
   WriteAppStatus(false);
   glDashboard.Destroy();
}

// Clicking the dashboard collapses or expands it
void OnChartEvent(const int id, const long& lparam, const double& dparam, const string& sparam)
{
   if (id == CHARTEVENT_OBJECT_CLICK && glDashboard.IsPanel(sparam)) {
      glDashboard.ToggleCollapsed();
      ShowPanel(true);
   }
}

void OnTimer()
{
   CheckAppSettings();
   if (glIdleReason == "") {
      Receive();
   } else {
      CollectCopies();
      SetStatus(glIdleReason, "Idle", DASH_NEUTRAL);
   }
   WriteAppStatus();
}

void Receive()
{
   CollectCopies();
   DetectClosedCopies();

   bool haveSnapshot = ReadSnapshot();
   CheckHeartbeatAlert(haveSnapshot);

   string reason = "";
   if (!CanTrade(reason)) {
      SetStatus("Paused: " + reason, "Paused", DASH_WARNING);
      return;
   }

   // Account protection and trailing stops work whether or not the sender is running
   CheckAccountProtection();
   if (glHalted) {
      CloseAllCopies();
      SetStatus("Stopped and closed its trades: " + glHaltReason + ". Re-attach the EA to restart.", "Stopped", DASH_ERROR);
      return;
   }
   ApplyTrailingStops();

   // Never close anything on the strength of an old or incomplete snapshot
   if (!haveSnapshot) {
      SetStatus("Waiting for a sender on channel \"" + Channel + "\"", "Waiting", DASH_WARNING);
      return;
   }
   long age = (long)TimeGMT() - glSnapTime;
   if (age > MaxHeartbeatAgeSeconds) {
      SetStatus(StringFormat("Paused: the sender hasn't updated for %I64d seconds", age), "Paused", DASH_WARNING);
      return;
   }
   if (!glSnapReady) {
      SetStatus("Paused: the sender is disconnected, starting up or stopped", "Paused", DASH_WARNING);
      return;
   }

   if (glLockedLogin == 0) glLockedLogin = glSnapLogin;
   if (glSnapLogin != glLockedLogin) {
      string msg = StringFormat("Paused: the sender switched from account #%I64d to #%I64d. Re-attach the receiver to accept the new account.", glLockedLogin, glSnapLogin);
      if (LogOnce("login" + IntegerToString(glSnapLogin), msg)) Alert("TradeRelay Receiver: " + msg);
      SetStatus(msg, "Paused", DASH_ERROR);
      return;
   }

   Synchronise();
   SetStatus(StringFormat("Copying trades from #%I64d", glSnapLogin), "Copying", DASH_OK);
}


/* *************************************************************************************
Settings
************************************************************************************* */

bool ParseSettings()
{
   ParseFilterList(PermittedSymbols, glPermittedSymbols, glPermittedExclude);

   ArrayResize(glIgnoredTickets, 0);
   string tickets[];
   bool unused = false;
   ParseFilterList(IgnoreExitSignalsForTicketIds, tickets, unused);
   for (int i = 0; i < ArraySize(tickets); i++) {
      ArrayResize(glIgnoredTickets, i + 1);
      glIgnoredTickets[i] = (ulong)StringToInteger(tickets[i]);
   }

   if (!ParseKeyValues(CustomPipSizes, glPipSymbols, glPipSizes)) {
      Alert("TradeRelay Receiver: CustomPipSizes should look like XAUUSD=0.1,GER40=1");
      return false;
   }
   if (!ParseKeyValues(CustomLotMultipliers, glLotMultiplierSymbols, glLotMultiplierValues)) {
      Alert("TradeRelay Receiver: CustomLotMultipliers should look like GER40.cash=0.1");
      return false;
   }
   if (!ParseSymbolMap(CustomSymbolMappings)) {
      Alert("TradeRelay Receiver: CustomSymbolMappings should look like EURUSDC=EURUSD,US30C=US30.cash");
      return false;
   }

   ArrayResize(glTimeList, 0);
   ArrayResize(glTimeStart, 0);
   ArrayResize(glTimeEnd, 0);
   string times[8];
   times[0] = IncludeTradingTimes;
   times[1] = Sunday_TradingTimes;
   times[2] = Monday_TradingTimes;
   times[3] = Tuesday_TradingTimes;
   times[4] = Wednesday_TradingTimes;
   times[5] = Thursday_TradingTimes;
   times[6] = Friday_TradingTimes;
   times[7] = Saturday_TradingTimes;
   for (int i = 0; i < 8; i++) {
      if (!ParseTradingTimes(times[i], i)) {
         Alert("TradeRelay Receiver: trading times should look like 7:15-11,14,22-2 (\"" + times[i] + "\")");
         return false;
      }
   }

   if (PreventPartialExits && IgnorePartialExits) Print("PreventPartialExits is on, so IgnorePartialExits has no effect");
   return true;
}

void StartDashboard()
{
   glDashboard.Destroy();
   glDashboard.Init("TradeRelayReceiver", "TradeRelay Receiver", "v" + TR_VERSION, DashboardCorner, DashboardScale,
                    BackgroundColour, LabelColour, AccentColour);
}

// Takes up new settings from the TradeRelay app, in place of the inputs
void CheckAppSettings()
{
   if (!UseAppSettings) {
      NoteAppAccount();
      return;
   }

   string text = "";
   if (!AppSettingsChanged("receiver", text)) return;

   string oldChannel = Channel;
   long oldMagic = glMagic;

   ResetSettings();
   glAppError = "";
   glIdleReason = "";
   if (text != "" && !ApplyAppSettings(text)) {
      glIdleReason = "The app's settings can't be used: " + glAppError;
   } else if (Channel == "") {
      glIdleReason = "Not connected to a sender in the TradeRelay app";
   } else if (!IsValidChannel(Channel)) {
      glIdleReason = "The channel name can only contain letters, digits, - and _ (up to 32 characters)";
   } else if (!ParseSettings()) {
      glIdleReason = "The app's settings can't be used: see the Experts tab";
   }

   // Idle keeps the old magic number, so that the old copies still show in the app
   if (glIdleReason == "") glMagic = (MagicNumber > 0) ? MagicNumber : AutoMagic(Channel);
   glTrade.SetExpertMagicNumber((ulong)glMagic);
   glTrade.SetDeviationInPoints((ulong)MathMax(0, MarketOrderSlippageParameter));

   // A different channel means a different sender: forget what the old one was doing
   if (Channel != oldChannel) {
      glSnapTime = 0;
      glSnapReady = false;
      ArrayResize(glSnapSymbols, 0);
      ArrayResize(glSnapItems, 0);
      glStartTime = TimeLocal();
      glHeartbeatAlerted = false;
   }

   // The old copies keep the old magic number, so they stay open and this receiver leaves
   // them alone. With a fixed MagicNumber they look like copies of the new sender's trades
   // and would be closed, so the check on the sender's account stays on and pauses instead.
   if (glMagic != oldMagic) {
      glLockedLogin = 0;
      glHavePrevCopies = false;
   }

   ArrayResize(glResolvedFrom, 0);
   ArrayResize(glResolvedTo, 0);

   int timerMs = MathMax(50, PollIntervalMs);
   if (timerMs != glTimerMs) {
      EventKillTimer();
      EventSetMillisecondTimer(timerMs);
      glTimerMs = timerMs;
   }

   BuildSettingsSummary();
   StartDashboard();
   glLastPanel = 0;
   Print(text == "" ? "Using the settings from the inputs" : "Using settings from the TradeRelay app, revision " + IntegerToString(glAppRevision));
}

// Tells the app what this receiver is doing, once a second
void WriteAppStatus(bool running = true)
{
   if (glAppKey == "") return;
   WriteAppSettingsInForce("receiver", SettingsText());
   if (running && GetTickCount64() - glAppStatusTime < 1000) return;
   glAppStatusTime = GetTickCount64();

   int ctCopies = ArraySize(glCopies);
   double open = 0;
   for (int i = 0; i < ctCopies; i++) open += glCopies[i].profit;

   string text = AppStatusCommon("receiver", running, UseAppSettings, glStatus, glStatusBadge, glStatusLevel);
   text += StatusLine("channel", Channel);
   text += StatusLine("magic", IntegerToString(glMagic));
   text += StatusLine("senderLogin", IntegerToString(glSnapLogin));
   text += StatusLine("senderTime", IntegerToString(glSnapTime));
   text += StatusLine("senderItems", IntegerToString(ArraySize(glSnapItems)));
   text += StatusLine("copies", IntegerToString(ctCopies));
   text += StatusLine("openPnl", DoubleToString(open, 2));
   text += StatusLine("closedToday", DoubleToString(ClosedProfitToday(), 2));
   text += StatusLine("halted", glHalted ? "1" : "0");
   text += StatusLine("lastAction", glLastAction);
   for (int i = 0; i < ctCopies; i++) {
      text += StringFormat("copy=%s|%s|%s|%d|%s|%s|%s|%s|%s\n", IdToString(glCopies[i].ticket), IdToString(glCopies[i].senderId), glCopies[i].symbol, glCopies[i].type,
                           DoubleToString(glCopies[i].volume, 2), DoubleToString(glCopies[i].price, 8), DoubleToString(glCopies[i].sl, 8),
                           DoubleToString(glCopies[i].tp, 8), DoubleToString(glCopies[i].profit, 2));
   }
   text += "END\n";
   WriteCommonText(AppFile(glAppKey, "receiver", "status"), text);
}

// A stable magic number from the channel name, so each channel gets its own
long AutoMagic(string channel)
{
   ulong hash = 5381;
   int len = StringLen(channel);
   for (int i = 0; i < len; i++) hash = ((hash << 5) + hash + StringGetCharacter(channel, i)) & 0xFFFFFFFF;
   return 100000000 + (long)(hash % 900000000);
}

double Pip(string symbol)
{
   return PipSize(symbol, glPipSymbols, glPipSizes);
}

bool IsIgnoredTicket(ulong ticket)
{
   int sz = ArraySize(glIgnoredTickets);
   for (int i = 0; i < sz; i++) {
      if (glIgnoredTickets[i] == ticket) return true;
   }
   return false;
}

// "14" is 14:00-14:59, "2:45" is 02:45:00-02:45:59, "7:15-11" is 07:15-11:59
bool ParseTimePoint(string token, bool isEnd, int& seconds)
{
   string hm[];
   int ct = StringSplit(Trim(token), ':', hm);
   if (ct < 1 || ct > 2 || Trim(hm[0]) == "") return false;

   int hours = (int)StringToInteger(hm[0]);
   if (hours < 0 || hours > 24) return false;
   if (ct == 1) {
      seconds = hours * 3600 + (isEnd ? 3599 : 0);
   } else {
      int minutes = (int)StringToInteger(hm[1]);
      if (minutes < 0 || minutes > 59) return false;
      seconds = hours * 3600 + minutes * 60 + (isEnd ? 59 : 0);
   }
   seconds = MathMin(seconds, 86399);
   return true;
}

bool ParseTradingTimes(string spec, int list)
{
   spec = Trim(spec);
   glTimeListUsed[list] = (spec != "");
   StringReplace(spec, ";", ",");

   string parts[];
   int ctParts = StringSplit(spec, ',', parts);
   for (int i = 0; i < ctParts; i++) {
      string entry = Trim(parts[i]);
      if (entry == "") continue;

      string range[];
      int ctRange = StringSplit(entry, '-', range);
      if (ctRange < 1 || ctRange > 2) return false;

      int start = 0, end = 0;
      if (!ParseTimePoint(range[0], false, start) || !ParseTimePoint(range[ctRange - 1], true, end)) return false;

      int sz = ArraySize(glTimeList);
      ArrayResize(glTimeList, sz + 1);
      ArrayResize(glTimeStart, sz + 1);
      ArrayResize(glTimeEnd, sz + 1);
      glTimeList[sz] = list;
      glTimeStart[sz] = start;
      glTimeEnd[sz] = end;
   }
   return true;
}

bool InTradingTimes(int list, int secondOfDay)
{
   if (!glTimeListUsed[list]) return true;

   int sz = ArraySize(glTimeList);
   for (int i = 0; i < sz; i++) {
      if (glTimeList[i] != list) continue;
      bool inside = (glTimeStart[i] <= glTimeEnd[i])
                    ? (secondOfDay >= glTimeStart[i] && secondOfDay <= glTimeEnd[i])
                    : (secondOfDay >= glTimeStart[i] || secondOfDay <= glTimeEnd[i]);   // e.g. 22-2, across midnight
      if (inside) return true;
   }
   return false;
}

bool IsTradingTime()
{
   MqlDateTime now;
   TimeToStruct(TimeTradeServer(), now);
   int secondOfDay = now.hour * 3600 + now.min * 60 + now.sec;
   return InTradingTimes(0, secondOfDay) && InTradingTimes(1 + now.day_of_week, secondOfDay);
}


/* *************************************************************************************
Reading the sender's snapshot
************************************************************************************* */

bool ReadSnapshot()
{
   int h = FileOpen(SnapshotFile(Channel), FILE_READ | FILE_BIN | FILE_COMMON | FILE_SHARE_READ | FILE_SHARE_WRITE);
   if (h == INVALID_HANDLE) return false;

   uchar bytes[];
   int size = (int)FileSize(h);
   int read = (size > 0) ? (int)FileReadArray(h, bytes, 0, size) : 0;
   FileClose(h);
   if (read <= 0) return false;

   string lines[];
   int ctLines = StringSplit(CharArrayToString(bytes, 0, read, CP_UTF8), '\n', lines);

   ArrayResize(glSnapSymbols, 0);
   ArrayResize(glSnapItems, 0);
   long headerSequence = -1, endSequence = -2;

   for (int i = 0; i < ctLines; i++) {
      string line = lines[i];
      StringTrimRight(line);
      if (line == "") continue;

      string f[];
      int ct = StringSplit(line, '|', f);

      if (f[0] == "HDR" && ct >= 11) {
         if (StringToInteger(f[1]) != TR_PROTOCOL_VERSION) {
            LogOnce("version", "The sender uses a different TradeRelay version; update both EAs together");
            return false;
         }
         if (StringCompare(f[2], Channel, false) != 0) return false;
         headerSequence = StringToInteger(f[3]);
         glSnapTime = StringToInteger(f[4]);
         glSnapReady = (f[5] == "1");
         glSnapLogin = StringToInteger(f[6]);
         glSnapBalance = StringToDouble(f[7]);
         glSnapEquity = StringToDouble(f[8]);
         glSnapCurrency = f[9];
         glSnapAtMarket = (f[10] == "1");

      } else if (f[0] == "SYM" && ct >= 6) {
         int idx = ArraySize(glSnapSymbols);
         ArrayResize(glSnapSymbols, idx + 1);
         glSnapSymbols[idx].name = f[1];
         glSnapSymbols[idx].profitCurrency = f[2];
         glSnapSymbols[idx].spread = StringToDouble(f[3]);
         glSnapSymbols[idx].commissionDistance = StringToDouble(f[4]);
         glSnapSymbols[idx].contractSize = StringToDouble(f[5]);

      } else if (f[0] == "ITEM" && ct >= 12) {
         int idx = ArraySize(glSnapItems);
         ArrayResize(glSnapItems, idx + 1);
         glSnapItems[idx].id = (ulong)StringToInteger(f[1]);
         glSnapItems[idx].symbol = f[2];
         glSnapItems[idx].type = (int)StringToInteger(f[3]);
         glSnapItems[idx].volume = StringToDouble(f[4]);
         glSnapItems[idx].initialVolume = StringToDouble(f[5]);
         glSnapItems[idx].price = StringToDouble(f[6]);
         glSnapItems[idx].sl = StringToDouble(f[7]);
         glSnapItems[idx].tp = StringToDouble(f[8]);
         glSnapItems[idx].signalAge = StringToInteger(f[9]);
         glSnapItems[idx].expirySeconds = StringToInteger(f[10]);
         glSnapItems[idx].comment = StringSubstr(f[11], 2);

      } else if (f[0] == "END" && ct >= 2) {
         endSequence = StringToInteger(f[1]);
      }
   }

   // A complete snapshot has matching header and end records
   if (headerSequence < 0 || headerSequence != endSequence) return false;
   glSnapSequence = headerSequence;
   return true;
}

int FindSenderItem(ulong id)
{
   int sz = ArraySize(glSnapItems);
   for (int i = 0; i < sz; i++) {
      if (glSnapItems[i].id == id) return i;
   }
   return -1;
}

int FindSenderSymbol(string name)
{
   int sz = ArraySize(glSnapSymbols);
   for (int i = 0; i < sz; i++) {
      if (glSnapSymbols[i].name == name) return i;
   }
   return -1;
}


/* *************************************************************************************
This account's copies
************************************************************************************* */

bool CanTrade(string& reason)
{
   if (!TerminalInfoInteger(TERMINAL_CONNECTED))      {reason = "this terminal isn't connected to the broker"; return false;}
   if (!TerminalInfoInteger(TERMINAL_TRADE_ALLOWED))  {reason = "Algo Trading is turned off in the terminal"; return false;}
   if (!MQLInfoInteger(MQL_TRADE_ALLOWED))            {reason = "algo trading isn't allowed in this EA's settings"; return false;}
   if (!AccountInfoInteger(ACCOUNT_TRADE_ALLOWED) || !AccountInfoInteger(ACCOUNT_TRADE_EXPERT)) {reason = "this account doesn't allow EA trading"; return false;}
   if (AccountInfoInteger(ACCOUNT_MARGIN_MODE) != ACCOUNT_MARGIN_MODE_RETAIL_HEDGING) {reason = "the receiver needs a hedging account"; return false;}
   return true;
}

void CollectCopies()
{
   ArrayResize(glCopies, 0);

   int ctPositions = PositionsTotal();
   for (int i = 0; i < ctPositions; i++) {
      ulong ticket = PositionGetTicket(i);
      if (ticket == 0 || PositionGetInteger(POSITION_MAGIC) != glMagic) continue;

      string comment = PositionGetString(POSITION_COMMENT);
      ulong senderId = SenderIdFromComment(comment);
      if (senderId == 0) senderId = MappedSenderId(ticket);
      if (senderId == 0) {
         LogOnce("unknown" + IdToString(ticket), "Position #" + IdToString(ticket) + " has this receiver's magic number but no sender ID; leaving it alone");
         continue;
      }

      int idx = AddCopy(ticket, senderId, false, (int)PositionGetInteger(POSITION_TYPE), PositionGetString(POSITION_SYMBOL));
      glCopies[idx].positionId = PositionGetInteger(POSITION_IDENTIFIER);
      glCopies[idx].volume = PositionGetDouble(POSITION_VOLUME);
      glCopies[idx].price = PositionGetDouble(POSITION_PRICE_OPEN);
      glCopies[idx].sl = PositionGetDouble(POSITION_SL);
      glCopies[idx].tp = PositionGetDouble(POSITION_TP);
      glCopies[idx].openTime = (datetime)PositionGetInteger(POSITION_TIME);
      glCopies[idx].comment = comment;
      glCopies[idx].profit = PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
   }

   int ctOrders = OrdersTotal();
   for (int i = 0; i < ctOrders; i++) {
      ulong ticket = OrderGetTicket(i);
      if (ticket == 0 || OrderGetInteger(ORDER_MAGIC) != glMagic) continue;

      int type = (int)OrderGetInteger(ORDER_TYPE);
      if (type < ORDER_TYPE_BUY_LIMIT || type > ORDER_TYPE_SELL_STOP) continue;

      string comment = OrderGetString(ORDER_COMMENT);
      ulong senderId = SenderIdFromComment(comment);
      if (senderId == 0) senderId = MappedSenderId(ticket);
      if (senderId == 0) continue;

      int idx = AddCopy(ticket, senderId, true, type, OrderGetString(ORDER_SYMBOL));
      glCopies[idx].isLinkedOrder = GlobalVariableCheck(GVName("lim", ticket));
      glCopies[idx].volume = OrderGetDouble(ORDER_VOLUME_CURRENT);
      glCopies[idx].price = OrderGetDouble(ORDER_PRICE_OPEN);
      glCopies[idx].sl = OrderGetDouble(ORDER_SL);
      glCopies[idx].tp = OrderGetDouble(ORDER_TP);
      glCopies[idx].openTime = (datetime)OrderGetInteger(ORDER_TIME_SETUP);
      glCopies[idx].comment = comment;
   }
}

int AddCopy(ulong ticket, ulong senderId, bool isPending, int type, string symbol)
{
   int idx = ArraySize(glCopies);
   ArrayResize(glCopies, idx + 1);
   glCopies[idx].ticket = ticket;
   glCopies[idx].positionId = 0;
   glCopies[idx].senderId = senderId;
   glCopies[idx].isPending = isPending;
   glCopies[idx].isLinkedOrder = false;
   glCopies[idx].type = type;
   glCopies[idx].symbol = symbol;
   glCopies[idx].profit = 0;
   return idx;
}

void CopyRecord(ReceiverCopy& to, ReceiverCopy& from)
{
   to.ticket = from.ticket;
   to.positionId = from.positionId;
   to.senderId = from.senderId;
   to.isPending = from.isPending;
   to.isLinkedOrder = from.isLinkedOrder;
   to.type = from.type;
   to.symbol = from.symbol;
   to.volume = from.volume;
   to.price = from.price;
   to.sl = from.sl;
   to.tp = from.tp;
   to.openTime = from.openTime;
   to.comment = from.comment;
   to.profit = from.profit;
}

bool HasCopy(ulong senderId)
{
   int sz = ArraySize(glCopies);
   for (int i = 0; i < sz; i++) {
      if (glCopies[i].senderId == senderId) return true;
   }
   return false;
}

bool HasCopyTicket(ulong ticket)
{
   int sz = ArraySize(glCopies);
   for (int i = 0; i < sz; i++) {
      if (glCopies[i].ticket == ticket) return true;
   }
   return false;
}

ulong SenderIdFromComment(string comment)
{
   if (StringFind(comment, TR_COMMENT_PREFIX) != 0) return 0;
   return (ulong)StringToInteger(StringSubstr(comment, StringLen(TR_COMMENT_PREFIX)));
}

// Copies which have disappeared since the last pass have closed (or been deleted)
void DetectClosedCopies()
{
   if (glHavePrevCopies) {
      int ctPrev = ArraySize(glPrevCopies);
      for (int i = 0; i < ctPrev; i++) {
         if (!HasCopyTicket(glPrevCopies[i].ticket)) OnCopyClosed(glPrevCopies[i]);
      }
   }

   int ctCopies = ArraySize(glCopies);
   ArrayResize(glPrevCopies, ctCopies);
   for (int i = 0; i < ctCopies; i++) CopyRecord(glPrevCopies[i], glCopies[i]);
   glHavePrevCopies = true;
}

void OnCopyClosed(ReceiverCopy& copy)
{
   AlertInfo info;
   FillAlertInfo(info, copy);
   info.deleted = copy.isPending;
   info.closeTime = TimeCurrent();

   if (!copy.isPending && copy.positionId > 0 && HistorySelectByPosition(copy.positionId)) {
      int ctDeals = HistoryDealsTotal();
      for (int i = 0; i < ctDeals; i++) {
         ulong deal = HistoryDealGetTicket(i);
         info.profit += HistoryDealGetDouble(deal, DEAL_PROFIT);
         info.swap += HistoryDealGetDouble(deal, DEAL_SWAP);
         info.commission += HistoryDealGetDouble(deal, DEAL_COMMISSION) + HistoryDealGetDouble(deal, DEAL_FEE);

         long entry = HistoryDealGetInteger(deal, DEAL_ENTRY);
         if (entry == DEAL_ENTRY_OUT || entry == DEAL_ENTRY_OUT_BY) {
            info.closePrice = HistoryDealGetDouble(deal, DEAL_PRICE);
            info.closeTime = (datetime)HistoryDealGetInteger(deal, DEAL_TIME);
         } else if (entry == DEAL_ENTRY_IN) {
            info.lots = MathMax(info.lots, HistoryDealGetDouble(deal, DEAL_VOLUME));
         }
      }
   }

   Log(StringFormat("%s #%s %s %s (sender trade %s)%s", copy.isPending ? "Pending order" : "Position", IdToString(copy.ticket),
                    copy.symbol, copy.isPending ? "has gone" : "has closed", IdToString(copy.senderId),
                    copy.isPending ? "" : StringFormat(", p/l %s", DoubleToString(info.profit + info.swap + info.commission, 2))));
   if (ClosedOrders_AlertOnScreen) Alert(FillTemplate(OrderClose_ScreenAlertText, info));
   if (ClosedOrders_AlertByEmail) SendMail(FillTemplate(OrderClose_EmailSubjectLine, info), FillTemplate(OrderClose_EmailBody, info));
}


/* *************************************************************************************
Synchronising this account with the sender
************************************************************************************* */

void Synchronise()
{
   // Manage the trades already copied
   int ctCopies = ArraySize(glCopies);
   for (int i = 0; i < ctCopies; i++) {
      if (IsIgnoredTicket(glCopies[i].ticket)) continue;

      int idx = FindSenderItem(glCopies[i].senderId);
      if (idx < 0) {
         if (glCopies[i].isPending) {
            CloseCopy(glCopies[i], "the sender's order has gone");
         } else if (!IgnoreAllExitSignals) {
            CloseCopy(glCopies[i], "the sender's trade has closed");
         }
      } else {
         ManageCopy(glCopies[i], glSnapItems[idx]);
      }
   }

   // Copy new sender trades. A "done" record means this sender trade has already been
   // copied (or deliberately skipped), so a copy which has since closed on this
   // account, e.g. at its s/l, is not opened again.
   int ctItems = ArraySize(glSnapItems);
   for (int i = 0; i < ctItems; i++) {
      if (HasCopy(glSnapItems[i].id)) continue;
      if (IsDone(glSnapItems[i].id)) continue;

      // Connected in the app to copy only new trades: leave what the sender offered before that
      if (glAppLinkedAt > 0 && glSnapItems[i].signalAge >= 0 && glSnapTime - glSnapItems[i].signalAge < glAppLinkedAt) {
         SetDone(glSnapItems[i].id);
         Log("Not copying sender trade " + IdToString(glSnapItems[i].id) + ": it was open before this receiver was connected in the app");
         continue;
      }
      OpenCopy(glSnapItems[i]);
   }

   if (TimeLocal() - glLastCleanup >= 60) {
      CleanUp();
      glLastCleanup = TimeLocal();
   }
}

int InvertType(int type)
{
   switch (type) {
      case ORDER_TYPE_BUY:        return ORDER_TYPE_SELL;
      case ORDER_TYPE_SELL:       return ORDER_TYPE_BUY;
      case ORDER_TYPE_BUY_LIMIT:  return ORDER_TYPE_SELL_STOP;     // below price, so a sell becomes a stop
      case ORDER_TYPE_SELL_LIMIT: return ORDER_TYPE_BUY_STOP;
      case ORDER_TYPE_BUY_STOP:   return ORDER_TYPE_SELL_LIMIT;    // above price, so a sell becomes a limit
      case ORDER_TYPE_SELL_STOP:  return ORDER_TYPE_BUY_LIMIT;
   }
   return type;
}

// The order type this account uses for a sender order type
int CopyType(int senderType)
{
   return InvertTrades ? InvertType(senderType) : senderType;
}

void ManageCopy(ReceiverCopy& copy, SenderItem& item)
{
   bool senderIsPosition = (item.type == ORDER_TYPE_BUY || item.type == ORDER_TYPE_SELL);
   int expectedType = CopyType(item.type);

   if (!copy.isPending) {
      if (senderIsPosition && expectedType != copy.type) {
         if (!IgnoreAllExitSignals) CloseCopy(copy, "the sender's position changed direction");
         return;
      }
      if (senderIsPosition) {
         SyncPartialClose(copy, item);
      } else if (RequireSenderFillWithinMinutes > 0 && TimeCurrent() - copy.openTime >= RequireSenderFillWithinMinutes * 60) {
         CloseCopy(copy, "the sender's pending order hasn't filled within RequireSenderFillWithinMinutes");
         return;
      }
      SyncStops(copy, item);

   } else if (copy.isLinkedOrder) {
      // Limit/stop order standing in for a sender position; waits to fill
      SyncStops(copy, item);

   } else if (senderIsPosition) {
      ConvertPendingToMarket(copy, item);

   } else if (expectedType != copy.type) {
      CloseCopy(copy, "the sender's pending order changed type");

   } else {
      SyncStops(copy, item);
   }
}

void CloseCopy(ReceiverCopy& copy, string reason)
{
   string key = "c" + IdToString(copy.ticket);
   if (!CanAttempt(key)) return;

   glTrade.SetTypeFillingBySymbol(copy.symbol);
   bool ok = copy.isPending ? glTrade.OrderDelete(copy.ticket) : glTrade.PositionClose(copy.ticket, (ulong)MathMax(0, MarketOrderSlippageParameter));

   string what = (copy.isPending ? "pending order #" : "position #") + IdToString(copy.ticket);
   if (ok && TradeOK()) {
      ClearAttempts(key);
      Log("Closing " + what + " because " + reason);
   } else {
      RecordFailure(key, 1000);
      Problem("close" + IdToString(copy.ticket), "Couldn't close " + what + " (" + reason + "): " + TradeError());
   }
}

void CloseAllCopies()
{
   int ctCopies = ArraySize(glCopies);
   for (int i = 0; i < ctCopies; i++) {
      if (!IsIgnoredTicket(glCopies[i].ticket)) CloseCopy(glCopies[i], "trading has stopped: " + glHaltReason);
   }
}

// Closes the same fraction of this position as the sender has closed of its own
void SyncPartialClose(ReceiverCopy& copy, SenderItem& item)
{
   if (IgnoreAllExitSignals) return;
   if (item.initialVolume <= 0 || item.volume >= item.initialVolume - 0.00000001) return;

   if (PreventPartialExits) {
      CloseCopy(copy, "the sender partially closed its trade (PreventPartialExits)");
      return;
   }
   if (IgnorePartialExits) return;

   double step = SymbolInfoDouble(copy.symbol, SYMBOL_VOLUME_STEP);
   double minLots = SymbolInfoDouble(copy.symbol, SYMBOL_VOLUME_MIN);
   double initial = GetReceiverInitialVolume(copy, item.id);
   if (step <= 0 || initial <= 0) return;

   // Keep at least the minimum lot size until the sender closes the rest
   double target = MathRound(initial * item.volume / item.initialVolume / step) * step;
   if (target < minLots) target = minLots;

   double toClose = NormalizeDouble(MathRound((copy.volume - target) / step) * step, 8);
   if (toClose < step / 2) return;

   string key = "p" + IdToString(copy.ticket);
   if (!CanAttempt(key)) return;

   glTrade.SetTypeFillingBySymbol(copy.symbol);
   if (glTrade.PositionClosePartial(copy.ticket, toClose, (ulong)MathMax(0, MarketOrderSlippageParameter)) && TradeOK()) {
      ClearAttempts(key);
      Log(StringFormat("Partially closed %s lots of #%s to match the sender", DoubleToString(toClose, 2), IdToString(copy.ticket)));
   } else {
      RecordFailure(key, 1000);
      Problem("partial" + IdToString(copy.ticket), "Couldn't partially close #" + IdToString(copy.ticket) + ": " + TradeError());
   }
}

// Lots this account originally opened for the sender trade: recorded when the
// copy was placed, else read from the position's deals
double GetReceiverInitialVolume(ReceiverCopy& copy, ulong senderId)
{
   string name = GVName("ivol", senderId);
   if (GlobalVariableCheck(name)) return GlobalVariableGet(name);

   double initial = 0;
   if (copy.positionId > 0 && HistorySelectByPosition(copy.positionId)) {
      int ctDeals = HistoryDealsTotal();
      for (int i = 0; i < ctDeals; i++) {
         ulong deal = HistoryDealGetTicket(i);
         if (HistoryDealGetInteger(deal, DEAL_ENTRY) == DEAL_ENTRY_IN) initial += HistoryDealGetDouble(deal, DEAL_VOLUME);
      }
   }

   // Unknown: better to skip the partial close than to close the wrong amount
   if (initial < copy.volume) return 0;
   return initial;
}

// Mirrors the sender's s/l (with the cost buffer and limits), t/p and pending entry price
void SyncStops(ReceiverCopy& copy, SenderItem& item)
{
   if (!MirrorSLandTPChanges) return;

   double price = copy.price;
   if (copy.isPending && !copy.isLinkedOrder) price = NormalisePrice(copy.symbol, item.price);

   double senderSL = InvertTrades ? item.tp : item.sl;
   double senderTP = InvertTrades ? item.sl : item.tp;

   double sl = copy.sl;
   if (TrailingStopPips <= 0 && FixedSLPips <= 0) {
      sl = ClampSL(copy.symbol, copy.type, price, DesiredSL(item.id, item.symbol, copy.symbol, copy.type, senderSL));
   }
   double tp = copy.tp;
   if (FixedTPPips <= 0) tp = ClampTP(copy.symbol, copy.type, price, DesiredTP(item.id, item.symbol, copy.symbol, copy.type, senderTP, price));

   if (IsSamePrice(copy.symbol, sl, copy.sl) && IsSamePrice(copy.symbol, tp, copy.tp) && IsSamePrice(copy.symbol, price, copy.price)) return;

   string key = "m" + IdToString(copy.ticket);
   if (!CanAttempt(key)) return;

   bool ok;
   if (copy.isPending) {
      if (!OrderSelect(copy.ticket)) return;
      ENUM_ORDER_TYPE_TIME typeTime = (ENUM_ORDER_TYPE_TIME)OrderGetInteger(ORDER_TYPE_TIME);
      datetime expiration = (datetime)OrderGetInteger(ORDER_TIME_EXPIRATION);
      ok = glTrade.OrderModify(copy.ticket, price, sl, tp, typeTime, expiration);
   } else {
      ok = glTrade.PositionModify(copy.ticket, sl, tp);
   }

   if (ok && TradeOK()) {
      ClearAttempts(key);
      Log(StringFormat("Updated #%s: s/l %s, t/p %s%s", IdToString(copy.ticket), PriceText(copy.symbol, sl), PriceText(copy.symbol, tp),
                       copy.isPending ? ", entry " + PriceText(copy.symbol, price) : ""));
   } else {
      RecordFailure(key, 2000);
      Problem("modify" + IdToString(copy.ticket), "Couldn't update #" + IdToString(copy.ticket) + ": " + TradeError());
   }
}

// The sender's pending order has filled but this account's hasn't: replace it with a
// market order, subject to the usual slippage settings
void ConvertPendingToMarket(ReceiverCopy& copy, SenderItem& item)
{
   string key = "x" + IdToString(copy.ticket);
   if (!CanAttempt(key)) return;

   if (!glTrade.OrderDelete(copy.ticket) || !TradeOK()) {
      RecordFailure(key, 1000);
      return;
   }

   Log("The sender's pending order " + IdToString(item.id) + " has filled; replacing pending order #" + IdToString(copy.ticket) + " with a market order");
   ClearDone(item.id);
   OpenCopy(item);
}

// Classic trailing stop. Moves in steps of a tenth of the distance (at least a pip),
// at most once a second, to avoid flooding the broker with modifications.
void ApplyTrailingStops()
{
   if (TrailingStopPips <= 0) return;

   int ctCopies = ArraySize(glCopies);
   for (int i = 0; i < ctCopies; i++) {
      if (glCopies[i].isPending || IsIgnoredTicket(glCopies[i].ticket)) continue;

      string symbol = glCopies[i].symbol;
      MqlTick tick;
      if (!SymbolInfoTick(symbol, tick) || tick.bid <= 0) continue;

      double pip = Pip(symbol);
      double distance = TrailingStopPips * pip;
      double step = MathMax(pip, distance / 10);
      bool isBuy = (glCopies[i].type == ORDER_TYPE_BUY);
      double sl = NormalisePrice(symbol, isBuy ? tick.bid - distance : tick.ask + distance);
      double current = glCopies[i].sl;

      bool better = (current <= 0) || (isBuy ? sl >= current + step : sl <= current - step);
      if (!better) continue;

      string key = "t" + IdToString(glCopies[i].ticket);
      if (!CanAttempt(key)) continue;

      if (glTrade.PositionModify(glCopies[i].ticket, sl, glCopies[i].tp) && TradeOK()) {
         glCopies[i].sl = sl;   // so that a t/p update later in this pass keeps the new s/l
         Throttle(key, 1000);
      } else {
         RecordFailure(key, 2000);
         Problem("trail" + IdToString(glCopies[i].ticket), "Couldn't move the trailing stop on #" + IdToString(glCopies[i].ticket) + ": " + TradeError());
      }
   }
}


/* *************************************************************************************
Opening copies
************************************************************************************* */

void OpenCopy(SenderItem& item)
{
   bool senderMarket = (item.type == ORDER_TYPE_BUY || item.type == ORDER_TYPE_SELL);
   bool senderPending = (item.type >= ORDER_TYPE_BUY_LIMIT && item.type <= ORDER_TYPE_SELL_STOP);
   if (!senderMarket && !senderPending) return;

   // The sender is holding this back: it was already open when the sender started,
   // or it is waiting for a s/l, WaitForSeconds or WaitForProfitPips
   if (item.signalAge < 0) return;

   string id = IdToString(item.id);
   string key = "o" + id;
   if (!CanAttempt(key)) return;

   if (IgnoreNewEntrySignals) {
      SetDone(item.id);
      Log("Ignoring new sender trade " + id + " (IgnoreNewEntrySignals)");
      return;
   }
   if (senderPending && !CopyPendingOrders) {
      SetDone(item.id);
      Log("Ignoring sender pending order " + id + " (CopyPendingOrders is off)");
      return;
   }

   string symbol = ResolveSymbol(item.symbol);
   if (symbol == "") {
      Reject(item, "no symbol on this account matches the sender's " + item.symbol + " (add it to CustomSymbolMappings)");
      return;
   }

   int type = CopyType(item.type);
   bool isBuy = IsBuyType(type);

   string reason = CheckEntryFilters(item, symbol, type);
   if (reason != "") {
      Reject(item, reason);
      return;
   }

   MqlTick tick;
   if (!SymbolInfoTick(symbol, tick) || tick.bid <= 0 || tick.ask <= 0) return;   // no prices yet: try again shortly

   double pip = Pip(symbol);
   if (MaxSpreadPips > 0 && tick.ask - tick.bid > MaxSpreadPips * pip) {
      Reject(item, StringFormat("the spread is %.1f pips (MaxSpreadPips is %.1f)", (tick.ask - tick.bid) / pip, MaxSpreadPips));
      return;
   }

   // Work out the order to place
   int orderType = type;
   double entry = 0;
   datetime expiration = 0;
   bool linked = false;

   if (senderPending) {
      entry = NormalisePrice(symbol, item.price);
      if (item.expirySeconds > 0) expiration = (datetime)((long)TimeTradeServer() + item.expirySeconds);

   } else if (EntryOffsetPips != 0) {
      double offset = MathAbs(EntryOffsetPips) * pip;
      if (EntryOffsetPips > 0) {
         orderType = isBuy ? ORDER_TYPE_BUY_STOP : ORDER_TYPE_SELL_STOP;
         entry = isBuy ? item.price + offset : item.price - offset;
      } else {
         orderType = isBuy ? ORDER_TYPE_BUY_LIMIT : ORDER_TYPE_SELL_LIMIT;
         entry = isBuy ? item.price - offset : item.price + offset;
      }
      entry = NormalisePrice(symbol, entry);
      linked = true;

   } else {
      entry = isBuy ? tick.ask : tick.bid;
      double slippage = isBuy ? tick.ask - item.price : item.price - tick.bid;
      bool atMarket = TradeAllOrdersAtMarket || glSnapAtMarket;

      if (!atMarket && slippage > AllowSlippagePips * pip + SymbolInfoDouble(symbol, SYMBOL_POINT) / 2) {
         if (!PlaceLimitOrderIfSlipped) {
            Reject(item, StringFormat("price is %.1f pips worse than the sender's entry (AllowSlippagePips is %.1f)", slippage / pip, AllowSlippagePips));
            return;
         }
         orderType = isBuy ? ORDER_TYPE_BUY_LIMIT : ORDER_TYPE_SELL_LIMIT;
         entry = NormalisePrice(symbol, item.price);
         if (LimitOrderExpirationMinutes > 0) expiration = (datetime)((long)TimeTradeServer() + LimitOrderExpirationMinutes * 60);
         linked = true;
         Log(StringFormat("Price is %.1f pips worse than the sender's entry; placing a limit order at %s instead", slippage / pip, PriceText(symbol, entry)));
      }
   }
   bool isMarketOrder = (orderType == ORDER_TYPE_BUY || orderType == ORDER_TYPE_SELL);

   // S/L and t/p, adjusted for spread and commission
   double senderSL = InvertTrades ? item.tp : item.sl;
   double senderTP = InvertTrades ? item.sl : item.tp;
   double slBuffer = 0, tpBuffer = 0;
   if (senderSL > 0 || senderTP > 0) CalculateCosts(item.symbol, symbol, orderType, slBuffer, tpBuffer);
   double sl = InitialSL(symbol, orderType, entry, senderSL, slBuffer);
   double tp = InitialTP(symbol, orderType, entry, senderTP, tpBuffer);

   // Lots
   string why = "";
   double lots = CalculateLots(item, symbol, entry, sl, why);
   if (lots <= 0) {
      Reject(item, why);
      return;
   }
   if (MaxCashRiskPerTrade > 0) {
      if (sl <= 0) {
         Reject(item, "it has no s/l, so its risk can't be checked against MaxCashRiskPerTrade");
         return;
      }
      double risk = lots * LossPerLot(symbol, entry, sl);
      if (risk > MaxCashRiskPerTrade) {
         Reject(item, StringFormat("it would risk %.2f at the s/l (MaxCashRiskPerTrade is %.2f)", risk, MaxCashRiskPerTrade));
         return;
      }
   }

   if (!PlaceOrder(symbol, orderType, lots, entry, sl, tp, expiration, CopyComment(item))) {
      Reject(item, "the order failed: " + TradeError());
      return;
   }

   ulong ticket = glTrade.ResultOrder();
   SetDone(item.id);
   GlobalVariableSet(GVName("ivol", item.id), lots);
   GlobalVariableSet(GVName("map", ticket), (double)item.id);
   if (linked) GlobalVariableSet(GVName("lim", ticket), 1);
   if (senderSL > 0) SaveBuffer(item.id, slBuffer, senderSL);
   if (senderTP > 0) SaveTPBuffer(item.id, tpBuffer, senderTP);
   ClearAttempts(key);

   double fillPrice = entry;
   if (isMarketOrder) {
      if (glTrade.ResultPrice() > 0) {
         fillPrice = glTrade.ResultPrice();
      } else if (PositionSelectByTicket(ticket)) {
         fillPrice = PositionGetDouble(POSITION_PRICE_OPEN);
      }
   }
   Log(StringFormat("Copied sender trade %s as #%s: %s %s lots %s @ %s, s/l %s (sender %s), t/p %s (sender %s)", id, IdToString(ticket),
                    TypeName(orderType), DoubleToString(lots, 2), symbol, PriceText(symbol, fillPrice), PriceText(symbol, sl),
                    PriceText(symbol, senderSL), PriceText(symbol, tp), PriceText(symbol, senderTP)));

   // ImmediateCloseOnSlippagePips and TrimLotsAfterSlippage: compare the fill with the price
   // quoted when the order was sent, which the lots were worked out from
   double slipped = isMarketOrder ? (isBuy ? fillPrice - entry : entry - fillPrice) : 0;
   bool closeNow = (ImmediateCloseOnSlippagePips > 0 && slipped > ImmediateCloseOnSlippagePips * pip);
   if (TrimLotsAfterSlippage && !closeNow && slipped > SymbolInfoDouble(symbol, SYMBOL_POINT) / 2) {
      lots = TrimToRisk(item, ticket, symbol, lots, entry, fillPrice, sl);
   }

   AlertInfo info;
   ZeroAlertInfo(info);
   info.ticket = ticket;
   info.positionId = (long)ticket;
   info.symbol = symbol;
   info.type = orderType;
   info.lots = lots;
   info.openTime = TimeCurrent();
   info.openPrice = fillPrice;
   info.sl = sl;
   info.tp = tp;
   info.comment = CopyComment(item);
   if (NewOrders_AlertOnScreen) Alert(FillTemplate(OrderOpen_ScreenAlertText, info));
   if (NewOrders_AlertByEmail) SendMail(FillTemplate(OrderOpen_EmailSubjectLine, info), FillTemplate(OrderOpen_EmailBody, info));

   if (closeNow) {
      ReceiverCopy copy;
      copy.ticket = ticket;
      copy.isPending = false;
      copy.symbol = symbol;
      CloseCopy(copy, StringFormat("it filled %.1f pips worse than expected (ImmediateCloseOnSlippagePips is %.1f)", slipped / pip, ImmediateCloseOnSlippagePips));
   }
}

// Reasons not to copy a new trade, or "" to go ahead
string CheckEntryFilters(SenderItem& item, string symbol, int type)
{
   if (!PassesFilterList(symbol, glPermittedSymbols, glPermittedExclude)) return symbol + " isn't allowed by PermittedSymbols";
   if (BuySellOnly == BUYSELL_BUYS_ONLY && !IsBuyType(type)) return "BuySellOnly allows buys only";
   if (BuySellOnly == BUYSELL_SELLS_ONLY && IsBuyType(type)) return "BuySellOnly allows sells only";
   if (!IsTradingTime()) return "it's outside the trading times";

   double senderLots = MathMax(item.initialVolume, item.volume);
   if (MinSenderLotSize > 0 && senderLots < MinSenderLotSize) return StringFormat("the sender's %s lots is below MinSenderLotSize", DoubleToString(senderLots, 2));
   if (MaxSenderLotSize > 0 && senderLots > MaxSenderLotSize) return StringFormat("the sender's %s lots is above MaxSenderLotSize", DoubleToString(senderLots, 2));

   if (MaxSignalAgeSeconds > 0) {
      long age = item.signalAge + ((long)TimeGMT() - glSnapTime);
      if (age > MaxSignalAgeSeconds) return StringFormat("the sender offered it %I64d seconds ago (MaxSignalAgeSeconds is %d)", age, MaxSignalAgeSeconds);
   }

   if (CheckForExistingPosition != EXISTING_OFF && HasExistingTrade(symbol, type)) return "there's already a trade on " + symbol + " (CheckForExistingPosition)";

   if (MaxOpenOrders_Total > 0 && CountOpenOrders(false) + 1 > MaxOpenOrders_Total) return "MaxOpenOrders_Total reached";
   if (MaxOpenOrders_FromCopier > 0 && CountOpenOrders(true) + 1 > MaxOpenOrders_FromCopier) return "MaxOpenOrders_FromCopier reached";
   if (MaxTradesPerDay_Total > 0 && CountTradesToday(false) >= MaxTradesPerDay_Total) return "MaxTradesPerDay_Total reached";
   if (MaxTradesPerDay_FromCopier > 0 && CountTradesToday(true) >= MaxTradesPerDay_FromCopier) return "MaxTradesPerDay_FromCopier reached";
   if (MaxLosingTradesPerDay_Total > 0 && CountLosingTradesToday(false) >= MaxLosingTradesPerDay_Total) return "MaxLosingTradesPerDay_Total reached";
   if (MaxLosingTradesPerDay_FromCopier > 0 && CountLosingTradesToday(true) >= MaxLosingTradesPerDay_FromCopier) return "MaxLosingTradesPerDay_FromCopier reached";
   return "";
}

bool HasExistingTrade(string symbol, int type)
{
   bool isBuy = IsBuyType(type);

   int ctPositions = PositionsTotal();
   for (int i = 0; i < ctPositions; i++) {
      if (PositionGetTicket(i) == 0 || PositionGetString(POSITION_SYMBOL) != symbol) continue;
      if (CheckForExistingPosition == EXISTING_ANY) return true;
      if ((PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY) == isBuy) return true;
   }

   int ctOrders = OrdersTotal();
   for (int i = 0; i < ctOrders; i++) {
      if (OrderGetTicket(i) == 0 || OrderGetString(ORDER_SYMBOL) != symbol) continue;
      int orderType = (int)OrderGetInteger(ORDER_TYPE);
      if (orderType < ORDER_TYPE_BUY_LIMIT || orderType > ORDER_TYPE_SELL_STOP) continue;
      if (CheckForExistingPosition == EXISTING_ANY) return true;
      if (IsBuyType(orderType) == isBuy) return true;
   }
   return false;
}

string CopyComment(SenderItem& item)
{
   if (UseCustomOrderComment != "") return StringSubstr(UseCustomOrderComment, 0, 31);
   if (UseOriginalOrderComments && item.comment != "") return StringSubstr(item.comment, 0, 31);
   return TR_COMMENT_PREFIX + IdToString(item.id);
}

bool IsRetryable(uint retcode)
{
   return (retcode == TRADE_RETCODE_REQUOTE || retcode == TRADE_RETCODE_PRICE_CHANGED ||
           retcode == TRADE_RETCODE_PRICE_OFF || retcode == TRADE_RETCODE_TIMEOUT);
}

// Places a market or pending order, retrying market orders after requotes and timeouts
bool PlaceOrder(string symbol, int orderType, double lots, double price, double sl, double tp, datetime expiration, string comment)
{
   glTrade.SetTypeFillingBySymbol(symbol);
   bool isMarket = (orderType == ORDER_TYPE_BUY || orderType == ORDER_TYPE_SELL);

   ENUM_ORDER_TYPE_TIME typeTime = ORDER_TIME_GTC;
   if (!isMarket && expiration > 0 && (SymbolInfoInteger(symbol, SYMBOL_EXPIRATION_MODE) & SYMBOL_EXPIRATION_SPECIFIED) != 0) {
      typeTime = ORDER_TIME_SPECIFIED;
   } else {
      expiration = 0;
   }

   int attempts = isMarket ? 1 + MathMax(0, OrderRetries) : 1;
   for (int attempt = 0; attempt < attempts; attempt++) {
      bool ok;
      if (orderType == ORDER_TYPE_BUY) {
         ok = glTrade.Buy(lots, symbol, 0, sl, tp, comment);
      } else if (orderType == ORDER_TYPE_SELL) {
         ok = glTrade.Sell(lots, symbol, 0, sl, tp, comment);
      } else {
         ok = glTrade.OrderOpen(symbol, (ENUM_ORDER_TYPE)orderType, lots, 0, price, sl, tp, typeTime, expiration, comment);
      }

      if (ok && TradeOK()) return true;
      if (!IsRetryable(glTrade.ResultRetcode())) return false;
      Sleep(100);
   }
   return false;
}

// Marks a sender trade as not to be copied, and reports why
void Reject(SenderItem& item, string reason)
{
   SetDone(item.id);

   string message = StringFormat("Not copying sender trade %s (%s %s): %s", IdToString(item.id), TypeName(item.type), item.symbol, reason);
   Log(message);
   if (RejectedOrders_AlertOnScreen) Alert("TradeRelay Receiver: " + message);
   if (RejectedOrders_AlertByEmail) SendMail(StringFormat("TradeRelay: trade not copied on a/c %I64d", AccountInfoInteger(ACCOUNT_LOGIN)), message);
}


/* *************************************************************************************
Lot sizing
************************************************************************************* */

double CalculateLots(SenderItem& item, string symbol, double entry, double sl, string& why)
{
   double senderLots = MathMax(item.initialVolume, item.volume) * LookupValue(symbol, glLotMultiplierSymbols, glLotMultiplierValues, 1.0);

   // Convert via notional volume, in case the brokers' contract sizes differ (e.g. indices)
   double contractRatio = 1;
   int s = FindSenderSymbol(item.symbol);
   double receiverContract = SymbolInfoDouble(symbol, SYMBOL_TRADE_CONTRACT_SIZE);
   if (s >= 0 && glSnapSymbols[s].contractSize > 0 && receiverContract > 0) contractRatio = glSnapSymbols[s].contractSize / receiverContract;

   double accountScale = CentAccount ? 0.01 : 1.0;
   double balance = AccountInfoDouble(ACCOUNT_BALANCE);
   double equity = AccountInfoDouble(ACCOUNT_EQUITY);
   double lots = 0;
   bool fixedSize = false;

   switch (LotSizing) {
      case LOTS_FIXED:
         lots = FixedLotSize;
         fixedSize = true;
         break;

      case LOTS_RISK_FACTOR: {
         double mine = CalculateRiskFactorFromBalance ? balance : equity;
         double theirs = CalculateRiskFactorFromBalance ? glSnapBalance : glSnapEquity;
         if (theirs <= 0) {why = "the sender's account size is unknown"; return 0;}
         if (glSnapCurrency != AccountInfoString(ACCOUNT_CURRENCY)) {
            LogOnce("currency", "Account-ratio sizing compares the sender's " + glSnapCurrency + " account with this " + AccountInfoString(ACCOUNT_CURRENCY) + " account without converting");
         }
         lots = senderLots * contractRatio * mine * accountScale / theirs * RiskFactor;
         break;
      }

      case LOTS_EQUITY_PER_LOT:
         if (EquityPerLot <= 0) {why = "EquityPerLot must be above zero"; return 0;}
         lots = equity * accountScale / EquityPerLot;
         break;

      case LOTS_BALANCE_PER_LOT:
         if (BalancePerLot <= 0) {why = "BalancePerLot must be above zero"; return 0;}
         lots = balance * accountScale / BalancePerLot;
         break;

      case LOTS_CASH_RISK_FIXED:
      case LOTS_CASH_RISK_EQUITY:
      case LOTS_CASH_RISK_BALANCE: {
         if (sl <= 0) {why = "cash-risk sizing needs a s/l (the sender's, or FixedSLPips / MaxSLPips)"; return 0;}
         double lossPerLot = LossPerLot(symbol, entry, sl);
         if (lossPerLot <= 0) {why = "couldn't work out the loss per lot on " + symbol; return 0;}

         double cash = CashRiskFixed;
         if (LotSizing == LOTS_CASH_RISK_EQUITY) cash = equity * CashRiskPercent / 100;
         if (LotSizing == LOTS_CASH_RISK_BALANCE) cash = balance * CashRiskPercent / 100;
         lots = cash / lossPerLot;
         break;
      }

      case LOTS_NOTIONAL: {
         double tickSize = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_SIZE);
         double tickValue = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_VALUE);
         if (tickSize <= 0 || tickValue <= 0 || entry <= 0) {why = "couldn't work out the notional value of " + symbol; return 0;}
         lots = NotionalDepositVolume / (entry / tickSize * tickValue);
         break;
      }

      default:
         lots = senderLots * contractRatio * LotSizeMultiplier;
   }

   if (!fixedSize) {
      if (MinLots > 0 && lots < MinLots) lots = MinLots;
      if (MaxLots > 0 && lots > MaxLots) lots = MaxLots;
   }

   lots = NormaliseLots(symbol, lots, fixedSize, why);
   if (lots <= 0) return 0;

   if (IgnoreOrdersSmallerThanLots > 0 && lots < IgnoreOrdersSmallerThanLots - 0.000001) {
      why = StringFormat("%s lots is below IgnoreOrdersSmallerThanLots", DoubleToString(lots, 2));
      return 0;
   }
   if (IgnoreOrdersLargerThanLots > 0 && lots > IgnoreOrdersLargerThanLots + 0.000001) {
      why = StringFormat("%s lots is above IgnoreOrdersLargerThanLots", DoubleToString(lots, 2));
      return 0;
   }
   return lots;
}

// Loss per lot if the s/l is hit, including this account's commission
double LossPerLot(string symbol, double entry, double sl)
{
   double tickSize = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_SIZE);
   double tickValue = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_VALUE_LOSS);
   if (tickValue <= 0) tickValue = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_VALUE);
   if (tickSize <= 0 || tickValue <= 0) return 0;

   return MathAbs(entry - sl) / tickSize * tickValue + GetCommissionPerLot(symbol, DefaultCommissionPerLot);
}

// TrimLotsAfterSlippage: a market copy filled worse than the price its lots were worked out
// from, so at its s/l it would lose more than intended. Closes the lots it wouldn't have
// traded had it known the fill price. Returns the lots left open.
double TrimToRisk(SenderItem& item, ulong ticket, string symbol, double lots, double quoted, double fillPrice, double sl)
{
   if (LotSizing != LOTS_CASH_RISK_FIXED && LotSizing != LOTS_CASH_RISK_EQUITY && LotSizing != LOTS_CASH_RISK_BALANCE) return lots;
   if (sl <= 0) return lots;

   string why = "";
   double fitted = CalculateLots(item, symbol, fillPrice, sl, why);
   if (fitted <= 0) {
      Log(StringFormat("Left #%s at %s lots although it filled worse than quoted: %s", IdToString(ticket), DoubleToString(lots, 2), why));
      return lots;
   }

   double step = SymbolInfoDouble(symbol, SYMBOL_VOLUME_STEP);
   if (step <= 0) step = 0.01;
   double toClose = NormalizeDouble(MathRound((lots - fitted) / step) * step, 8);
   if (toClose < step / 2) return lots;

   glTrade.SetTypeFillingBySymbol(symbol);
   if (!glTrade.PositionClosePartial(ticket, toClose, (ulong)MathMax(0, MarketOrderSlippageParameter)) || !TradeOK()) {
      Problem("trim" + IdToString(ticket), "Couldn't trim #" + IdToString(ticket) + " after it filled worse than quoted: " + TradeError());
      return lots;
   }

   // Later partial closes are in proportion to the lots left
   GlobalVariableSet(GVName("ivol", item.id), fitted);

   double pip = Pip(symbol);
   Log(StringFormat("Trimmed #%s from %s to %s lots: it filled %.1f pips worse than the %s it was sized on (TrimLotsAfterSlippage)",
                    IdToString(ticket), DoubleToString(lots, 2), DoubleToString(fitted, 2), MathAbs(fillPrice - quoted) / pip, PriceText(symbol, quoted)));
   return fitted;
}

// Rounds to the volume step, and applies the broker's minimum and maximum
double NormaliseLots(string symbol, double lots, bool fixedSize, string& why)
{
   double step = SymbolInfoDouble(symbol, SYMBOL_VOLUME_STEP);
   double minLots = SymbolInfoDouble(symbol, SYMBOL_VOLUME_MIN);
   double maxLots = SymbolInfoDouble(symbol, SYMBOL_VOLUME_MAX);
   if (step <= 0) step = (minLots > 0) ? minLots : 0.01;
   int digits = (int)MathMax(0.0, MathMin(8.0, MathCeil(-MathLog10(step) - 0.000001)));

   double rounded = LotSizingAlwaysRoundDown ? MathFloor(lots / step + 0.000001) * step : MathRound(lots / step) * step;
   if (rounded < minLots - 0.000001) {
      if (!RoundUpToBrokerMinimum && !fixedSize) {
         why = StringFormat("the lot size works out at %s, below the broker's minimum of %s", DoubleToString(lots, 4), DoubleToString(minLots, digits));
         return 0;
      }
      rounded = minLots;
   }
   if (maxLots > 0 && rounded > maxLots) rounded = maxLots;
   return NormalizeDouble(rounded, digits);
}


/* *************************************************************************************
S/L and t/p
************************************************************************************* */

double InitialSL(string symbol, int type, double entry, double senderSL, double buffer)
{
   double pip = Pip(symbol);
   bool isBuy = IsBuyType(type);

   if (TrailingStopPips > 0) return NormalisePrice(symbol, isBuy ? entry - TrailingStopPips * pip : entry + TrailingStopPips * pip);
   if (FixedSLPips > 0) return NormalisePrice(symbol, isBuy ? entry - FixedSLPips * pip : entry + FixedSLPips * pip);

   return ClampSL(symbol, type, entry, WidenSL(symbol, type, senderSL, buffer));
}

double InitialTP(string symbol, int type, double entry, double senderTP, double buffer)
{
   if (FixedTPPips > 0) {
      double distance = FixedTPPips * Pip(symbol);
      return NormalisePrice(symbol, IsBuyType(type) ? entry + distance : entry - distance);
   }
   return ClampTP(symbol, type, entry, ShrinkTP(symbol, type, entry, senderTP, buffer));
}

// Applies MinSLPips and MaxSLPips (which also supplies a s/l when there is none).
// A s/l on the profit side of the entry, e.g. locking in profit, is left alone.
double ClampSL(string symbol, int type, double entry, double sl)
{
   double pip = Pip(symbol);
   bool isBuy = IsBuyType(type);

   if (sl <= 0) {
      if (MaxSLPips > 0) return NormalisePrice(symbol, isBuy ? entry - MaxSLPips * pip : entry + MaxSLPips * pip);
      return 0;
   }

   double distance = isBuy ? entry - sl : sl - entry;
   if (distance <= 0) return sl;

   double limited = distance;
   if (MinSLPips > 0 && limited < MinSLPips * pip) limited = MinSLPips * pip;
   if (MaxSLPips > 0 && limited > MaxSLPips * pip) limited = MaxSLPips * pip;
   if (limited == distance) return sl;

   return NormalisePrice(symbol, isBuy ? entry - limited : entry + limited);
}

// Applies MaxTPPips (which also supplies a t/p when there is none)
double ClampTP(string symbol, int type, double entry, double tp)
{
   if (MaxTPPips <= 0) return tp;

   double maxDistance = MaxTPPips * Pip(symbol);
   bool isBuy = IsBuyType(type);
   double distance = isBuy ? tp - entry : entry - tp;
   if (tp > 0 && distance <= maxDistance) return tp;

   return NormalisePrice(symbol, isBuy ? entry + maxDistance : entry - maxDistance);
}

// The cost adjustments for a trade, as price distances on this account's symbol:
// how far to move the s/l away from the entry (spread + commission), and how far
// to move the t/p towards it (spread)
void CalculateCosts(string senderSymbol, string symbol, int type, double& slBuffer, double& tpBuffer)
{
   double senderSpread = 0, senderCommission = 0;
   int s = FindSenderSymbol(senderSymbol);
   if (s >= 0) {
      senderSpread = glSnapSymbols[s].spread;
      senderCommission = glSnapSymbols[s].commissionDistance;
   }

   // A sell's s/l and t/p trigger on the ask, so a wider spread reaches them sooner (s/l)
   // or later (t/p). A buy's trigger on the bid, which the spread doesn't move.
   double spread = GetSpread(symbol);
   double extraSpread = MathMax(0, spread - senderSpread);
   bool spreadApplies = (SpreadAdjustSides == ADJUST_BOTH_SIDES) || !IsBuyType(type);

   double slSpread = 0, tpSpread = 0;
   if (spreadApplies) {
      if (SpreadBuffer == SPREAD_BUFFER_FULL) slSpread = spread;
      if (SpreadBuffer == SPREAD_BUFFER_DIFFERENCE) slSpread = extraSpread;
      if (TPSpreadAdjust == SPREAD_BUFFER_FULL) tpSpread = spread;
      if (TPSpreadAdjust == SPREAD_BUFFER_DIFFERENCE) tpSpread = extraSpread;
   }

   double commission = (CommissionBuffer != COMMISSION_BUFFER_NONE) ? GetCommissionDistance(symbol, DefaultCommissionPerLot) : 0;
   double slCommission = 0;
   if (CommissionBuffer == COMMISSION_BUFFER_FULL) slCommission = commission;
   if (CommissionBuffer == COMMISSION_BUFFER_DIFFERENCE) slCommission = MathMax(0, commission - senderCommission);

   slBuffer = slSpread + slCommission;
   tpBuffer = tpSpread;

   int digits = (int)SymbolInfoInteger(symbol, SYMBOL_DIGITS) + 1;
   Print("Cost adjustments for ", TypeName(type), " ", symbol, ": spread ", DoubleToString(spread, digits),
         " (sender ", DoubleToString(senderSpread, digits), "), commission ", DoubleToString(commission, digits),
         " (sender ", DoubleToString(senderCommission, digits), "). S/L further by ", DoubleToString(slSpread, digits),
         " + ", DoubleToString(slCommission, digits), "; t/p closer by ", DoubleToString(tpSpread, digits));
}

// Moves a t/p closer to the entry by the buffer, rounded inwards to the tick size.
// Left as it is if that would take it past the entry.
double ShrinkTP(string symbol, int type, double entry, double tp, double buffer)
{
   if (tp <= 0) return 0;
   if (buffer <= 0) return NormalisePrice(symbol, tp);

   int digits = (int)SymbolInfoInteger(symbol, SYMBOL_DIGITS);
   double tickSize = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_SIZE);
   if (tickSize <= 0) tickSize = SymbolInfoDouble(symbol, SYMBOL_POINT);

   bool isBuy = IsBuyType(type);
   double shrunk = isBuy ? tp - buffer : tp + buffer;
   if (tickSize > 0) shrunk = isBuy ? MathFloor(shrunk / tickSize + 0.000001) * tickSize : MathCeil(shrunk / tickSize - 0.000001) * tickSize;
   shrunk = NormalizeDouble(shrunk, digits);

   bool beyondEntry = isBuy ? shrunk <= entry : shrunk >= entry;
   return beyondEntry ? NormalisePrice(symbol, tp) : shrunk;
}

// Moves a s/l further away from the entry by the buffer, rounded outwards to the tick size
double WidenSL(string symbol, int type, double sl, double buffer)
{
   if (sl <= 0) return 0;
   if (buffer <= 0) return NormalisePrice(symbol, sl);

   int digits = (int)SymbolInfoInteger(symbol, SYMBOL_DIGITS);
   double tickSize = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_SIZE);
   if (tickSize <= 0) tickSize = SymbolInfoDouble(symbol, SYMBOL_POINT);
   if (tickSize <= 0) return NormalizeDouble(IsBuyType(type) ? sl - buffer : sl + buffer, digits);

   if (IsBuyType(type)) {
      return NormalizeDouble(MathFloor((sl - buffer) / tickSize + 0.000001) * tickSize, digits);
   } else {
      return NormalizeDouble(MathCeil((sl + buffer) / tickSize - 0.000001) * tickSize, digits);
   }
}

// The s/l this account should have, given the sender's current s/l (its t/p when
// inverting). The buffer is worked out once, when the trade first has a s/l, and then
// reused so that the s/l doesn't shift every time the spread changes.
double DesiredSL(ulong senderId, string senderSymbol, string symbol, int type, double senderSL)
{
   if (senderSL <= 0) return 0;

   double buffer = 0, baseSL = 0;
   if (!LoadBuffer(senderId, buffer, baseSL)) {
      double tpBuffer = 0;
      CalculateCosts(senderSymbol, symbol, type, buffer, tpBuffer);
      baseSL = senderSL;
      SaveBuffer(senderId, buffer, baseSL);
   }

   if (BufferOnSenderModify || IsSamePrice(symbol, senderSL, baseSL)) return WidenSL(symbol, type, senderSL, buffer);
   return NormalisePrice(symbol, senderSL);
}

// The t/p this account should have, given the sender's current t/p (its s/l when
// inverting). Like the s/l, the adjustment is worked out once and then reused.
double DesiredTP(ulong senderId, string senderSymbol, string symbol, int type, double senderTP, double entry)
{
   if (senderTP <= 0) return 0;

   double buffer = 0, baseTP = 0;
   if (!LoadTPBuffer(senderId, buffer, baseTP)) {
      double slBuffer = 0;
      CalculateCosts(senderSymbol, symbol, type, slBuffer, buffer);
      baseTP = senderTP;
      SaveTPBuffer(senderId, buffer, baseTP);
   }

   if (BufferOnSenderModify || IsSamePrice(symbol, senderTP, baseTP)) return ShrinkTP(symbol, type, entry, senderTP, buffer);
   return NormalisePrice(symbol, senderTP);
}


/* *************************************************************************************
Account management
************************************************************************************* */

void CheckAccountProtection()
{
   if (glHalted) return;
   if (StopTradingBelowEquity <= 0 && StopTradingAtDrawdownPercent == 0) return;
   if (GetTickCount64() - glLastProtectionCheck < 1000) return;
   glLastProtectionCheck = GetTickCount64();

   double equity = AccountInfoDouble(ACCOUNT_EQUITY);
   if (StopTradingBelowEquity > 0 && equity < StopTradingBelowEquity) {
      Halt(StringFormat("equity %.2f fell below StopTradingBelowEquity %.2f", equity, StopTradingBelowEquity));
      return;
   }

   if (StopTradingAtDrawdownPercent != 0) {
      double reference = AccountInfoDouble(ACCOUNT_BALANCE);
      double pnl = FloatingProfit(CalculateProfitFromOwnOrdersOnly);
      if (BalanceDateForDrawdown > 0) {
         double realised = RealisedProfitSince(BalanceDateForDrawdown, CalculateProfitFromOwnOrdersOnly);
         reference -= realised;
         pnl += realised;
      }

      double limit = reference * -MathAbs(StopTradingAtDrawdownPercent) / 100;
      if (reference > 0 && pnl < limit) {
         Halt(StringFormat("drawdown %.2f passed StopTradingAtDrawdownPercent (%.2f)", pnl, limit));
      }
   }
}

void Halt(string reason)
{
   glHalted = true;
   glHaltReason = reason;
   string message = "TradeRelay Receiver has stopped trading and is closing its trades: " + reason;
   Log(message);
   Alert(message);
   if (Problems_AlertByEmail) SendMail(StringFormat("TradeRelay: trading stopped on a/c %I64d", AccountInfoInteger(ACCOUNT_LOGIN)), message);
}

double FloatingProfit(bool ownOnly)
{
   double profit = 0;
   int ctPositions = PositionsTotal();
   for (int i = 0; i < ctPositions; i++) {
      if (PositionGetTicket(i) == 0) continue;
      if (ownOnly && PositionGetInteger(POSITION_MAGIC) != glMagic) continue;
      profit += PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
   }
   return profit;
}

double RealisedProfitSince(datetime from, bool ownOnly)
{
   double profit = 0;
   if (!HistorySelect(from, TimeCurrent() + 86400)) return 0;

   int ctDeals = HistoryDealsTotal();
   for (int i = 0; i < ctDeals; i++) {
      ulong deal = HistoryDealGetTicket(i);
      long dealType = HistoryDealGetInteger(deal, DEAL_TYPE);
      if (dealType != DEAL_TYPE_BUY && dealType != DEAL_TYPE_SELL) continue;
      if (ownOnly && HistoryDealGetInteger(deal, DEAL_MAGIC) != glMagic) continue;
      profit += HistoryDealGetDouble(deal, DEAL_PROFIT) + HistoryDealGetDouble(deal, DEAL_SWAP)
              + HistoryDealGetDouble(deal, DEAL_COMMISSION) + HistoryDealGetDouble(deal, DEAL_FEE);
   }
   return profit;
}

datetime BrokerDayStart()
{
   datetime now = TimeTradeServer();
   return now - (now % 86400);
}

int CountOpenOrders(bool ownOnly)
{
   int count = 0;
   int ctPositions = PositionsTotal();
   for (int i = 0; i < ctPositions; i++) {
      if (PositionGetTicket(i) == 0) continue;
      if (!ownOnly || PositionGetInteger(POSITION_MAGIC) == glMagic) count++;
   }

   int ctOrders = OrdersTotal();
   for (int i = 0; i < ctOrders; i++) {
      if (OrderGetTicket(i) == 0) continue;
      int type = (int)OrderGetInteger(ORDER_TYPE);
      if (type < ORDER_TYPE_BUY_LIMIT || type > ORDER_TYPE_SELL_STOP) continue;
      if (!ownOnly || OrderGetInteger(ORDER_MAGIC) == glMagic) count++;
   }
   return count;
}

// Trades opened today, plus pending orders placed today which are still waiting
int CountTradesToday(bool ownOnly)
{
   datetime dayStart = BrokerDayStart();
   int count = 0;

   if (HistorySelect(dayStart, TimeCurrent() + 86400)) {
      int ctDeals = HistoryDealsTotal();
      for (int i = 0; i < ctDeals; i++) {
         ulong deal = HistoryDealGetTicket(i);
         if (HistoryDealGetInteger(deal, DEAL_ENTRY) != DEAL_ENTRY_IN) continue;
         if (ownOnly && HistoryDealGetInteger(deal, DEAL_MAGIC) != glMagic) continue;
         count++;
      }
   }

   int ctOrders = OrdersTotal();
   for (int i = 0; i < ctOrders; i++) {
      if (OrderGetTicket(i) == 0) continue;
      int type = (int)OrderGetInteger(ORDER_TYPE);
      if (type < ORDER_TYPE_BUY_LIMIT || type > ORDER_TYPE_SELL_STOP) continue;
      if ((datetime)OrderGetInteger(ORDER_TIME_SETUP) < dayStart) continue;
      if (ownOnly && OrderGetInteger(ORDER_MAGIC) != glMagic) continue;
      count++;
   }
   return count;
}

// Positions fully closed today at an overall loss
int CountLosingTradesToday(bool ownOnly)
{
   long positionIds[];
   if (!HistorySelect(BrokerDayStart(), TimeCurrent() + 86400)) return 0;

   int ctDeals = HistoryDealsTotal();
   for (int i = 0; i < ctDeals; i++) {
      ulong deal = HistoryDealGetTicket(i);
      long entry = HistoryDealGetInteger(deal, DEAL_ENTRY);
      if (entry != DEAL_ENTRY_OUT && entry != DEAL_ENTRY_OUT_BY) continue;

      long positionId = HistoryDealGetInteger(deal, DEAL_POSITION_ID);
      bool seen = false;
      for (int j = 0; j < ArraySize(positionIds) && !seen; j++) seen = (positionIds[j] == positionId);
      if (seen) continue;

      int sz = ArraySize(positionIds);
      ArrayResize(positionIds, sz + 1);
      positionIds[sz] = positionId;
   }

   int count = 0;
   for (int i = 0; i < ArraySize(positionIds); i++) {
      if (PositionSelectByTicket((ulong)positionIds[i])) continue;   // still open (partly closed)
      if (!HistorySelectByPosition(positionIds[i])) continue;

      double pnl = 0;
      long magic = -1;
      int ct = HistoryDealsTotal();
      for (int j = 0; j < ct; j++) {
         ulong deal = HistoryDealGetTicket(j);
         if (HistoryDealGetInteger(deal, DEAL_ENTRY) == DEAL_ENTRY_IN) magic = HistoryDealGetInteger(deal, DEAL_MAGIC);
         pnl += HistoryDealGetDouble(deal, DEAL_PROFIT) + HistoryDealGetDouble(deal, DEAL_SWAP)
              + HistoryDealGetDouble(deal, DEAL_COMMISSION) + HistoryDealGetDouble(deal, DEAL_FEE);
      }
      if (ownOnly && magic != glMagic) continue;
      if (pnl < 0) count++;
   }
   return count;
}


/* *************************************************************************************
Records kept in terminal global variables, so that they survive restarts:
   TR.<magic>.done.<sender id>   sender trade already copied or skipped
   TR.<magic>.buf.<sender id>    s/l adjustment
   TR.<magic>.base.<sender id>   sender's s/l when the s/l adjustment was worked out
   TR.<magic>.tpb.<sender id>    t/p adjustment
   TR.<magic>.tpbase.<sender id> sender's t/p when the t/p adjustment was worked out
   TR.<magic>.ivol.<sender id>   lots this account opened
   TR.<magic>.map.<ticket>       sender id, for copies whose comment doesn't hold it
   TR.<magic>.lim.<ticket>       order is a slippage/offset order for a sender position
************************************************************************************* */

string GVName(string kind, ulong id)
{
   return StringFormat("TR.%I64d.%s.%I64u", glMagic, kind, id);
}

bool IsDone(ulong senderId)
{
   return GlobalVariableCheck(GVName("done", senderId));
}

void SetDone(ulong senderId)
{
   GlobalVariableSet(GVName("done", senderId), (double)TimeCurrent());
}

void ClearDone(ulong senderId)
{
   GlobalVariableDel(GVName("done", senderId));
}

void SaveBuffer(ulong senderId, double buffer, double baseSL)
{
   GlobalVariableSet(GVName("buf", senderId), buffer);
   GlobalVariableSet(GVName("base", senderId), baseSL);
}

bool LoadBuffer(ulong senderId, double& buffer, double& baseSL)
{
   string nameBuffer = GVName("buf", senderId);
   string nameBase = GVName("base", senderId);
   if (!GlobalVariableCheck(nameBuffer) || !GlobalVariableCheck(nameBase)) return false;

   buffer = GlobalVariableGet(nameBuffer);
   baseSL = GlobalVariableGet(nameBase);
   return true;
}

void SaveTPBuffer(ulong senderId, double buffer, double baseTP)
{
   GlobalVariableSet(GVName("tpb", senderId), buffer);
   GlobalVariableSet(GVName("tpbase", senderId), baseTP);
}

bool LoadTPBuffer(ulong senderId, double& buffer, double& baseTP)
{
   string nameBuffer = GVName("tpb", senderId);
   string nameBase = GVName("tpbase", senderId);
   if (!GlobalVariableCheck(nameBuffer) || !GlobalVariableCheck(nameBase)) return false;

   buffer = GlobalVariableGet(nameBuffer);
   baseTP = GlobalVariableGet(nameBase);
   return true;
}

ulong MappedSenderId(ulong ticket)
{
   string name = GVName("map", ticket);
   return GlobalVariableCheck(name) ? (ulong)GlobalVariableGet(name) : 0;
}

// Deletes records for sender trades which have closed, and for tickets which no longer exist
void CleanUp()
{
   string prefix = StringFormat("TR.%I64d.", glMagic);
   string toDelete[];

   int total = GlobalVariablesTotal();
   for (int i = 0; i < total; i++) {
      string name = GlobalVariableName(i);
      if (StringFind(name, prefix) != 0) continue;

      string rest = StringSubstr(name, StringLen(prefix));
      int dot = StringFind(rest, ".");
      if (dot < 0) continue;
      string kind = StringSubstr(rest, 0, dot);
      ulong id = (ulong)StringToInteger(StringSubstr(rest, dot + 1));

      bool keep;
      if (kind == "map" || kind == "lim") {
         keep = PositionSelectByTicket(id) || OrderSelect(id);
      } else {
         keep = (FindSenderItem(id) >= 0 || HasCopy(id));
      }

      if (!keep) {
         int sz = ArraySize(toDelete);
         ArrayResize(toDelete, sz + 1);
         toDelete[sz] = name;
      }
   }

   int ctDelete = ArraySize(toDelete);
   for (int i = 0; i < ctDelete; i++) GlobalVariableDel(toDelete[i]);

   PruneRetries();

   // Hourly, allow one-off messages to repeat and re-check symbol mappings
   if (TimeLocal() - glLastLogReset >= 3600) {
      ArrayResize(glLogged, 0);
      ArrayResize(glResolvedFrom, 0);
      ArrayResize(glResolvedTo, 0);
      glLastLogReset = TimeLocal();
   }
}


/* *************************************************************************************
Symbol mapping
************************************************************************************* */

bool ParseSymbolMap(string map)
{
   ArrayResize(glMapSender, 0);
   ArrayResize(glMapReceiver, 0);
   StringReplace(map, ";", ",");

   string parts[];
   int ctParts = StringSplit(map, ',', parts);
   for (int i = 0; i < ctParts; i++) {
      string entry = Trim(parts[i]);
      if (entry == "") continue;

      string kv[];
      if (StringSplit(entry, '=', kv) != 2) return false;
      string from = Trim(kv[0]);
      string to = Trim(kv[1]);
      if (from == "" || to == "") return false;
      StringToUpper(from);

      int sz = ArraySize(glMapSender);
      ArrayResize(glMapSender, sz + 1);
      ArrayResize(glMapReceiver, sz + 1);
      glMapSender[sz] = from;
      glMapReceiver[sz] = to;
   }
   return true;
}

string ResolveSymbol(string senderSymbol)
{
   int sz = ArraySize(glResolvedFrom);
   for (int i = 0; i < sz; i++) {
      if (glResolvedFrom[i] == senderSymbol) return glResolvedTo[i];
   }

   string result = FindReceiverSymbol(senderSymbol);
   if (result != "") {
      SymbolSelect(result, true);
      if (result != senderSymbol) Print("The sender's ", senderSymbol, " is copied as ", result);
   }

   ArrayResize(glResolvedFrom, sz + 1);
   ArrayResize(glResolvedTo, sz + 1);
   glResolvedFrom[sz] = senderSymbol;
   glResolvedTo[sz] = result;
   return result;
}

string AlphaNumeric(string value)
{
   StringToUpper(value);
   string result = "";
   int len = StringLen(value);
   for (int i = 0; i < len; i++) {
      ushort c = StringGetCharacter(value, i);
      if ((c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')) result += ShortToString(c);
   }
   return result;
}

// Six letters at the start of the name, e.g. EURUSD in EURUSDC or EURUSD.r
bool IsForexName(string letters)
{
   if (StringLen(letters) < 6) return false;
   for (int i = 0; i < 6; i++) {
      ushort c = StringGetCharacter(letters, i);
      if (c < 'A' || c > 'Z') return false;
   }
   return true;
}

string FindReceiverSymbol(string senderSymbol)
{
   // 1. CustomSymbolMappings
   string upper = senderSymbol;
   StringToUpper(upper);
   int ctMap = ArraySize(glMapSender);
   for (int i = 0; i < ctMap; i++) {
      if (glMapSender[i] == upper) return glMapReceiver[i];
   }

   // 2. The same name
   bool isCustom = false;
   if (SymbolExist(senderSymbol, isCustom) && !isCustom) return senderSymbol;

   // 3. ForexSymbolSuffix, if set: the six-letter pair plus this account's suffix
   string target = AlphaNumeric(senderSymbol);
   string suffix = Trim(ForexSymbolSuffix);
   if (suffix != "" && IsForexName(target)) {
      string lowerSuffix = suffix;
      StringToLower(lowerSuffix);
      if (lowerSuffix == "none" || lowerSuffix == "(none)") suffix = "";
      string candidate = StringSubstr(target, 0, 6) + suffix;
      return (SymbolExist(candidate, isCustom) && !isCustom) ? candidate : "";
   }

   // 4. Automatic: the closest name where one starts with the other, ignoring
   //    punctuation, with the same profit currency, e.g. EURUSDC -> EURUSD, US30 -> US30.cash
   if (StringLen(target) < 3) return "";

   string profitCurrency = "";
   int s = FindSenderSymbol(senderSymbol);
   if (s >= 0) profitCurrency = glSnapSymbols[s].profitCurrency;

   string best = "";
   int bestDiff = 100;
   bool bestSelected = false;
   int total = SymbolsTotal(false);
   for (int i = 0; i < total; i++) {
      string name = SymbolName(i, false);
      string candidate = AlphaNumeric(name);
      if (StringLen(candidate) < 3) continue;
      if (StringFind(candidate, target) != 0 && StringFind(target, candidate) != 0) continue;

      int diff = MathAbs(StringLen(candidate) - StringLen(target));
      if (diff > 5) continue;
      if (profitCurrency != "" && SymbolInfoString(name, SYMBOL_CURRENCY_PROFIT) != profitCurrency) continue;
      if (SymbolInfoInteger(name, SYMBOL_TRADE_MODE) == SYMBOL_TRADE_MODE_DISABLED) continue;

      bool selected = (SymbolInfoInteger(name, SYMBOL_SELECT) != 0);
      if (diff < bestDiff || (diff == bestDiff && selected && !bestSelected)) {
         best = name;
         bestDiff = diff;
         bestSelected = selected;
      }
   }
   return best;
}


/* *************************************************************************************
Alerts
************************************************************************************* */

void ZeroAlertInfo(AlertInfo& info)
{
   info.ticket = 0;
   info.positionId = 0;
   info.symbol = "";
   info.type = 0;
   info.lots = 0;
   info.openTime = 0;
   info.openPrice = 0;
   info.closeTime = 0;
   info.closePrice = 0;
   info.deleted = false;
   info.profit = 0;
   info.swap = 0;
   info.commission = 0;
   info.comment = "";
   info.sl = 0;
   info.tp = 0;
}

void FillAlertInfo(AlertInfo& info, ReceiverCopy& copy)
{
   ZeroAlertInfo(info);
   info.ticket = copy.ticket;
   info.positionId = copy.positionId;
   info.symbol = copy.symbol;
   info.type = copy.type;
   info.lots = copy.volume;
   info.openTime = copy.openTime;
   info.openPrice = copy.price;
   info.comment = copy.comment;
   info.sl = copy.sl;
   info.tp = copy.tp;
}

string TypeName(int type)
{
   switch (type) {
      case ORDER_TYPE_BUY:        return "buy";
      case ORDER_TYPE_SELL:       return "sell";
      case ORDER_TYPE_BUY_LIMIT:  return "buy limit";
      case ORDER_TYPE_SELL_LIMIT: return "sell limit";
      case ORDER_TYPE_BUY_STOP:   return "buy stop";
      case ORDER_TYPE_SELL_STOP:  return "sell stop";
   }
   return "order";
}

// Replaces the {PLACEHOLDERS} used in the alert text inputs
string FillTemplate(string text, AlertInfo& info)
{
   string symbol = info.symbol;
   double pip = (symbol != "") ? Pip(symbol) : 0;
   double pnlPips = 0;
   if (pip > 0 && info.closePrice > 0 && info.openPrice > 0) {
      pnlPips = (IsBuyType(info.type) ? info.closePrice - info.openPrice : info.openPrice - info.closePrice) / pip;
   }

   StringReplace(text, "{CHANNEL}", Channel);
   StringReplace(text, "{ACC}", IntegerToString(AccountInfoInteger(ACCOUNT_LOGIN)));
   StringReplace(text, "{TICKET}", IdToString(info.ticket));
   StringReplace(text, "{POSITIONID}", IntegerToString(info.positionId));
   StringReplace(text, "{SYMBOL}", symbol);
   StringReplace(text, "{LOTS}", DoubleToString(info.lots, 2));
   StringReplace(text, "{BUYSELL}", TypeName(info.type));
   StringReplace(text, "{OPENTIME}", info.openTime > 0 ? TimeToString(info.openTime, TIME_DATE | TIME_SECONDS) : "");
   StringReplace(text, "{OPENPRICE}", symbol != "" ? PriceText(symbol, info.openPrice) : "");
   StringReplace(text, "{CLOSETIME}", info.closeTime > 0 ? TimeToString(info.closeTime, TIME_DATE | TIME_SECONDS) : "");
   StringReplace(text, "{CLOSEPRICE}", symbol != "" ? PriceText(symbol, info.closePrice) : "");
   StringReplace(text, "{CLOSEORDELETE}", info.deleted ? "deleted" : "closed");
   StringReplace(text, "{PNL}", DoubleToString(info.profit, 2));
   StringReplace(text, "{PNLPIPS}", DoubleToString(pnlPips, 1));
   StringReplace(text, "{SWAP}", DoubleToString(info.swap, 2));
   StringReplace(text, "{COMM}", DoubleToString(info.commission, 2));
   StringReplace(text, "{TOTALPNL}", DoubleToString(info.profit + info.swap + info.commission, 2));
   StringReplace(text, "{COMMENT}", info.comment);
   StringReplace(text, "{MAGIC}", IntegerToString(glMagic));
   StringReplace(text, "{SL}", symbol != "" ? PriceText(symbol, info.sl) : "");
   StringReplace(text, "{TP}", symbol != "" ? PriceText(symbol, info.tp) : "");
   StringReplace(text, "{LOCALTIME}", TimeToString(TimeLocal(), TIME_DATE | TIME_SECONDS));
   StringReplace(text, "{BROKERTIME}", TimeToString(TimeTradeServer(), TIME_DATE | TIME_SECONDS));
   StringReplace(text, "{CURR}", AccountInfoString(ACCOUNT_CURRENCY));
   StringReplace(text, "{BALANCE}", DoubleToString(AccountInfoDouble(ACCOUNT_BALANCE), 2));
   StringReplace(text, "{EQUITY}", DoubleToString(AccountInfoDouble(ACCOUNT_EQUITY), 2));
   StringReplace(text, "{FREEMARGIN}", DoubleToString(AccountInfoDouble(ACCOUNT_MARGIN_FREE), 2));
   StringReplace(text, "{MARGININUSE}", DoubleToString(AccountInfoDouble(ACCOUNT_MARGIN), 2));
   StringReplace(text, "{COMPANY}", AccountInfoString(ACCOUNT_COMPANY));
   StringReplace(text, "{TERMINALPATH}", TerminalInfoString(TERMINAL_PATH));
   StringReplace(text, "{CRLF}", "\r\n");
   return text;
}

void CheckHeartbeatAlert(bool haveSnapshot)
{
   if (AlertIfHeartbeatMissingSeconds <= 0) return;

   // Time since the last update, or since the receiver started if there has been none
   long since = haveSnapshot ? glSnapTime : (long)TimeGMT() - (long)(TimeLocal() - glStartTime);
   long missing = (long)TimeGMT() - since;

   if (missing <= AlertIfHeartbeatMissingSeconds) {
      if (glHeartbeatAlerted) Log("The sender's heartbeat is back");
      glHeartbeatAlerted = false;
      return;
   }
   if (glHeartbeatAlerted) return;
   glHeartbeatAlerted = true;

   AlertInfo info;
   ZeroAlertInfo(info);
   Log(StringFormat("No heartbeat from the sender for %I64d seconds", missing));
   if (NoHeartbeat_AlertOnScreen) Alert(FillTemplate(NoHeartbeat_ScreenAlertText, info));
   if (NoHeartbeat_AlertByEmail) SendMail(FillTemplate(NoHeartbeat_EmailSubjectLine, info), FillTemplate(NoHeartbeat_EmailBody, info));
}

// Logs a problem once (reset hourly), and emails it if Problems_AlertByEmail is on
void Problem(string key, string message)
{
   bool first = LogOnce(key, message);
   if (!first) glLastAction = TimeToString(TimeLocal(), TIME_SECONDS) + "  " + message;
   if (first && Problems_AlertByEmail) {
      SendMail(StringFormat("TradeRelay: problem on a/c %I64d", AccountInfoInteger(ACCOUNT_LOGIN)), message);
   }
}


/* *************************************************************************************
Helpers
************************************************************************************* */

bool TradeOK()
{
   uint retcode = glTrade.ResultRetcode();
   return (retcode == TRADE_RETCODE_DONE || retcode == TRADE_RETCODE_PLACED || retcode == TRADE_RETCODE_DONE_PARTIAL);
}

string TradeError()
{
   return StringFormat("%u %s", glTrade.ResultRetcode(), glTrade.ResultRetcodeDescription());
}

double NormalisePrice(string symbol, double price)
{
   if (price <= 0) return 0;

   double tickSize = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_SIZE);
   if (tickSize > 0) price = MathRound(price / tickSize) * tickSize;
   return NormalizeDouble(price, (int)SymbolInfoInteger(symbol, SYMBOL_DIGITS));
}

bool IsSamePrice(string symbol, double a, double b)
{
   return MathAbs(a - b) < SymbolInfoDouble(symbol, SYMBOL_POINT) / 2;
}

string PriceText(string symbol, double price)
{
   return (price > 0) ? DoubleToString(price, (int)SymbolInfoInteger(symbol, SYMBOL_DIGITS)) : "none";
}

int FindRetry(string key)
{
   int sz = ArraySize(glRetryKeys);
   for (int i = 0; i < sz; i++) {
      if (glRetryKeys[i] == key) return i;
   }
   return -1;
}

int AddRetry(string key)
{
   int idx = ArraySize(glRetryKeys);
   ArrayResize(glRetryKeys, idx + 1);
   ArrayResize(glRetryNext, idx + 1);
   ArrayResize(glRetryCount, idx + 1);
   glRetryKeys[idx] = key;
   glRetryNext[idx] = 0;
   glRetryCount[idx] = 0;
   return idx;
}

bool CanAttempt(string key)
{
   int idx = FindRetry(key);
   return (idx < 0 || GetTickCount64() >= glRetryNext[idx]);
}

// Backs off after each failure: base delay, doubling up to a minute. Returns the failure count.
int RecordFailure(string key, int baseDelayMs)
{
   int idx = FindRetry(key);
   if (idx < 0) idx = AddRetry(key);

   glRetryCount[idx]++;
   ulong delay = (ulong)baseDelayMs << MathMin(glRetryCount[idx] - 1, 6);
   glRetryNext[idx] = GetTickCount64() + MathMin(delay, (ulong)60000);
   return glRetryCount[idx];
}

// Waits before the next attempt without counting a failure
void Throttle(string key, int delayMs)
{
   int idx = FindRetry(key);
   if (idx < 0) idx = AddRetry(key);
   glRetryNext[idx] = GetTickCount64() + delayMs;
}

void ClearAttempts(string key)
{
   int idx = FindRetry(key);
   if (idx < 0) return;

   int last = ArraySize(glRetryKeys) - 1;
   glRetryKeys[idx] = glRetryKeys[last];
   glRetryNext[idx] = glRetryNext[last];
   glRetryCount[idx] = glRetryCount[last];
   ArrayResize(glRetryKeys, last);
   ArrayResize(glRetryNext, last);
   ArrayResize(glRetryCount, last);
}

// Forgets attempts which haven't been made for 10 minutes
void PruneRetries()
{
   ulong now = GetTickCount64();
   for (int i = ArraySize(glRetryKeys) - 1; i >= 0; i--) {
      if (glRetryNext[i] + 600000 < now) ClearAttempts(glRetryKeys[i]);
   }
}

void Log(string message)
{
   Print(message);
   glLastAction = TimeToString(TimeLocal(), TIME_SECONDS) + "  " + message;
}

// Logs a message only the first time its key is seen (reset hourly). Returns true if logged.
bool LogOnce(string key, string message)
{
   int sz = ArraySize(glLogged);
   for (int i = 0; i < sz; i++) {
      if (glLogged[i] == key) return false;
   }
   ArrayResize(glLogged, sz + 1);
   glLogged[sz] = key;
   Log(message);
   return true;
}

/* *************************************************************************************
Dashboard
************************************************************************************* */

void SetStatus(string status, string badge, int level)
{
   glStatus = status;
   glStatusBadge = badge;
   glStatusLevel = level;
   ShowPanel(false);
}

// This receiver's closed profit today, refreshed every 5 seconds
double ClosedProfitToday()
{
   if (glClosedTodayTime == 0 || GetTickCount64() - glClosedTodayTime >= 5000) {
      glClosedToday = RealisedProfitSince(BrokerDayStart(), true);
      glClosedTodayTime = GetTickCount64();
   }
   return glClosedToday;
}

void ShowPanel(bool force)
{
   if (!ShowDashboard) return;
   if (!force && GetTickCount64() - glLastPanel < 500) return;
   glLastPanel = GetTickCount64();

   string account = "#" + IntegerToString(AccountInfoInteger(ACCOUNT_LOGIN));
   glDashboard.Begin(Joined(UserDescription, Joined(account, Channel == "" ? "not connected" : "channel " + Channel)), glStatusBadge, glStatusLevel);

   glDashboard.Section("Live");
   glDashboard.Row("Status", glStatus, glStatusLevel == DASH_OK ? clrNONE : DashLevelColour(glStatusLevel));

   if (glSnapTime > 0) {
      long age = (long)TimeGMT() - glSnapTime;
      glDashboard.Row("Sender", "#" + IntegerToString(glSnapLogin) + Sep() + "updated " + TimeAgo(age),
                      age > MaxHeartbeatAgeSeconds ? DashLevelColour(DASH_WARNING) : clrNONE);
   } else {
      glDashboard.Row("Sender", "Not found yet", DashLevelColour(DASH_WARNING));
   }

   int ctItems = ArraySize(glSnapItems);
   int ctCopies = ArraySize(glCopies);
   glDashboard.Row("Trades", IntegerToString(ctItems) + " from the sender" + Sep() + IntegerToString(ctCopies) + " copied here");

   double open = 0;
   for (int i = 0; i < ctCopies; i++) open += glCopies[i].profit;
   double closed = ClosedProfitToday();
   string currency = " " + AccountInfoString(ACCOUNT_CURRENCY);
   glDashboard.Row("Open P/L", SignedMoney(open) + currency, PnlColour(open));
   glDashboard.Row("Closed today", SignedMoney(closed) + currency, PnlColour(closed));

   glDashboard.Section("Settings");
   for (int i = 0; i < ArraySize(glSettingLabels); i++) glDashboard.Row(glSettingLabels[i], glSettingValues[i]);

   if (glLastAction != "") {
      glDashboard.Section("Last action");
      glDashboard.Text(glLastAction);
   }
   glDashboard.Render();
}

void AddSetting(string label, string value)
{
   if (value == "") return;
   int sz = ArraySize(glSettingLabels);
   ArrayResize(glSettingLabels, sz + 1);
   ArrayResize(glSettingValues, sz + 1);
   glSettingLabels[sz] = label;
   glSettingValues[sz] = value;
}

string Times()
{
   return ShortToString(0x00D7);
}

string Pips(double value)
{
   return Num(value, 1) + " pips";
}

// "0.1-5", "0.1+" or "up to 5"
string RangeText(double low, double high)
{
   if (low > 0 && high > 0) return Num(low) + "-" + Num(high);
   if (low > 0) return Num(low) + "+";
   return "up to " + Num(high);
}

string LotSizingText()
{
   switch (LotSizing) {
      case LOTS_FIXED:             return "Fixed " + Num(FixedLotSize) + " lots";
      case LOTS_RISK_FACTOR:       return "Sender lots " + Times() + " account ratio " + Times() + " " + Num(RiskFactor)
                                          + (CalculateRiskFactorFromBalance ? " (balance)" : " (equity)");
      case LOTS_EQUITY_PER_LOT:    return "1 lot per " + Money(EquityPerLot, 0) + " of equity";
      case LOTS_BALANCE_PER_LOT:   return "1 lot per " + Money(BalancePerLot, 0) + " of balance";
      case LOTS_CASH_RISK_FIXED:   return "Risk " + Money(CashRiskFixed) + " per trade, incl. commission";
      case LOTS_CASH_RISK_EQUITY:  return "Risk " + Num(CashRiskPercent) + "% of equity per trade, incl. commission";
      case LOTS_CASH_RISK_BALANCE: return "Risk " + Num(CashRiskPercent) + "% of balance per trade, incl. commission";
      case LOTS_NOTIONAL:          return Money(NotionalDepositVolume, 0) + " notional per trade";
   }
   return "Sender lots " + Times() + " " + Num(LotSizeMultiplier);
}

string SpreadText(ENUM_SPREAD_BUFFER setting)
{
   if (setting == SPREAD_BUFFER_DIFFERENCE) return "extra spread";
   if (setting == SPREAD_BUFFER_FULL) return "full spread";
   return "";
}

// e.g. "S/L further by extra spread + commission · t/p closer by extra spread"
string CostsText()
{
   string sl = SpreadText(SpreadBuffer);
   string commission = "";
   if (CommissionBuffer == COMMISSION_BUFFER_FULL) commission = "commission";
   if (CommissionBuffer == COMMISSION_BUFFER_DIFFERENCE) commission = "extra commission";
   if (commission != "") sl = (sl == "") ? commission : sl + " + " + commission;
   string tp = SpreadText(TPSpreadAdjust);
   if (sl == "" && tp == "") return "Off";

   string text = "";
   if (sl != "") text = "s/l further by " + sl;
   if (tp != "") text = Joined(text, "t/p closer by " + tp);
   if (SpreadAdjustSides == ADJUST_SELLS_ONLY && (SpreadBuffer != SPREAD_BUFFER_NONE || TPSpreadAdjust != SPREAD_BUFFER_NONE)) {
      text = Joined(text, "spread on sells only");
   }
   if (CommissionBuffer != COMMISSION_BUFFER_NONE && DefaultCommissionPerLot > 0) text = Joined(text, "default commission " + Num(DefaultCommissionPerLot) + "/lot");
   if (!BufferOnSenderModify) text = Joined(text, "first s/l and t/p only");
   return Capitalised(text);
}

string EntryText()
{
   string text;
   if (EntryOffsetPips != 0) {
      text = (EntryOffsetPips > 0 ? "Stop" : "Limit") + " order " + Pips(MathAbs(EntryOffsetPips)) + " from the sender's entry";
   } else if (TradeAllOrdersAtMarket) {
      text = "Always at market";
   } else {
      text = "At market within " + Pips(AllowSlippagePips) + " of the sender";
      if (PlaceLimitOrderIfSlipped) {
         text += ", else a limit order" + (LimitOrderExpirationMinutes > 0 ? " for " + IntegerToString(LimitOrderExpirationMinutes) + " min" : "");
      } else {
         text += ", else skipped";
      }
   }
   if (ImmediateCloseOnSlippagePips > 0) text = Joined(text, "closed if it fills " + Pips(ImmediateCloseOnSlippagePips) + " worse");
   if (TrimLotsAfterSlippage) text = Joined(text, "lots trimmed to the risk if it fills worse");
   if (!CopyPendingOrders) text = Joined(text, "pending orders not copied");
   if (MaxSignalAgeSeconds > 0) text = Joined(text, "only signals under " + IntegerToString(MaxSignalAgeSeconds) + "s old");
   return text;
}

string StopLossText()
{
   if (TrailingStopPips > 0) return "Trailing " + Pips(TrailingStopPips);
   if (FixedSLPips > 0) return "Fixed " + Pips(FixedSLPips);

   string text = InvertTrades ? "Sender's t/p (inverted)" : "Sender's s/l";
   if (MinSLPips > 0) text = Joined(text, "at least " + Pips(MinSLPips));
   if (MaxSLPips > 0) text = Joined(text, "at most " + Pips(MaxSLPips));
   if (!MirrorSLandTPChanges) text = Joined(text, "later changes not copied");
   return text;
}

string TakeProfitText()
{
   if (FixedTPPips > 0) return "Fixed " + Pips(FixedTPPips);

   string text = InvertTrades ? "Sender's s/l (inverted)" : "Sender's t/p";
   if (MaxTPPips > 0) text = Joined(text, "at most " + Pips(MaxTPPips));
   if (!MirrorSLandTPChanges) text = Joined(text, "later changes not copied");
   return text;
}

string ExitsText()
{
   string text = "";
   if (IgnoreAllExitSignals) text = "the sender's closes are ignored";
   else if (PreventPartialExits) text = "a partial close closes the whole copy";
   else if (IgnorePartialExits) text = "partial closes ignored";
   if (RequireSenderFillWithinMinutes > 0) text = Joined(text, "unmatched pending fills closed after " + IntegerToString(RequireSenderFillWithinMinutes) + " min");
   int ctIgnored = ArraySize(glIgnoredTickets);
   if (ctIgnored > 0) text = Joined(text, IntegerToString(ctIgnored) + (ctIgnored == 1 ? " ticket" : " tickets") + " left alone");
   return Capitalised(text);
}

string FiltersText()
{
   string text = "";
   if (IgnoreNewEntrySignals) text = "NO NEW TRADES";
   if (ArraySize(glPermittedSymbols) > 0) {
      string symbols = "";
      for (int i = 0; i < ArraySize(glPermittedSymbols); i++) symbols += (i > 0 ? ", " : "") + glPermittedSymbols[i];
      text = Joined(text, (glPermittedExclude ? "not " : "only ") + symbols);
   }
   if (BuySellOnly == BUYSELL_BUYS_ONLY) text = Joined(text, "buys only");
   if (BuySellOnly == BUYSELL_SELLS_ONLY) text = Joined(text, "sells only");
   if (MaxSpreadPips > 0) text = Joined(text, "spread up to " + Pips(MaxSpreadPips));
   if (MinSenderLotSize > 0 || MaxSenderLotSize > 0) text = Joined(text, "sender lots " + RangeText(MinSenderLotSize, MaxSenderLotSize));
   if (IgnoreOrdersSmallerThanLots > 0 || IgnoreOrdersLargerThanLots > 0) text = Joined(text, "lots " + RangeText(IgnoreOrdersSmallerThanLots, IgnoreOrdersLargerThanLots));
   if (CheckForExistingPosition == EXISTING_ANY) text = Joined(text, "one trade per symbol");
   if (CheckForExistingPosition == EXISTING_SAME_DIRECTION) text = Joined(text, "one trade per symbol and direction");
   return Capitalised(text);
}

string HoursText()
{
   string text = Trim(IncludeTradingTimes);

   string names[7] = {"Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"};
   string days[7];
   days[0] = Sunday_TradingTimes;
   days[1] = Monday_TradingTimes;
   days[2] = Tuesday_TradingTimes;
   days[3] = Wednesday_TradingTimes;
   days[4] = Thursday_TradingTimes;
   days[5] = Friday_TradingTimes;
   days[6] = Saturday_TradingTimes;
   // Monday first, as in the inputs
   for (int k = 1; k <= 7; k++) {
      int i = k % 7;
      string day = Trim(days[i]);
      if (day != "" && day != "00:00-23:59" && day != "0:00-23:59" && day != "0-23") text = Joined(text, names[i] + " " + day);
   }
   return (text == "") ? "" : text + " (broker time)";
}

string ProtectionText()
{
   string text = "";
   if (StopTradingBelowEquity > 0) text = Joined(text, "stop below " + Money(StopTradingBelowEquity, 0) + " equity");
   if (StopTradingAtDrawdownPercent != 0) {
      text = Joined(text, "stop at -" + Num(MathAbs(StopTradingAtDrawdownPercent)) + "% drawdown" + (CalculateProfitFromOwnOrdersOnly ? " of its own trades" : ""));
   }
   if (MaxCashRiskPerTrade > 0) text = Joined(text, "max risk " + Money(MaxCashRiskPerTrade) + " per trade");
   if (MaxOpenOrders_Total > 0) text = Joined(text, "max " + IntegerToString(MaxOpenOrders_Total) + " open");
   if (MaxOpenOrders_FromCopier > 0) text = Joined(text, "max " + IntegerToString(MaxOpenOrders_FromCopier) + " copies open");
   if (MaxTradesPerDay_Total > 0) text = Joined(text, IntegerToString(MaxTradesPerDay_Total) + " trades a day");
   if (MaxTradesPerDay_FromCopier > 0) text = Joined(text, IntegerToString(MaxTradesPerDay_FromCopier) + " copies a day");
   if (MaxLosingTradesPerDay_Total > 0) text = Joined(text, IntegerToString(MaxLosingTradesPerDay_Total) + " losses a day");
   if (MaxLosingTradesPerDay_FromCopier > 0) text = Joined(text, IntegerToString(MaxLosingTradesPerDay_FromCopier) + " losing copies a day");
   return (text == "") ? "Off" : Capitalised(text);
}

string OptionsText()
{
   string text = "magic " + IntegerToString(glMagic);
   if (InvertTrades) text = Joined(text, "trades inverted");
   if (UseCustomOrderComment != "") text = Joined(text, "comment \"" + UseCustomOrderComment + "\"");
   else if (UseOriginalOrderComments) text = Joined(text, "sender's comments");
   if (ArraySize(glMapSender) > 0) text = Joined(text, IntegerToString(ArraySize(glMapSender)) + " symbol mappings");
   if (Trim(ForexSymbolSuffix) != "") text = Joined(text, "forex suffix " + Trim(ForexSymbolSuffix));
   if (ArraySize(glPipSymbols) > 0) text = Joined(text, "custom pip sizes");
   if (NewOrders_AlertByEmail || ClosedOrders_AlertByEmail || RejectedOrders_AlertByEmail || Problems_AlertByEmail || NoHeartbeat_AlertByEmail) {
      text = Joined(text, "email alerts");
   }
   return Capitalised(text);
}

// The main settings, in words, for the dashboard
void BuildSettingsSummary()
{
   ArrayResize(glSettingLabels, 0);
   ArrayResize(glSettingValues, 0);

   if (glAppText != "") AddSetting("Set by", "TradeRelay app");
   AddSetting("Lot sizing", LotSizingText());

   string limits = "";
   if (LotSizing != LOTS_FIXED && MinLots > 0) limits = Joined(limits, "min " + Num(MinLots));
   if (LotSizing != LOTS_FIXED && MaxLots > 0) limits = Joined(limits, "max " + Num(MaxLots));
   if (LotSizing != LOTS_FIXED && RoundUpToBrokerMinimum) limits = Joined(limits, "up to the broker's minimum");
   if (LotSizingAlwaysRoundDown) limits = Joined(limits, "always rounded down");
   if (CentAccount) limits = Joined(limits, "cent account");
   if (ArraySize(glLotMultiplierSymbols) > 0) limits = Joined(limits, "per-symbol multipliers");
   AddSetting("Lot limits", Capitalised(limits));

   // In the same order as the input groups
   AddSetting("Stop loss", StopLossText());
   AddSetting("Take profit", TakeProfitText());
   AddSetting("Costs", CostsText());
   AddSetting("Entry", EntryText());
   AddSetting("Which trades", FiltersText());
   AddSetting("Trading hours", HoursText());
   AddSetting("Sender closes", ExitsText());
   AddSetting("Protection", ProtectionText());
   AddSetting("Other", OptionsText());
}
