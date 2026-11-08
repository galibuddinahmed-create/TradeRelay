/* *************************************************************************************
TradeRelay Sender

Publishes this account's open positions and pending orders, plus its current spread
and commission on each traded symbol, so that TradeRelay Receivers in other MT5
terminals on the same computer can copy them.

The sender never trades. It can run on an account logged in with the read-only
investor password.
************************************************************************************* */

#property copyright   "TradeRelay"
#property version     "2.30"
#property description "Publishes this account's trades to TradeRelay Receivers on the same computer."

#include "TradeRelayCommon.mqh"

input group "1. Connection"
input string Channel                    = "main";   // Channel name (separate several with commas to feed several receivers)
input bool   UseAppSettings             = true;     // Take settings from the TradeRelay app, when it has some for this account, instead of these inputs
input int    TradeWatchFrequencyMS      = 250;      // How often to publish trade changes, in milliseconds
input int    StartupDelaySeconds        = 5;        // After connecting, wait this many seconds before publishing (MT5 can briefly show no trades)

input group "2. Which trades to send"
input bool   IncludePendingOrders       = false;    // Send pending orders
input string IncludeSymbols             = "";       // Only these symbols, comma-separated; start with ! to exclude them instead (blank = all)
input string IncludeMagicNumbers        = "";       // Only these magic numbers (0 = manual trades); ranges like 100-799; ! to exclude; or file:name.txt
input string IncludeOrderComments       = "";       // Only trades whose comment contains one of these; "quoted" = exact; ! to exclude
input bool   CopyMT5WorkingMarketOrders = false;    // Send market orders before the broker confirms them (faster; a rejected order is copied briefly)

input group "3. When to send new trades"
input bool   RequireStopLoss            = true;     // Wait until a new trade has a s/l
input int    WaitForSeconds             = 0;        // Wait until a new trade is this many seconds old (0 = off)
input double WaitForProfitPips          = 0;        // Wait until a new trade is this many pips in profit (0 = off)
input bool   AllowExistingOrders        = false;    // Also send trades that were already open when the sender started
input bool   BroadcastAllOrdersAtMarket = false;    // Tell receivers to enter at market, however far price has moved

input group "4. Lot size sent"
input double UseFixedLotSize            = 0;        // Send this lot size for every trade (0 = the real lot size)
input double LotSizeMultiplier          = 1.0;      // Multiply the lot size sent by this
input string SymbolMultipliers          = "";       // Multiplier per symbol, e.g. GBPUSD=2,USDCHF=0.5 (instead of the one above)

input group "5. Stop loss and take profit sent"
input bool   HideSLandTP                = false;    // Don't send the s/l and t/p
input double AddPipsToSL                = 0;        // Move the s/l sent this many pips further from the entry
input double AddPipsToTP                = 0;        // Move the t/p sent this many pips further from the entry
input double FixedSLPipsIfNone          = 0;        // Send a s/l this many pips from the entry when a trade has none (0 = off)

input group "6. Costs and pip sizes"
input double DefaultCommissionPerLot    = 0.0;      // Round-turn commission per lot, for symbols with no closed trades in this account's history
input string CustomPipSizes             = "";       // Pip sizes, e.g. XAUUSD=0.1,GER40=1 (default: 10 points on 3/5-digit prices, else 1 point)

input group "7. Dashboard"
input bool   ShowDashboard              = true;     // Show the dashboard (click it to collapse)
input ENUM_DASHBOARD_CORNER DashboardCorner = DASHBOARD_TOP_LEFT; // Position
input int    DashboardScale             = 100;      // Size in %, e.g. 125 or 150 on high-resolution screens
input string UserDescription            = "";       // Description shown on the dashboard
input color  BackgroundColour           = C'24,28,36';    // Background colour
input color  LabelColour                = C'228,232,238'; // Text colour
input color  AccentColour               = C'72,149,239';  // Accent colour

input group "8. Warnings"
input bool   SendWarningsByEmail        = false;    // Email warnings (needs email set up in Tools > Options > Email)
input string WarningEmailSubjectLine    = "TradeRelay Sender warning"; // Warning email subject

input group "9. Advanced"
input bool   SendOrderComments          = true;     // Send order comments (for receivers that use the sender's comments)
input bool   AllowMT5NettingAccount     = false;    // Allow sending from a netting account

#include "TradeRelaySenderSettings.mqh"

string   glChannels[];
string   glSymbolFilter[];
bool     glSymbolExclude = false;
long     glMagicFrom[];
long     glMagicTo[];
bool     glMagicExclude = false;
string   glCommentFilter[];
bool     glCommentExclude = false;
string   glMultiplierSymbols[];
double   glMultiplierValues[];
string   glPipSymbols[];
double   glPipSizes[];

ulong    glSequence = 0;
datetime glConnectedSince = 0;
datetime glDisconnectedSince = 0;
bool     glExistingMarked = false;
int      glWriteFailures = 0;
int      glConsecutiveFailures = 0;
string   glWarned[];
string   glLastWarning = "";

// Dashboard
CDashboard glDashboard;
ulong    glLastPanel = 0;
string   glStatus = "Starting";
string   glStatusBadge = "Starting";
int      glStatusLevel = DASH_NEUTRAL;
int      glPublished = 0;
int      glHeldExisting = 0;
int      glHeldWaiting = 0;
datetime glLastWrite = 0;
string   glSettingLabels[];
string   glSettingValues[];
int      glTimerMs = 0;

// When each trade became available for copying (0 = not yet), and whether it was
// already open when the sender started, by id
ulong    glTrackIds[];
datetime glTrackEligible[];
bool     glTrackBlocked[];
datetime glTrackLastSeen[];

// Volume each position was opened with, by position ID
long     glVolumeIds[];
double   glVolumeInitial[];


int OnInit()
{
   ResetSettings();
   if (!ParseSettings()) return INIT_PARAMETERS_INCORRECT;

   BuildSettingsSummary();
   StartDashboard();

   FolderCreate(TR_FOLDER, FILE_COMMON);
   FolderCreate(TR_FOLDER + "\\app", FILE_COMMON);
   glTimerMs = MathMax(50, TradeWatchFrequencyMS);
   EventSetMillisecondTimer(glTimerMs);

   // The app's settings, if it has any for this account, replace the inputs
   ResetAppLink(UseAppSettings);
   CheckAppSettings();

   Publish(true);
   WriteAppStatus();
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   EventKillTimer();

   // Tell receivers straight away that the sender has stopped, so that they
   // pause instead of waiting for the heartbeat to go stale
   Publish(false);
   WriteAppStatus(false);
   glDashboard.Destroy();
}

void OnTimer()
{
   CheckAppSettings();
   Publish(true);
   WriteAppStatus();
}

// Publish trade changes immediately rather than waiting for the timer
void OnTradeTransaction(const MqlTradeTransaction& trans, const MqlTradeRequest& request, const MqlTradeResult& result)
{
   Publish(true);
}

// Clicking the dashboard collapses or expands it
void OnChartEvent(const int id, const long& lparam, const double& dparam, const string& sparam)
{
   if (id == CHARTEVENT_OBJECT_CLICK && glDashboard.IsPanel(sparam)) {
      glDashboard.ToggleCollapsed();
      ShowPanel(true);
   }
}


/* *************************************************************************************
Settings
************************************************************************************* */

bool ParseSettings()
{
   bool unused = false;
   ParseFilterList(Channel, glChannels, unused);
   if (ArraySize(glChannels) == 0) {
      Alert("TradeRelay Sender: enter a channel name");
      return false;
   }
   for (int i = 0; i < ArraySize(glChannels); i++) {
      if (!IsValidChannel(glChannels[i])) {
         Alert("TradeRelay Sender: channel names can only contain letters, digits, - and _ (up to 32 characters)");
         return false;
      }
   }

   ParseFilterList(IncludeSymbols, glSymbolFilter, glSymbolExclude);
   ParseFilterList(IncludeOrderComments, glCommentFilter, glCommentExclude);
   if (!ParseMagicNumbers(IncludeMagicNumbers)) {
      Alert("TradeRelay Sender: IncludeMagicNumbers should look like 0,1234,100-799 or file:magics.txt");
      return false;
   }
   if (!ParseKeyValues(SymbolMultipliers, glMultiplierSymbols, glMultiplierValues)) {
      Alert("TradeRelay Sender: SymbolMultipliers should look like GBPUSD=2,USDCHF=0.5");
      return false;
   }
   if (!ParseKeyValues(CustomPipSizes, glPipSymbols, glPipSizes)) {
      Alert("TradeRelay Sender: CustomPipSizes should look like XAUUSD=0.1,GER40=1");
      return false;
   }
   return true;
}

void StartDashboard()
{
   glDashboard.Destroy();
   glDashboard.Init("TradeRelaySender", "TradeRelay Sender", "v" + TR_VERSION, DashboardCorner, DashboardScale,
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
   if (!AppSettingsChanged("sender", text)) return;

   // Tell receivers straight away, in case this sender no longer feeds them. Those it
   // still feeds won't notice: it publishes again as soon as this has finished.
   if (glLastWrite > 0 && glIdleReason == "") Publish(false);

   ResetSettings();
   glAppError = "";
   glIdleReason = "";
   if (text != "" && !ApplyAppSettings(text)) {
      glIdleReason = "The app's settings can't be used: " + glAppError;
   } else if (Trim(Channel) == "") {
      ArrayResize(glChannels, 0);
      glIdleReason = "No receivers connected in the TradeRelay app";
   } else if (!ParseSettings()) {
      glIdleReason = "The app's settings can't be used: see the Experts tab";
   }

   int timerMs = MathMax(50, TradeWatchFrequencyMS);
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

// Tells the app what this sender is doing, once a second
void WriteAppStatus(bool running = true)
{
   if (glAppKey == "") return;
   WriteAppSettingsInForce("sender", SettingsText());
   if (running && GetTickCount64() - glAppStatusTime < 1000) return;
   glAppStatusTime = GetTickCount64();

   string text = AppStatusCommon("sender", running, UseAppSettings, glStatus, glStatusBadge, glStatusLevel);
   text += StatusLine("channel", Channel);
   text += StatusLine("published", IntegerToString(glPublished));
   text += StatusLine("heldWaiting", IntegerToString(glHeldWaiting));
   text += StatusLine("heldExisting", IntegerToString(glHeldExisting));
   text += StatusLine("writeFailures", IntegerToString(glWriteFailures));
   text += StatusLine("warning", glLastWarning);
   text += "END\n";
   WriteCommonText(AppFile(glAppKey, "sender", "status"), text);
}


/* *************************************************************************************
Which orders to send
************************************************************************************* */

// Accepts e.g. "0,1234,100-799", "!0", or "file:magics.txt" (in MQL5\Files, one entry
// per line or separated by commas/spaces)
bool ParseMagicNumbers(string spec)
{
   ArrayResize(glMagicFrom, 0);
   ArrayResize(glMagicTo, 0);
   spec = Trim(spec);
   glMagicExclude = (StringSubstr(spec, 0, 1) == "!");
   if (glMagicExclude) spec = Trim(StringSubstr(spec, 1));

   if (StringSubstr(spec, 0, 5) == "file:") {
      string fileName = Trim(StringSubstr(spec, 5));
      int h = FileOpen(fileName, FILE_READ | FILE_TXT | FILE_ANSI);
      if (h == INVALID_HANDLE) {
         Print("TradeRelay Sender: can't open ", fileName, " in MQL5\\Files for IncludeMagicNumbers");
         return false;
      }
      spec = "";
      while (!FileIsEnding(h)) spec += FileReadString(h) + ",";
      FileClose(h);
   }

   StringReplace(spec, ";", ",");
   StringReplace(spec, " ", ",");
   StringReplace(spec, "\t", ",");

   string parts[];
   int ctParts = StringSplit(spec, ',', parts);
   for (int i = 0; i < ctParts; i++) {
      string entry = Trim(parts[i]);
      if (entry == "") continue;

      string range[];
      int ctRange = StringSplit(entry, '-', range);
      if (ctRange < 1 || ctRange > 2) return false;

      int sz = ArraySize(glMagicFrom);
      ArrayResize(glMagicFrom, sz + 1);
      ArrayResize(glMagicTo, sz + 1);
      glMagicFrom[sz] = StringToInteger(range[0]);
      glMagicTo[sz] = StringToInteger(range[ctRange - 1]);
   }
   return true;
}

bool PassesMagicFilter(long magic)
{
   int sz = ArraySize(glMagicFrom);
   if (sz == 0) return true;

   bool listed = false;
   for (int i = 0; i < sz && !listed; i++) {
      if (magic >= glMagicFrom[i] && magic <= glMagicTo[i]) listed = true;
   }
   return glMagicExclude ? !listed : listed;
}

// Comment contains any listed text; "quoted" entries must match the whole comment
bool PassesCommentFilter(string comment)
{
   int sz = ArraySize(glCommentFilter);
   if (sz == 0) return true;

   bool listed = false;
   for (int i = 0; i < sz && !listed; i++) {
      string entry = glCommentFilter[i];
      int len = StringLen(entry);
      if (len >= 2 && StringGetCharacter(entry, 0) == '"' && StringGetCharacter(entry, len - 1) == '"') {
         listed = (comment == StringSubstr(entry, 1, len - 2));
      } else {
         listed = (StringFind(comment, entry) >= 0);
      }
   }
   return glCommentExclude ? !listed : listed;
}

bool ShouldSend(string symbol, long magic, string comment)
{
   return PassesFilterList(symbol, glSymbolFilter, glSymbolExclude) && PassesMagicFilter(magic) && PassesCommentFilter(comment);
}

// Records the trades open when the sender first becomes ready. Unless
// AllowExistingOrders is on, receivers manage existing copies of these but don't
// open new ones.
void MarkExistingOrders()
{
   int ctPositions = PositionsTotal();
   for (int i = 0; i < ctPositions; i++) {
      if (PositionGetTicket(i) == 0) continue;
      int idx = FindOrAddTrack((ulong)PositionGetInteger(POSITION_IDENTIFIER));
      glTrackBlocked[idx] = !AllowExistingOrders;
   }

   int ctOrders = OrdersTotal();
   for (int i = 0; i < ctOrders; i++) {
      ulong ticket = OrderGetTicket(i);
      if (ticket == 0) continue;
      int idx = FindOrAddTrack(ticket);
      glTrackBlocked[idx] = !AllowExistingOrders;
   }
   glExistingMarked = true;
}

int FindOrAddTrack(ulong id)
{
   int sz = ArraySize(glTrackIds);
   for (int i = 0; i < sz; i++) {
      if (glTrackIds[i] == id) return i;
   }

   ArrayResize(glTrackIds, sz + 1);
   ArrayResize(glTrackEligible, sz + 1);
   ArrayResize(glTrackBlocked, sz + 1);
   ArrayResize(glTrackLastSeen, sz + 1);
   glTrackIds[sz] = id;
   glTrackEligible[sz] = 0;
   glTrackBlocked[sz] = false;
   glTrackLastSeen[sz] = TimeLocal();
   return sz;
}

// Forgets trades which haven't been seen for two minutes
void PruneTracks()
{
   for (int i = ArraySize(glTrackIds) - 1; i >= 0; i--) {
      if (TimeLocal() - glTrackLastSeen[i] < 120) continue;

      int last = ArraySize(glTrackIds) - 1;
      glTrackIds[i] = glTrackIds[last];
      glTrackEligible[i] = glTrackEligible[last];
      glTrackBlocked[i] = glTrackBlocked[last];
      glTrackLastSeen[i] = glTrackLastSeen[last];
      ArrayResize(glTrackIds, last);
      ArrayResize(glTrackEligible, last);
      ArrayResize(glTrackBlocked, last);
      ArrayResize(glTrackLastSeen, last);
   }
}

// Seconds since the trade became available for copying, or -1 if receivers
// shouldn't open it (yet). Once available, a trade stays available.
long SignalAge(ulong id, bool isPosition, double actualSL, datetime openTime, double profitPips)
{
   int idx = FindOrAddTrack(id);
   glTrackLastSeen[idx] = TimeLocal();
   if (glTrackBlocked[idx]) {
      glHeldExisting++;
      return -1;
   }

   if (glTrackEligible[idx] == 0) {
      bool waiting = (RequireStopLoss && actualSL <= 0 && FixedSLPipsIfNone <= 0)
                  || (isPosition && WaitForSeconds > 0 && TimeTradeServer() - openTime < WaitForSeconds)
                  || (isPosition && WaitForProfitPips > 0 && profitPips < WaitForProfitPips);
      if (waiting) {
         glHeldWaiting++;
         return -1;
      }
      glTrackEligible[idx] = TimeLocal();
   }
   return (long)(TimeLocal() - glTrackEligible[idx]);
}


/* *************************************************************************************
Lot sizes and prices as sent
************************************************************************************* */

// Volume the position was opened with, so that receivers can mirror partial closes
double GetInitialVolume(long positionId, double currentVolume)
{
   int szCache = ArraySize(glVolumeIds);
   int idx = -1;
   for (int i = 0; i < szCache; i++) {
      if (glVolumeIds[i] == positionId) {idx = i; break;}
   }
   if (idx >= 0 && glVolumeInitial[idx] >= currentVolume) return glVolumeInitial[idx];

   double initial = 0;
   if (HistorySelectByPosition(positionId)) {
      int ctDeals = HistoryDealsTotal();
      for (int i = 0; i < ctDeals; i++) {
         ulong deal = HistoryDealGetTicket(i);
         if (HistoryDealGetInteger(deal, DEAL_ENTRY) == DEAL_ENTRY_IN) initial += HistoryDealGetDouble(deal, DEAL_VOLUME);
      }
   }

   // History can lag just after a position opens. Don't cache until it's there.
   if (initial < currentVolume) return currentVolume;

   if (idx < 0) {
      idx = szCache;
      ArrayResize(glVolumeIds, szCache + 1);
      ArrayResize(glVolumeInitial, szCache + 1);
      glVolumeIds[idx] = positionId;
   }
   glVolumeInitial[idx] = initial;
   return initial;
}

// Applies UseFixedLotSize, or the symbol's multiplier, keeping the ratio of current
// to initial volume so that partial closes still come through
void SentVolumes(string symbol, double volume, double initialVolume, double& sentVolume, double& sentInitial)
{
   if (UseFixedLotSize > 0) {
      sentInitial = UseFixedLotSize;
      sentVolume = (initialVolume > 0) ? UseFixedLotSize * volume / initialVolume : UseFixedLotSize;
      return;
   }

   double multiplier = LookupValue(symbol, glMultiplierSymbols, glMultiplierValues, LotSizeMultiplier);
   sentVolume = volume * multiplier;
   sentInitial = initialVolume * multiplier;
}

// Applies HideSLandTP, FixedSLPipsIfNone, AddPipsToSL and AddPipsToTP
void SentStops(string symbol, bool isBuy, double entry, double& sl, double& tp)
{
   if (HideSLandTP) {
      sl = 0;
      tp = 0;
      return;
   }

   double pip = PipSize(symbol, glPipSymbols, glPipSizes);
   int digits = (int)SymbolInfoInteger(symbol, SYMBOL_DIGITS);
   if (sl <= 0 && FixedSLPipsIfNone > 0 && entry > 0) sl = isBuy ? entry - FixedSLPipsIfNone * pip : entry + FixedSLPipsIfNone * pip;
   if (sl > 0 && AddPipsToSL != 0) sl = isBuy ? sl - AddPipsToSL * pip : sl + AddPipsToSL * pip;
   if (tp > 0 && AddPipsToTP != 0) tp = isBuy ? tp + AddPipsToTP * pip : tp - AddPipsToTP * pip;
   sl = NormalizeDouble(MathMax(0.0, sl), digits);
   tp = NormalizeDouble(MathMax(0.0, tp), digits);
}

string ItemLine(ulong id, string symbol, int type, double volume, double initialVolume, double price,
                double sl, double tp, long signalAge, long expirySeconds, string comment)
{
   double sentVolume = 0, sentInitial = 0;
   SentVolumes(symbol, volume, initialVolume, sentVolume, sentInitial);
   SentStops(symbol, IsBuyType(type), price, sl, tp);

   return StringFormat("ITEM|%I64u|%s|%d|%s|%s|%s|%s|%s|%I64d|%I64d|c:%s\n", id, symbol, type,
                       DoubleToString(sentVolume, 8), DoubleToString(sentInitial, 8), DoubleToString(price, 8),
                       DoubleToString(sl, 8), DoubleToString(tp, 8), signalAge, expirySeconds,
                       SendOrderComments ? CleanText(comment) : "");
}


/* *************************************************************************************
Publishing
************************************************************************************* */

// Ready once the terminal has been connected for StartupDelaySeconds. Just after
// connecting, MT5 can briefly report no positions, which would make receivers
// close everything.
bool UpdateReady()
{
   bool connected = TerminalInfoInteger(TERMINAL_CONNECTED) && AccountInfoInteger(ACCOUNT_LOGIN) > 0;
   if (!connected) {
      glConnectedSince = 0;
      if (glDisconnectedSince == 0) glDisconnectedSince = TimeLocal();
      SetStatus("Not connected to the broker; receivers are paused", "Offline", DASH_ERROR);
      if (TimeLocal() - glDisconnectedSince >= 60) Warn("disconnected", "The sender has been disconnected from the broker for over a minute; receivers are paused");
      return false;
   }
   glDisconnectedSince = 0;
   ClearWarning("disconnected");

   if (!AllowMT5NettingAccount && AccountInfoInteger(ACCOUNT_MARGIN_MODE) != ACCOUNT_MARGIN_MODE_RETAIL_HEDGING) {
      SetStatus("Netting account: turn on AllowMT5NettingAccount to send from it", "Blocked", DASH_ERROR);
      Warn("netting", "This is a netting account. Turn on AllowMT5NettingAccount to send from it.");
      return false;
   }

   if (glConnectedSince == 0) glConnectedSince = TimeLocal();
   if (TimeLocal() - glConnectedSince < StartupDelaySeconds) {
      SetStatus("Starting up; receivers wait until the sender is ready", "Starting", DASH_NEUTRAL);
      return false;
   }
   return true;
}

void AddUnique(string value, string& values[])
{
   int sz = ArraySize(values);
   for (int i = 0; i < sz; i++) {
      if (values[i] == value) return;
   }
   ArrayResize(values, sz + 1);
   values[sz] = value;
}

double ProfitPips(string symbol, bool isBuy, double openPrice)
{
   double pip = PipSize(symbol, glPipSymbols, glPipSizes);
   if (pip <= 0) return 0;
   double price = isBuy ? SymbolInfoDouble(symbol, SYMBOL_BID) : SymbolInfoDouble(symbol, SYMBOL_ASK);
   return (isBuy ? price - openPrice : openPrice - price) / pip;
}

void Publish(bool running)
{
   if (glIdleReason != "") {
      glPublished = 0;
      SetStatus(glIdleReason, "Idle", DASH_NEUTRAL);
      if (running) ShowPanel(false);
      return;
   }

   glHeldExisting = 0;
   glHeldWaiting = 0;
   bool ready = running && UpdateReady();
   if (ready && !glExistingMarked) MarkExistingOrders();
   glSequence++;

   if (ArraySize(glVolumeIds) > 500) {
      ArrayResize(glVolumeIds, 0);
      ArrayResize(glVolumeInitial, 0);
   }

   string items = "";
   string symbols[];
   int ctItems = 0;

   if (ready) {
      long positionIds[];
      int ctPositions = PositionsTotal();
      ArrayResize(positionIds, ctPositions);

      for (int i = 0; i < ctPositions; i++) {
         ulong ticket = PositionGetTicket(i);
         positionIds[i] = (ticket > 0) ? PositionGetInteger(POSITION_IDENTIFIER) : 0;
         if (ticket == 0) continue;

         string symbol = PositionGetString(POSITION_SYMBOL);
         string comment = PositionGetString(POSITION_COMMENT);
         if (!ShouldSend(symbol, PositionGetInteger(POSITION_MAGIC), comment)) continue;

         long positionId = positionIds[i];
         int type = (int)PositionGetInteger(POSITION_TYPE);
         double volume = PositionGetDouble(POSITION_VOLUME);
         double openPrice = PositionGetDouble(POSITION_PRICE_OPEN);
         double sl = PositionGetDouble(POSITION_SL);
         long age = SignalAge((ulong)positionId, true, sl, (datetime)PositionGetInteger(POSITION_TIME), ProfitPips(symbol, IsBuyType(type), openPrice));

         items += ItemLine((ulong)positionId, symbol, type, volume, GetInitialVolume(positionId, volume), openPrice,
                           sl, PositionGetDouble(POSITION_TP), age, 0, comment);
         AddUnique(symbol, symbols);
         ctItems++;
      }

      int ctOrders = OrdersTotal();
      for (int i = 0; i < ctOrders; i++) {
         ulong ticket = OrderGetTicket(i);
         if (ticket == 0) continue;

         int type = (int)OrderGetInteger(ORDER_TYPE);
         bool isWorkingMarket = (type == ORDER_TYPE_BUY || type == ORDER_TYPE_SELL);
         bool isPending = (type >= ORDER_TYPE_BUY_LIMIT && type <= ORDER_TYPE_SELL_STOP);
         if (isWorkingMarket && !CopyMT5WorkingMarketOrders) continue;
         if (isPending && !IncludePendingOrders) continue;
         if (!isWorkingMarket && !isPending) continue;

         // A market order which has already become a position is sent as the position
         if (isWorkingMarket) {
            bool filled = false;
            for (int j = 0; j < ctPositions && !filled; j++) filled = (positionIds[j] == (long)ticket);
            if (filled) continue;
         }

         string symbol = OrderGetString(ORDER_SYMBOL);
         string comment = OrderGetString(ORDER_COMMENT);
         if (!ShouldSend(symbol, OrderGetInteger(ORDER_MAGIC), comment)) continue;

         double price = OrderGetDouble(ORDER_PRICE_OPEN);
         if (price <= 0) price = IsBuyType(type) ? SymbolInfoDouble(symbol, SYMBOL_ASK) : SymbolInfoDouble(symbol, SYMBOL_BID);

         long expiry = 0;
         ENUM_ORDER_TYPE_TIME typeTime = (ENUM_ORDER_TYPE_TIME)OrderGetInteger(ORDER_TYPE_TIME);
         if (isPending && (typeTime == ORDER_TIME_SPECIFIED || typeTime == ORDER_TIME_SPECIFIED_DAY)) {
            expiry = MathMax((long)1, (long)((datetime)OrderGetInteger(ORDER_TIME_EXPIRATION) - TimeTradeServer()));
         }

         double sl = OrderGetDouble(ORDER_SL);
         long age = SignalAge(ticket, false, sl, (datetime)OrderGetInteger(ORDER_TIME_SETUP), 0);

         items += ItemLine(ticket, symbol, type, OrderGetDouble(ORDER_VOLUME_CURRENT), OrderGetDouble(ORDER_VOLUME_INITIAL),
                           price, sl, OrderGetDouble(ORDER_TP), age, expiry, comment);
         AddUnique(symbol, symbols);
         ctItems++;
      }

      PruneTracks();
      glPublished = ctItems;
      SetStatus("Connected; receivers can copy", "Live", DASH_OK);
   } else if (!running) {
      SetStatus("Stopped", "Stopped", DASH_NEUTRAL);
   }

   string body = "";
   int ctSymbols = ArraySize(symbols);
   for (int i = 0; i < ctSymbols; i++) {
      body += StringFormat("SYM|%s|%s|%s|%s|%s\n", symbols[i], SymbolInfoString(symbols[i], SYMBOL_CURRENCY_PROFIT),
                           DoubleToString(GetSpread(symbols[i]), 8),
                           DoubleToString(GetCommissionDistance(symbols[i], DefaultCommissionPerLot), 8),
                           DoubleToString(SymbolInfoDouble(symbols[i], SYMBOL_TRADE_CONTRACT_SIZE), 4));
   }
   body += items;
   body += StringFormat("END|%I64u\n", glSequence);

   bool allWritten = true;
   int ctChannels = ArraySize(glChannels);
   for (int i = 0; i < ctChannels; i++) {
      string header = StringFormat("HDR|%d|%s|%I64u|%I64d|%d|%I64d|%s|%s|%s|%d\n", TR_PROTOCOL_VERSION, glChannels[i], glSequence,
                                   (long)TimeGMT(), ready ? 1 : 0, AccountInfoInteger(ACCOUNT_LOGIN),
                                   DoubleToString(AccountInfoDouble(ACCOUNT_BALANCE), 2),
                                   DoubleToString(AccountInfoDouble(ACCOUNT_EQUITY), 2), AccountInfoString(ACCOUNT_CURRENCY),
                                   BroadcastAllOrdersAtMarket ? 1 : 0);
      if (!WriteSnapshot(glChannels[i], header + body)) allWritten = false;
   }

   if (allWritten) {
      glConsecutiveFailures = 0;
      glLastWrite = TimeLocal();
      ClearWarning("writes");
   } else {
      glWriteFailures++;
      glConsecutiveFailures++;
      if (glConsecutiveFailures * MathMax(50, TradeWatchFrequencyMS) >= 10000) {
         Warn("writes", "The sender hasn't been able to write its trades file for 10 seconds; receivers will pause");
      }
   }

   if (running) ShowPanel(false);
}

// Writes to a temporary file and then moves it into place, so that receivers
// never see a half-written snapshot. If a receiver happens to have the file open,
// the move fails and is simply retried on the next publish.
bool WriteSnapshot(string channel, string content)
{
   uchar bytes[];
   int len = StringToCharArray(content, bytes, 0, WHOLE_ARRAY, CP_UTF8);
   if (len > 0 && bytes[len - 1] == 0) len--;

   int h = FileOpen(SnapshotTempFile(channel), FILE_WRITE | FILE_BIN | FILE_COMMON);
   if (h == INVALID_HANDLE) return false;
   FileWriteArray(h, bytes, 0, len);
   FileClose(h);

   return FileMove(SnapshotTempFile(channel), FILE_COMMON, SnapshotFile(channel), FILE_COMMON | FILE_REWRITE);
}


/* *************************************************************************************
Display and warnings
************************************************************************************* */

void SetStatus(string status, string badge, int level)
{
   glStatus = status;
   glStatusBadge = badge;
   glStatusLevel = level;
}

void ShowPanel(bool force)
{
   if (!ShowDashboard) return;
   if (!force && GetTickCount64() - glLastPanel < 500) return;
   glLastPanel = GetTickCount64();

   string account = "#" + IntegerToString(AccountInfoInteger(ACCOUNT_LOGIN));
   glDashboard.Begin(Joined(UserDescription, Joined(account, AccountInfoString(ACCOUNT_COMPANY))), glStatusBadge, glStatusLevel);

   glDashboard.Section("Live");
   glDashboard.Row("Status", glStatus, glStatusLevel == DASH_OK ? clrNONE : DashLevelColour(glStatusLevel));

   int ctChannels = ArraySize(glChannels);
   string channels = (ctChannels == 1) ? "channel " + glChannels[0] : IntegerToString(ctChannels) + " channels";
   glDashboard.Row("Publishing", IntegerToString(glPublished) + (glPublished == 1 ? " trade" : " trades") + Sep() + channels);

   if (glHeldWaiting + glHeldExisting > 0) {
      string held = "";
      if (glHeldWaiting > 0) held = Joined(held, IntegerToString(glHeldWaiting) + " waiting to be sent");
      if (glHeldExisting > 0) held = Joined(held, IntegerToString(glHeldExisting) + " open before the sender started");
      glDashboard.Row("Held back", held, glHeldWaiting > 0 ? DashLevelColour(DASH_WARNING) : clrNONE);
   }

   glDashboard.Row("Account", Money(AccountInfoDouble(ACCOUNT_EQUITY)) + " " + AccountInfoString(ACCOUNT_CURRENCY) + " equity");

   string file = (glLastWrite > 0) ? "Updated " + TimeToString(glLastWrite, TIME_SECONDS) : "Not written yet";
   if (glWriteFailures > 0) file = Joined(file, IntegerToString(glWriteFailures) + " writes skipped");
   glDashboard.Row("Trades file", file);

   glDashboard.Section("Settings");
   for (int i = 0; i < ArraySize(glSettingLabels); i++) glDashboard.Row(glSettingLabels[i], glSettingValues[i]);

   if (glLastWarning != "") {
      glDashboard.Section("Warning");
      glDashboard.Text(glLastWarning, DashLevelColour(DASH_WARNING));
   }
   glDashboard.Render();
}

void AddSetting(string label, string value)
{
   int sz = ArraySize(glSettingLabels);
   ArrayResize(glSettingLabels, sz + 1);
   ArrayResize(glSettingValues, sz + 1);
   glSettingLabels[sz] = label;
   glSettingValues[sz] = value;
}

string ListText(string& entries[], bool exclude, string whenEmpty)
{
   if (ArraySize(entries) == 0) return whenEmpty;

   string text = "";
   for (int i = 0; i < ArraySize(entries); i++) text += (i > 0 ? ", " : "") + entries[i];
   return exclude ? "All except " + text : text;
}

string PipsChange(double pips)
{
   return (pips > 0 ? "+" : "") + Num(pips, 1) + " pips";
}

// The main settings, in words, for the dashboard
void BuildSettingsSummary()
{
   ArrayResize(glSettingLabels, 0);
   ArrayResize(glSettingValues, 0);

   if (glAppText != "") AddSetting("Set by", "TradeRelay app");

   // In the same order as the input groups
   AddSetting(ArraySize(glChannels) == 1 ? "Channel" : "Channels", ListText(glChannels, false, "None"));

   AddSetting("Sends", (IncludePendingOrders ? "Positions and pending orders" : "Positions only")
                       + (CopyMT5WorkingMarketOrders ? Sep() + "unconfirmed market orders" : ""));
   AddSetting("Symbols", ListText(glSymbolFilter, glSymbolExclude, "All"));
   AddSetting("Magic numbers", Trim(IncludeMagicNumbers) == "" ? "All" : Trim(IncludeMagicNumbers));
   if (ArraySize(glCommentFilter) > 0) AddSetting("Comments", ListText(glCommentFilter, glCommentExclude, "All"));

   string newTrades = "";
   if (RequireStopLoss && FixedSLPipsIfNone <= 0) newTrades = "wait for a s/l";
   if (WaitForSeconds > 0) newTrades = Joined(newTrades, "wait " + IntegerToString(WaitForSeconds) + "s");
   if (WaitForProfitPips > 0) newTrades = Joined(newTrades, "wait for " + Num(WaitForProfitPips, 1) + " pips profit");
   AddSetting("New trades", newTrades == "" ? "Sent straight away" : Capitalised(newTrades));
   AddSetting("Existing trades", AllowExistingOrders ? "Sent when the sender starts" : "Not sent when the sender starts");

   string lots = "As traded";
   if (UseFixedLotSize > 0) {
      lots = "Fixed " + Num(UseFixedLotSize) + " lots";
   } else {
      if (MathAbs(LotSizeMultiplier - 1) > 0.000001) lots = "Lots " + ShortToString(0x00D7) + " " + Num(LotSizeMultiplier);
      if (ArraySize(glMultiplierSymbols) > 0) lots = Joined(lots, "per-symbol multipliers");
   }
   AddSetting("Lot size", lots);

   string stops = "";
   if (HideSLandTP) {
      stops = "Hidden from receivers";
   } else {
      if (AddPipsToSL != 0) stops = Joined(stops, "s/l " + PipsChange(AddPipsToSL));
      if (AddPipsToTP != 0) stops = Joined(stops, "t/p " + PipsChange(AddPipsToTP));
      if (FixedSLPipsIfNone > 0) stops = Joined(stops, Num(FixedSLPipsIfNone, 1) + "-pip s/l if none");
      if (stops == "") stops = "As traded";
   }
   AddSetting("S/L and t/p", Capitalised(stops));
   if (BroadcastAllOrdersAtMarket) AddSetting("Receivers", "Told to trade at market");

   string other = "";
   if (!SendOrderComments) other = Joined(other, "comments not sent");
   if (ArraySize(glPipSymbols) > 0) other = Joined(other, "custom pip sizes");
   if (AllowMT5NettingAccount) other = Joined(other, "netting allowed");
   if (SendWarningsByEmail) other = Joined(other, "email warnings");
   if (other != "") AddSetting("Other", Capitalised(other));
}

// Shows a warning once (until ClearWarning), and emails it if SendWarningsByEmail is on
void Warn(string key, string message)
{
   int sz = ArraySize(glWarned);
   for (int i = 0; i < sz; i++) {
      if (glWarned[i] == key) return;
   }
   ArrayResize(glWarned, sz + 1);
   glWarned[sz] = key;
   glLastWarning = TimeToString(TimeLocal(), TIME_SECONDS) + "  " + message;

   Print("TradeRelay Sender warning: ", message);
   if (SendWarningsByEmail) {
      SendMail(WarningEmailSubjectLine, StringFormat("Account #%I64d, channel %s: %s", AccountInfoInteger(ACCOUNT_LOGIN), Channel, message));
   }
}

void ClearWarning(string key)
{
   int sz = ArraySize(glWarned);
   for (int i = 0; i < sz; i++) {
      if (glWarned[i] != key) continue;
      glWarned[i] = glWarned[sz - 1];
      ArrayResize(glWarned, sz - 1);
      if (sz == 1) glLastWarning = "";
      return;
   }
}
