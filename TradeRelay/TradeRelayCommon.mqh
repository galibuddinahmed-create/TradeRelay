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

#define TR_VERSION            "2.20"     // must match #property version in both EAs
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
Text formatting
************************************************************************************* */

// " · ", as a separator in dashboard values
string Sep()
{
   return " " + ShortToString(0x00B7) + " ";
}

string Joined(string text, string addition)
{
   if (addition == "") return text;
   return (text == "") ? addition : text + Sep() + addition;
}

// A number without trailing zeros: 0.5, 2, 1.25
string Num(double value, int maxDigits = 2)
{
   string text = DoubleToString(value, maxDigits);
   if (StringFind(text, ".") >= 0) {
      while (StringGetCharacter(text, StringLen(text) - 1) == '0') text = StringSubstr(text, 0, StringLen(text) - 1);
      if (StringGetCharacter(text, StringLen(text) - 1) == '.') text = StringSubstr(text, 0, StringLen(text) - 1);
   }
   return text;
}

// 12,345.67
string Money(double value, int digits = 2)
{
   string text = DoubleToString(MathAbs(value), digits);
   int dot = StringFind(text, ".");
   string whole = (dot >= 0) ? StringSubstr(text, 0, dot) : text;
   string fraction = (dot >= 0) ? StringSubstr(text, dot) : "";

   string grouped = "";
   int len = StringLen(whole);
   for (int i = 0; i < len; i++) {
      if (i > 0 && (len - i) % 3 == 0) grouped += ",";
      grouped += StringSubstr(whole, i, 1);
   }
   return (value < 0 ? "-" : "") + grouped + fraction;
}

// +12.50 / -3.20
string SignedMoney(double value)
{
   return (value > 0 ? "+" : "") + Money(value);
}

string Capitalised(string text)
{
   if (text == "") return text;
   string first = StringSubstr(text, 0, 1);
   StringToUpper(first);
   return first + StringSubstr(text, 1);
}

string TimeAgo(long seconds)
{
   if (seconds < 0) seconds = 0;
   if (seconds < 120) return IntegerToString(seconds) + "s ago";
   if (seconds < 7200) return IntegerToString(seconds / 60) + " min ago";
   return IntegerToString(seconds / 3600) + " h ago";
}


/* *************************************************************************************
Dashboard: a panel drawn on the chart as a single bitmap
************************************************************************************* */

#include <Canvas\Canvas.mqh>

enum ENUM_DASHBOARD_CORNER {
   DASHBOARD_TOP_LEFT,           // Top left
   DASHBOARD_TOP_RIGHT,          // Top right
   DASHBOARD_BOTTOM_LEFT,        // Bottom left
   DASHBOARD_BOTTOM_RIGHT        // Bottom right
};

// Status levels, which set the colour of the status badge
#define DASH_OK        0
#define DASH_WARNING   1
#define DASH_ERROR     2
#define DASH_NEUTRAL   3

#define DASH_SECTION   0
#define DASH_ROW       1
#define DASH_TEXT      2

#define DASH_GREEN     C'46,204,113'
#define DASH_RED       C'235,87,87'

color DashLevelColour(int level)
{
   switch (level) {
      case DASH_OK:      return DASH_GREEN;
      case DASH_WARNING: return C'243,180,40';
      case DASH_ERROR:   return DASH_RED;
   }
   return C'150,160,172';
}

// Blends two colours: weight 0 = a, 1 = b
color MixColour(color a, color b, double weight)
{
   int ar = (int)(a & 0xFF), ag = (int)((a >> 8) & 0xFF), ab = (int)((a >> 16) & 0xFF);
   int br = (int)(b & 0xFF), bg = (int)((b >> 8) & 0xFF), bb = (int)((b >> 16) & 0xFF);
   int r = (int)MathRound(ar + (br - ar) * weight);
   int g = (int)MathRound(ag + (bg - ag) * weight);
   int bl = (int)MathRound(ab + (bb - ab) * weight);
   return (color)(r | (g << 8) | (bl << 16));
}

// Green for positive, red for negative, else the normal text colour
color PnlColour(double value)
{
   if (value > 0.005) return DASH_GREEN;
   if (value < -0.005) return DASH_RED;
   return clrNONE;
}

class CDashboard
{
private:
   CCanvas  m_canvas;
   string   m_name;
   string   m_title;
   string   m_version;
   bool     m_created;
   bool     m_collapsed;
   double   m_scale;
   int      m_corner;
   int      m_width;
   int      m_height;
   color    m_background;
   color    m_text;
   color    m_accent;

   // Content for the next Render
   string   m_subtitle;
   string   m_status;
   int      m_level;
   int      m_kinds[];
   string   m_labels[];
   string   m_values[];
   color    m_colours[];

   int      Px(double value)  { return (int)MathRound(value * m_scale); }
   uint     Argb(color value) { return ColorToARGB(value, 255); }

   void     Font(int size, bool bold)
   {
      m_canvas.FontSet(bold ? "Segoe UI Semibold" : "Segoe UI", Px(size));
   }

   void     Add(int kind, string label, string value, color colour)
   {
      int sz = ArraySize(m_kinds);
      ArrayResize(m_kinds, sz + 1);
      ArrayResize(m_labels, sz + 1);
      ArrayResize(m_values, sz + 1);
      ArrayResize(m_colours, sz + 1);
      m_kinds[sz] = kind;
      m_labels[sz] = label;
      m_values[sz] = value;
      m_colours[sz] = colour;
   }

   void     FillRound(int x1, int y1, int x2, int y2, int r, color colour)
   {
      uint argb = Argb(colour);
      r = MathMin(r, MathMin((x2 - x1) / 2, (y2 - y1) / 2));
      m_canvas.FillRectangle(x1 + r, y1, x2 - r, y2, argb);
      m_canvas.FillRectangle(x1, y1 + r, x2, y2 - r, argb);
      m_canvas.FillCircle(x1 + r, y1 + r, r, argb);
      m_canvas.FillCircle(x2 - r, y1 + r, r, argb);
      m_canvas.FillCircle(x1 + r, y2 - r, r, argb);
      m_canvas.FillCircle(x2 - r, y2 - r, r, argb);
   }

   // Shortens text with an ellipsis to fit the width, in the current font
   string   Fit(string text, int maxWidth)
   {
      if (m_canvas.TextWidth(text) <= maxWidth) return text;
      string ellipsis = ShortToString(0x2026);
      while (StringLen(text) > 0 && m_canvas.TextWidth(text + ellipsis) > maxWidth) text = StringSubstr(text, 0, StringLen(text) - 1);
      return text + ellipsis;
   }

   // Word-wraps text to the width, in the current font, ending with an ellipsis if it doesn't fit in maxLines
   int      Wrap(string text, int maxWidth, int maxLines, string& lines[])
   {
      ArrayResize(lines, 0);
      string words[];
      int ctWords = StringSplit(text, ' ', words);
      string current = "";
      int i = 0;
      for (; i < ctWords; i++) {
         if (words[i] == "") continue;
         string candidate = (current == "") ? words[i] : current + " " + words[i];
         if (current == "" || m_canvas.TextWidth(candidate) <= maxWidth) {
            current = candidate;
            continue;
         }
         if (ArraySize(lines) == maxLines - 1) break;
         int sz = ArraySize(lines);
         ArrayResize(lines, sz + 1);
         lines[sz] = current;
         current = words[i];
      }

      // Whatever is left goes on the last line, shortened if need be
      for (; i < ctWords; i++) {
         if (words[i] != "") current += " " + words[i];
      }
      if (current != "") {
         int sz = ArraySize(lines);
         ArrayResize(lines, sz + 1);
         lines[sz] = current;
      }
      for (int j = 0; j < ArraySize(lines); j++) lines[j] = Fit(lines[j], maxWidth);
      return ArraySize(lines);
   }

   // Works out the height, and draws the panel if draw is true
   int      Layout(bool draw)
   {
      int w = m_width;
      int pad = Px(14);
      int headerHeight = Px(58);
      color header = MixColour(m_background, m_text, 0.07);
      color muted = MixColour(m_text, m_background, 0.42);
      color rule = MixColour(m_background, m_text, 0.14);

      if (draw) {
         m_canvas.Erase(0);
         FillRound(0, 0, w - 1, m_height - 1, Px(9), m_background);
         FillRound(0, 0, w - 1, headerHeight - 1, Px(9), header);
         if (!m_collapsed) {
            m_canvas.FillRectangle(0, headerHeight - Px(10), w - 1, headerHeight - 1, Argb(header));
            m_canvas.LineHorizontal(0, w - 1, headerHeight - 1, Argb(rule));
         }
         m_canvas.FillRectangle(0, Px(13), Px(3), headerHeight - Px(14), Argb(m_accent));

         // Status badge on the right
         color statusColour = DashLevelColour(m_level);
         string status = m_status;
         StringToUpper(status);
         Font(11, true);
         int badgeHeight = Px(22);
         int badgeRight = w - pad;
         int badgeLeft = badgeRight - m_canvas.TextWidth(status) - Px(30);
         int badgeTop = Px(11);
         FillRound(badgeLeft, badgeTop, badgeRight, badgeTop + badgeHeight, badgeHeight / 2, MixColour(header, statusColour, 0.20));
         m_canvas.FillCircle(badgeLeft + Px(12), badgeTop + badgeHeight / 2, Px(4), Argb(statusColour));
         m_canvas.TextOut(badgeLeft + Px(21), badgeTop + badgeHeight / 2, status, Argb(statusColour), TA_LEFT | TA_VCENTER);

         // Title, version and subtitle
         int titleWidth = badgeLeft - pad - Px(8);
         Font(17, true);
         string title = Fit(m_title, titleWidth);
         m_canvas.TextOut(pad, Px(9), title, Argb(m_text));
         int titleEnd = pad + m_canvas.TextWidth(title);
         Font(11, false);
         if (m_version != "" && titleEnd + Px(6) + m_canvas.TextWidth(m_version) <= pad + titleWidth) {
            m_canvas.TextOut(titleEnd + Px(6), Px(15), m_version, Argb(muted));
         }
         Font(12, false);
         m_canvas.TextOut(pad, Px(34), Fit(m_subtitle, w - 2 * pad), Argb(muted));
      }
      if (m_collapsed) return headerHeight;

      int y = headerHeight + Px(2);
      int labelWidth = Px(108);
      int valueWidth = w - pad - (pad + labelWidth);
      int ctItems = ArraySize(m_kinds);
      for (int i = 0; i < ctItems; i++) {
         color colour = (m_colours[i] == clrNONE) ? m_text : m_colours[i];

         if (m_kinds[i] == DASH_SECTION) {
            y += Px(10);
            Font(10, true);
            string caption = m_labels[i];
            StringToUpper(caption);
            int captionHeight = m_canvas.TextHeight(caption);
            if (draw) {
               m_canvas.TextOut(pad, y, caption, Argb(MixColour(m_accent, m_text, 0.25)));
               m_canvas.LineHorizontal(pad + m_canvas.TextWidth(caption) + Px(8), w - pad, y + captionHeight / 2, Argb(rule));
            }
            y += captionHeight + Px(5);

         } else if (m_kinds[i] == DASH_ROW) {
            Font(13, false);
            int lineHeight = m_canvas.TextHeight("Ag") + Px(2);
            string lines[];
            int ctLines = Wrap(m_values[i], valueWidth, 2, lines);
            if (draw) {
               m_canvas.TextOut(pad, y, Fit(m_labels[i], labelWidth - Px(6)), Argb(muted));
               for (int j = 0; j < ctLines; j++) m_canvas.TextOut(pad + labelWidth, y + j * lineHeight, lines[j], Argb(colour));
            }
            y += MathMax(1, ctLines) * lineHeight + Px(3);

         } else {
            Font(12, false);
            int lineHeight = m_canvas.TextHeight("Ag") + Px(2);
            string lines[];
            int ctLines = Wrap(m_values[i], w - 2 * pad, 3, lines);
            if (draw) {
               for (int j = 0; j < ctLines; j++) {
                  m_canvas.TextOut(pad, y + j * lineHeight, lines[j], Argb(m_colours[i] == clrNONE ? muted : colour));
               }
            }
            y += ctLines * lineHeight + Px(3);
         }
      }
      return y + Px(10);
   }

public:
            CDashboard() : m_created(false), m_collapsed(false), m_scale(1.0), m_width(380), m_height(0) {}

   void     Init(string name, string title, string version, int corner, int scalePercent, color background, color text, color accent)
   {
      m_name = name;
      m_title = title;
      m_version = version;
      m_corner = corner;
      m_scale = MathMax(50, MathMin(300, scalePercent)) / 100.0;
      m_width = Px(384);
      m_background = background;
      m_text = text;
      m_accent = accent;
   }

   // Starts the content for the next Render
   void     Begin(string subtitle, string status, int level)
   {
      m_subtitle = subtitle;
      m_status = status;
      m_level = level;
      ArrayResize(m_kinds, 0);
      ArrayResize(m_labels, 0);
      ArrayResize(m_values, 0);
      ArrayResize(m_colours, 0);
   }

   void     Section(string title)                                   { Add(DASH_SECTION, title, "", clrNONE); }
   void     Row(string label, string value, color colour = clrNONE) { Add(DASH_ROW, label, value, colour); }
   void     Text(string text, color colour = clrNONE)               { Add(DASH_TEXT, "", text, colour); }

   bool     IsPanel(string objectName) { return m_created && objectName == m_name; }
   void     ToggleCollapsed()          { m_collapsed = !m_collapsed; }

   void     Render()
   {
      // Recreate the panel if it was deleted from the chart
      if (m_created && ObjectFind(0, m_name) < 0) {
         m_canvas.Destroy();
         m_created = false;
      }

      int height = Layout(false);
      if (!m_created) {
         if (!m_canvas.CreateBitmapLabel(0, 0, m_name, Px(10), Px(24), m_width, height, COLOR_FORMAT_ARGB_NORMALIZE)) return;
         m_created = true;
         m_height = height;

         ENUM_BASE_CORNER corner = CORNER_LEFT_UPPER;
         ENUM_ANCHOR_POINT anchor = ANCHOR_LEFT_UPPER;
         if (m_corner == DASHBOARD_TOP_RIGHT)    {corner = CORNER_RIGHT_UPPER; anchor = ANCHOR_RIGHT_UPPER;}
         if (m_corner == DASHBOARD_BOTTOM_LEFT)  {corner = CORNER_LEFT_LOWER;  anchor = ANCHOR_LEFT_LOWER;}
         if (m_corner == DASHBOARD_BOTTOM_RIGHT) {corner = CORNER_RIGHT_LOWER; anchor = ANCHOR_RIGHT_LOWER;}
         ObjectSetInteger(0, m_name, OBJPROP_CORNER, corner);
         ObjectSetInteger(0, m_name, OBJPROP_ANCHOR, anchor);
         ObjectSetInteger(0, m_name, OBJPROP_YDISTANCE, (m_corner == DASHBOARD_TOP_LEFT || m_corner == DASHBOARD_TOP_RIGHT) ? Px(24) : Px(10));
         ObjectSetInteger(0, m_name, OBJPROP_SELECTABLE, false);
         ObjectSetInteger(0, m_name, OBJPROP_HIDDEN, true);
         ObjectSetInteger(0, m_name, OBJPROP_BACK, false);
         ObjectSetInteger(0, m_name, OBJPROP_ZORDER, 100);
      } else if (height != m_height) {
         m_canvas.Resize(m_width, height);
         m_height = height;
      }

      Layout(true);
      m_canvas.Update(true);
   }

   void     Destroy()
   {
      if (m_created) m_canvas.Destroy();
      m_created = false;
      ChartRedraw(0);
   }
};
