/* *************************************************************************************
TradeRelay - code shared by the sender and receiver.

The sender writes a snapshot of its open positions and pending orders to a file in
the terminals' shared Common\Files\TradeRelay folder, several times a second. The
receiver reads that snapshot and makes its own account match it.

Snapshot format: one record per line, fields separated by |
   HDR|version|channel|sequence|time (GMT, unix)|ready (0/1)|login|balance|equity|currency|all at market (0/1)
   SYM|symbol|profit currency|spread|commission distance|contract size
   ITEM|id|symbol|type|volume|initial volume|price|sl|tp|signal age|expiry seconds|c:comment
   END|sequence

The id is the position identifier for positions and the ticket for orders. These
are the same number in MT5, so an order keeps its id when it fills.

Signal age is the number of seconds since the sender started offering the trade
for copying, or -1 if receivers should manage existing copies of it but not open
new ones (e.g. it was already open when the sender started, or it is still
waiting for a s/l).
************************************************************************************* */

#define TR_PROTOCOL_VERSION   2
#define TR_FOLDER             "TradeRelay"
#define TR_COMMENT_PREFIX     "TR|"


string SnapshotFile(string channel)
{
   return TR_FOLDER + "\\" + channel + ".txt";
}

string SnapshotTempFile(string channel)
{
   return TR_FOLDER + "\\" + channel + ".tmp";
}

// Channel names become file names, so only allow letters, digits, - and _
bool IsValidChannel(string channel)
{
   int len = StringLen(channel);
   if (len == 0 || len > 32) return false;

   for (int i = 0; i < len; i++) {
      ushort c = StringGetCharacter(channel, i);
      bool ok = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_' || c == '-';
      if (!ok) return false;
   }
   return true;
}

string IdToString(ulong id)
{
   return StringFormat("%I64u", id);
}

// Buy, buy-limit and buy-stop
bool IsBuyType(int type)
{
   return (type == ORDER_TYPE_BUY || type == ORDER_TYPE_BUY_LIMIT || type == ORDER_TYPE_BUY_STOP);
}

string Trim(string value)
{
   StringTrimLeft(value);
   StringTrimRight(value);
   return value;
}

// Removes characters which would break the snapshot format
string CleanText(string value)
{
   StringReplace(value, "|", "/");
   StringReplace(value, "\r", " ");
   StringReplace(value, "\n", " ");
   return value;
}


/* *************************************************************************************
Settings lists
************************************************************************************* */

// Parses a list such as "EURUSD,GBPUSD" or "!EURUSD,GBPUSD". A leading ! means
// everything except the listed entries. Entries keep their case.
void ParseFilterList(string spec, string& entries[], bool& exclude)
{
   ArrayResize(entries, 0);
   spec = Trim(spec);
   exclude = (StringSubstr(spec, 0, 1) == "!");
   if (exclude) spec = StringSubstr(spec, 1);
   StringReplace(spec, ";", ",");

   string parts[];
   int ctParts = StringSplit(spec, ',', parts);
   for (int i = 0; i < ctParts; i++) {
      string entry = Trim(parts[i]);
      if (entry == "") continue;

      int sz = ArraySize(entries);
      ArrayResize(entries, sz + 1);
      entries[sz] = entry;
   }
}

// Exact, case-sensitive match against a list from ParseFilterList. An empty list matches everything.
bool PassesFilterList(string value, string& entries[], bool exclude)
{
   int sz = ArraySize(entries);
   if (sz == 0) return true;

   bool listed = false;
   for (int i = 0; i < sz && !listed; i++) {
      if (entries[i] == value) listed = true;
   }
   return exclude ? !listed : listed;
}

// Parses a list of NAME=value pairs, such as "XAUUSD=0.1,GER40=1". Names are stored
// in upper case. Returns false if the list is malformed.
bool ParseKeyValues(string spec, string& keys[], double& values[])
{
   ArrayResize(keys, 0);
   ArrayResize(values, 0);
   StringReplace(spec, ";", ",");

   string parts[];
   int ctParts = StringSplit(spec, ',', parts);
   for (int i = 0; i < ctParts; i++) {
      string entry = Trim(parts[i]);
      if (entry == "") continue;

      string kv[];
      if (StringSplit(entry, '=', kv) != 2) return false;
      string key = Trim(kv[0]);
      string value = Trim(kv[1]);
      if (key == "" || value == "") return false;
      StringToUpper(key);

      int sz = ArraySize(keys);
      ArrayResize(keys, sz + 1);
      ArrayResize(values, sz + 1);
      keys[sz] = key;
      values[sz] = StringToDouble(value);
   }
   return true;
}

double LookupValue(string key, string& keys[], double& values[], double fallback)
{
   StringToUpper(key);
   int sz = ArraySize(keys);
   for (int i = 0; i < sz; i++) {
      if (keys[i] == key) return values[i];
   }
   return fallback;
}

// Pip size: from the custom list, else 10 points on 3- and 5-digit prices, else 1 point
double PipSize(string symbol, string& customSymbols[], double& customSizes[])
{
   double custom = LookupValue(symbol, customSymbols, customSizes, 0);
   if (custom > 0) return custom;

   int digits = (int)SymbolInfoInteger(symbol, SYMBOL_DIGITS);
   double point = SymbolInfoDouble(symbol, SYMBOL_POINT);
   return (digits == 3 || digits == 5) ? point * 10 : point;
}


/* *************************************************************************************
Prices and costs
************************************************************************************* */

// Current spread, as a price distance
double GetSpread(string symbol)
{
   double ask = SymbolInfoDouble(symbol, SYMBOL_ASK);
   double bid = SymbolInfoDouble(symbol, SYMBOL_BID);
   if (ask > 0 && bid > 0 && ask > bid) return ask - bid;

   return SymbolInfoInteger(symbol, SYMBOL_SPREAD) * SymbolInfoDouble(symbol, SYMBOL_POINT);
}

// Cached round-turn commission per lot, by symbol
string   glCommissionSymbols[];
double   glCommissionPerLot[];
datetime glCommissionTimes[];

// Round-turn commission per lot, in account currency, taken from the most recent
// fully-closed position on the symbol in the last 90 days. Falls back to
// defaultCommission. Cached for an hour.
double GetCommissionPerLot(string symbol, double defaultCommission)
{
   int szCache = ArraySize(glCommissionSymbols);
   int idx = -1;
   for (int i = 0; i < szCache; i++) {
      if (glCommissionSymbols[i] == symbol) {idx = i; break;}
   }
   if (idx >= 0 && TimeCurrent() - glCommissionTimes[idx] < 3600) return glCommissionPerLot[idx];

   double commission = defaultCommission;
   if (HistorySelect(TimeCurrent() - 90 * 86400, TimeCurrent() + 86400)) {
      int ctDeals = HistoryDealsTotal();
      bool found = false;
      for (int i = ctDeals - 1; i >= 0 && !found; i--) {
         ulong deal = HistoryDealGetTicket(i);
         if (HistoryDealGetString(deal, DEAL_SYMBOL) != symbol) continue;
         if (HistoryDealGetInteger(deal, DEAL_ENTRY) != DEAL_ENTRY_OUT) continue;

         // Total up the costs and volume of every deal in this position
         long positionId = HistoryDealGetInteger(deal, DEAL_POSITION_ID);
         double costs = 0, lotsIn = 0, lotsOut = 0;
         for (int j = 0; j < ctDeals; j++) {
            ulong d = HistoryDealGetTicket(j);
            if (HistoryDealGetInteger(d, DEAL_POSITION_ID) != positionId) continue;

            costs += HistoryDealGetDouble(d, DEAL_COMMISSION) + HistoryDealGetDouble(d, DEAL_FEE);
            long entry = HistoryDealGetInteger(d, DEAL_ENTRY);
            if (entry == DEAL_ENTRY_IN) {
               lotsIn += HistoryDealGetDouble(d, DEAL_VOLUME);
            } else if (entry == DEAL_ENTRY_OUT || entry == DEAL_ENTRY_OUT_BY) {
               lotsOut += HistoryDealGetDouble(d, DEAL_VOLUME);
            }
         }

         // Only use a position which opened inside the history window and is fully closed
         if (lotsIn > 0 && MathAbs(lotsIn - lotsOut) < 0.000001) {
            commission = MathAbs(costs) / lotsIn;
            found = true;
         }
      }
   }

   if (idx < 0) {
      idx = szCache;
      ArrayResize(glCommissionSymbols, szCache + 1);
      ArrayResize(glCommissionPerLot, szCache + 1);
      ArrayResize(glCommissionTimes, szCache + 1);
      glCommissionSymbols[idx] = symbol;
   }
   glCommissionPerLot[idx] = commission;
   glCommissionTimes[idx] = TimeCurrent();
   return commission;
}

// Round-turn commission per lot, converted into a price distance on the symbol.
// Being a price distance, it can be compared between accounts in different currencies.
double GetCommissionDistance(string symbol, double defaultCommission)
{
   double commission = GetCommissionPerLot(symbol, defaultCommission);
   double tickSize = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_SIZE);
   double tickValue = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_VALUE_LOSS);
   if (tickValue <= 0) tickValue = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_VALUE);
   if (commission <= 0 || tickSize <= 0 || tickValue <= 0) return 0;

   return commission / tickValue * tickSize;
}


/* *************************************************************************************
On-chart panel
************************************************************************************* */

#define TR_PANEL_LINE_CHARS   60

// Draws a block of text lines on a coloured background in the top-left corner.
// Chart labels hold at most 63 characters, so longer lines are wrapped.
void DrawPanel(string prefix, string& text[], color background, color textColour)
{
   string lines[];
   int ctText = ArraySize(text);
   for (int i = 0; i < ctText; i++) {
      string remaining = text[i];
      do {
         string piece = remaining;
         if (StringLen(remaining) > TR_PANEL_LINE_CHARS) {
            int cut = TR_PANEL_LINE_CHARS;
            while (cut > 20 && StringGetCharacter(remaining, cut) != ' ') cut--;
            if (cut <= 20) cut = TR_PANEL_LINE_CHARS;
            piece = StringSubstr(remaining, 0, cut);
            remaining = "   " + Trim(StringSubstr(remaining, cut));
         } else {
            remaining = "";
         }
         int sz = ArraySize(lines);
         ArrayResize(lines, sz + 1);
         lines[sz] = piece;
      } while (remaining != "");
   }

   int ctLines = ArraySize(lines);
   int width = 300;
   for (int i = 0; i < ctLines; i++) width = MathMax(width, StringLen(lines[i]) * 7 + 24);

   string bg = prefix + "bg";
   if (ObjectFind(0, bg) < 0) {
      ObjectCreate(0, bg, OBJ_RECTANGLE_LABEL, 0, 0, 0);
      ObjectSetInteger(0, bg, OBJPROP_CORNER, CORNER_LEFT_UPPER);
      ObjectSetInteger(0, bg, OBJPROP_XDISTANCE, 5);
      ObjectSetInteger(0, bg, OBJPROP_YDISTANCE, 20);
      ObjectSetInteger(0, bg, OBJPROP_BORDER_TYPE, BORDER_FLAT);
      ObjectSetInteger(0, bg, OBJPROP_SELECTABLE, false);
      ObjectSetInteger(0, bg, OBJPROP_HIDDEN, true);
   }
   ObjectSetInteger(0, bg, OBJPROP_XSIZE, width);
   ObjectSetInteger(0, bg, OBJPROP_YSIZE, ctLines * 16 + 12);
   ObjectSetInteger(0, bg, OBJPROP_BGCOLOR, background);
   ObjectSetInteger(0, bg, OBJPROP_COLOR, background);

   for (int i = 0; i < ctLines; i++) {
      string name = prefix + "line" + IntegerToString(i);
      if (ObjectFind(0, name) < 0) {
         ObjectCreate(0, name, OBJ_LABEL, 0, 0, 0);
         ObjectSetInteger(0, name, OBJPROP_CORNER, CORNER_LEFT_UPPER);
         ObjectSetInteger(0, name, OBJPROP_XDISTANCE, 14);
         ObjectSetInteger(0, name, OBJPROP_YDISTANCE, 26 + i * 16);
         ObjectSetString(0, name, OBJPROP_FONT, "Consolas");
         ObjectSetInteger(0, name, OBJPROP_FONTSIZE, 9);
         ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
         ObjectSetInteger(0, name, OBJPROP_HIDDEN, true);
      }
      ObjectSetInteger(0, name, OBJPROP_COLOR, textColour);
      ObjectSetString(0, name, OBJPROP_TEXT, lines[i]);
   }

   // Remove lines left over from a longer panel
   for (int i = ctLines; ObjectFind(0, prefix + "line" + IntegerToString(i)) >= 0; i++) {
      ObjectDelete(0, prefix + "line" + IntegerToString(i));
   }
   ChartRedraw(0);
}

void RemovePanel(string prefix)
{
   ObjectsDeleteAll(0, prefix);
   ChartRedraw(0);
}

void AddLine(string& lines[], string line)
{
   int sz = ArraySize(lines);
   ArrayResize(lines, sz + 1);
   lines[sz] = line;
}
