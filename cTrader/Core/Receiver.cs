/* *************************************************************************************
TradeRelay Receiver for cTrader

A port of EAs/TradeRelay Receiver.mq5, which copies the trades published by a TradeRelay
Sender in an MT5 terminal on the same computer: opens, closes, partial closes, s/l and
t/p changes, and pending orders. The sections, names and comments follow the EA's, so
that the two can be read side by side; a change to one belongs in the other.

What differs from MT5, all behind IBroker:
- Copies are marked with the label TR<magic>|<sender id> instead of a magic number. The
  sender id in the label means a copy is still recognised after a pending order fills,
  which in cTrader gives the position a new id.
- The records the EA keeps in terminal global variables are kept in a file per account
  and magic number in Common\Files\TradeRelay\ctrader.
- "Broker time" for trading hours and the day's start is the time shown in cTrader.
- Email alerts go to AlertEmailAddress, as cTrader has no address of its own.

Needs a hedging account.
************************************************************************************* */

using System;
using System.Collections.Generic;
using System.IO;
using System.Text;
using static TradeRelay.Dash;
using static TradeRelay.Mql;
using static TradeRelay.Protocol;
using static TradeRelay.Text;

namespace TradeRelay
{
    public sealed class SenderSymbol
    {
        public string name = "";
        public string profitCurrency = "";
        public double spread;
        public double commissionDistance;
        public double contractSize;
    }

    public sealed class SenderItem
    {
        public ulong id;
        public string symbol = "";
        public int type;
        public double volume;
        public double initialVolume;
        public double price;
        public double sl;
        public double tp;
        public long signalAge;
        public long expirySeconds;
        public string comment = "";
    }

    public sealed class ReceiverCopy
    {
        public long ticket;
        public long positionId;
        public ulong senderId;
        public bool isPending;
        public bool isLinkedOrder;     // a limit/stop order standing in for a sender position (slippage or EntryOffsetPips)
        public int type;
        public string symbol = "";
        public double volume;
        public double price;
        public double sl;
        public double tp;
        public long openTime;
        public string comment = "";
        public double profit;          // floating profit + swap, for positions

        public ReceiverCopy Clone() => (ReceiverCopy)MemberwiseClone();
    }

    // Details for alert text
    public sealed class AlertInfo
    {
        public long ticket;
        public long positionId;
        public string symbol = "";
        public int type;
        public double lots;
        public long openTime;
        public double openPrice;
        public long closeTime;
        public double closePrice;
        public bool deleted;
        public double profit;
        public double swap;
        public double commission;
        public string comment = "";
        public double sl;
        public double tp;
    }

    public sealed partial class Receiver
    {
        private readonly IBroker B;
        private readonly IDashboard glDashboard;
        private readonly ReceiverSettings Inputs;    // the cBot's parameters
        public ReceiverSettings Cfg { get; private set; }   // the settings in force: the parameters, or the app's in their place

        private long glMagic = 0;

        // Latest snapshot from the sender
        private long glSnapSequence = 0;
        private long glSnapTime = 0;
        private bool glSnapReady = false;
        private long glSnapLogin = 0;
        private double glSnapBalance = 0;
        private double glSnapEquity = 0;
        private string glSnapCurrency = "";
        private bool glSnapAtMarket = false;
        private readonly List<SenderSymbol> glSnapSymbols = new List<SenderSymbol>();
        private readonly List<SenderItem> glSnapItems = new List<SenderItem>();

        // This account's copies, collected on each pass, and on the pass before
        private readonly List<ReceiverCopy> glCopies = new List<ReceiverCopy>();
        private readonly List<ReceiverCopy> glPrevCopies = new List<ReceiverCopy>();
        private bool glHavePrevCopies = false;

        // The sender account the receiver locked onto when it started
        private long glLockedLogin = 0;

        // Parsed settings
        private readonly List<string> glPermittedSymbols = new List<string>();
        private bool glPermittedExclude = false;
        private readonly List<long> glIgnoredTickets = new List<long>();
        private readonly List<string> glMapSender = new List<string>();
        private readonly List<string> glMapReceiver = new List<string>();
        private readonly Dictionary<string, double> glPipSizes = new Dictionary<string, double>();
        private readonly Dictionary<string, double> glLotMultipliers = new Dictionary<string, double>();

        // Trading times: list 0 = IncludeTradingTimes, 1-7 = Sunday-Saturday
        private readonly List<int> glTimeList = new List<int>();
        private readonly List<int> glTimeStart = new List<int>();
        private readonly List<int> glTimeEnd = new List<int>();
        private readonly bool[] glTimeListUsed = new bool[8];

        private readonly Dictionary<string, string> glResolved = new Dictionary<string, string>();

        // Throttling of trade requests, keyed by action + ticket/id
        private readonly Dictionary<string, ulong> glRetryNext = new Dictionary<string, ulong>();
        private readonly Dictionary<string, int> glRetryCount = new Dictionary<string, int>();

        private bool glHalted = false;
        private string glHaltReason = "";
        private ulong glLastProtectionCheck = 0;
        private bool glHeartbeatAlerted = false;
        private long glStartTime = 0;

        private readonly HashSet<string> glLogged = new HashSet<string>();
        private long glLastCleanup = 0;
        private long glLastLogReset = 0;
        private string glLastAction = "";

        // Dashboard
        private ulong glLastPanel = 0;
        private string glStatus = "Starting";
        private string glStatusBadge = "Starting";
        private int glStatusLevel = DASH_NEUTRAL;
        private double glClosedToday = 0;
        private ulong glClosedTodayTime = 0;
        private readonly List<string> glSettingLabels = new List<string>();
        private readonly List<string> glSettingValues = new List<string>();
        private int glTimerMs = 0;

        public Receiver(IBroker broker, IDashboard dashboard, ReceiverSettings inputs)
        {
            B = broker;
            glDashboard = dashboard;
            Inputs = inputs;
            Cfg = inputs.Clone();
        }

        // What the dashboard and the app show
        public string Status => glStatus;
        public string StatusBadge => glStatusBadge;
        public bool Halted => glHalted;
        public long Magic => glMagic;
        public string LastAction => glLastAction;
        public IReadOnlyList<ReceiverCopy> Copies => glCopies;

        // False if the parameters can't be used, and the cBot should stop
        public bool OnInit()
        {
            ResetSettings();
            if (!IsValidChannel(Cfg.Channel)) {
                B.Alert("TradeRelay Receiver: the channel name can only contain letters, digits, - and _ (up to 32 characters)");
                return false;
            }
            if (!ParseSettings()) return false;

            glMagic = (Cfg.MagicNumber > 0) ? Cfg.MagicNumber : AutoMagic(Cfg.Channel);

            glStartTime = B.TimeLocal;
            glLastCleanup = B.TimeLocal;
            glLastLogReset = B.TimeLocal;
            glTimerMs = Math.Max(50, Cfg.PollIntervalMs);
            B.SetTimer(glTimerMs);

            BuildSettingsSummary();
            StartDashboard();
            SetStatus("Starting", "Starting", DASH_NEUTRAL);

            // The app's settings, if it has any for this account, replace the inputs
            Directory.CreateDirectory(Path.Combine(B.CommonFolder, TR_FOLDER, "app"));
            ResetAppLink(Inputs.UseAppSettings);
            CheckAppSettings();
            WriteAppStatus();
            FlushRecords();
            return true;
        }

        public void OnDeinit()
        {
            WriteAppStatus(false);
            FlushRecords();
            glDashboard.Destroy();
        }

        // Clicking the dashboard collapses or expands it; the cBot redraws it
        public void OnDashboardClick()
        {
            ShowPanel(true);
        }

        public void OnTimer()
        {
            CheckAppSettings();
            if (glIdleReason == "") {
                Receive();
            } else {
                CollectCopies();
                SetStatus(glIdleReason, "Idle", DASH_NEUTRAL);
            }
            WriteAppStatus();
            FlushRecords();
        }

        private void Receive()
        {
            CollectCopies();
            DetectClosedCopies();

            bool haveSnapshot = ReadSnapshot();
            CheckHeartbeatAlert(haveSnapshot);

            string reason = "";
            if (!CanTrade(ref reason)) {
                SetStatus("Paused: " + reason, "Paused", DASH_WARNING);
                return;
            }

            // Account protection and trailing stops work whether or not the sender is running
            CheckAccountProtection();
            if (glHalted) {
                CloseAllCopies();
                SetStatus("Stopped and closed its trades: " + glHaltReason + ". Restart the cBot to start again.", "Stopped", DASH_ERROR);
                return;
            }
            ApplyTrailingStops();

            // Never close anything on the strength of an old or incomplete snapshot
            if (!haveSnapshot) {
                SetStatus("Waiting for a sender on channel \"" + Cfg.Channel + "\"", "Waiting", DASH_WARNING);
                return;
            }
            long age = B.TimeGMT - glSnapTime;
            if (age > Cfg.MaxHeartbeatAgeSeconds) {
                SetStatus($"Paused: the sender hasn't updated for {age} seconds", "Paused", DASH_WARNING);
                return;
            }
            if (!glSnapReady) {
                SetStatus("Paused: the sender is disconnected, starting up or stopped", "Paused", DASH_WARNING);
                return;
            }

            if (glLockedLogin == 0) glLockedLogin = glSnapLogin;
            if (glSnapLogin != glLockedLogin) {
                string msg = $"Paused: the sender switched from account #{glLockedLogin} to #{glSnapLogin}. Restart the cBot to accept the new account.";
                if (LogOnce("login" + IntegerToString(glSnapLogin), msg)) B.Alert("TradeRelay Receiver: " + msg);
                SetStatus(msg, "Paused", DASH_ERROR);
                return;
            }

            Synchronise();
            SetStatus($"Copying trades from #{glSnapLogin}", "Copying", DASH_OK);
        }


        /* *************************************************************************************
        Settings
        ************************************************************************************* */

        // Puts every setting back to the cBot's parameters
        private void ResetSettings()
        {
            Cfg = Inputs.Clone();
        }

        private bool ParseSettings()
        {
            ParseFilterList(Cfg.PermittedSymbols, glPermittedSymbols, out glPermittedExclude);

            glIgnoredTickets.Clear();
            var tickets = new List<string>();
            ParseFilterList(Cfg.IgnoreExitSignalsForTicketIds, tickets, out bool unused);
            foreach (string ticket in tickets) glIgnoredTickets.Add(StringToInteger(ticket));

            if (!ParseKeyValues(Cfg.CustomPipSizes, glPipSizes)) {
                B.Alert("TradeRelay Receiver: CustomPipSizes should look like XAUUSD=0.1,GER40=1");
                return false;
            }
            if (!ParseKeyValues(Cfg.CustomLotMultipliers, glLotMultipliers)) {
                B.Alert("TradeRelay Receiver: CustomLotMultipliers should look like GER40.cash=0.1");
                return false;
            }
            if (!ParseSymbolMap(Cfg.CustomSymbolMappings)) {
                B.Alert("TradeRelay Receiver: CustomSymbolMappings should look like EURUSDC=EURUSD,US30C=US30.cash");
                return false;
            }

            glTimeList.Clear();
            glTimeStart.Clear();
            glTimeEnd.Clear();
            string[] times = {
                Cfg.IncludeTradingTimes, Cfg.Sunday_TradingTimes, Cfg.Monday_TradingTimes, Cfg.Tuesday_TradingTimes,
                Cfg.Wednesday_TradingTimes, Cfg.Thursday_TradingTimes, Cfg.Friday_TradingTimes, Cfg.Saturday_TradingTimes,
            };
            for (int i = 0; i < 8; i++) {
                if (!ParseTradingTimes(times[i], i)) {
                    B.Alert("TradeRelay Receiver: trading times should look like 7:15-11,14,22-2 (\"" + times[i] + "\")");
                    return false;
                }
            }

            if (Cfg.PreventPartialExits && Cfg.IgnorePartialExits) B.Print("PreventPartialExits is on, so IgnorePartialExits has no effect");
            return true;
        }

        private void StartDashboard()
        {
            glDashboard.Destroy();
            glDashboard.Init("TradeRelay Receiver", "v" + TR_VERSION, Cfg.DashboardCorner, Cfg.DashboardScale,
                             Cfg.BackgroundColour, Cfg.LabelColour, Cfg.AccentColour);
        }

        // Takes up new settings from the TradeRelay app, in place of the inputs
        private void CheckAppSettings()
        {
            if (!Inputs.UseAppSettings) {
                NoteAppAccount();
                return;
            }

            string text = "";
            if (!AppSettingsChanged("receiver", ref text)) return;

            string oldChannel = Cfg.Channel;
            long oldMagic = glMagic;

            ResetSettings();
            glAppError = "";
            glIdleReason = "";
            if (text != "" && !ApplyAppSettings(text)) {
                glIdleReason = "The app's settings can't be used: " + glAppError;
            } else if (Cfg.Channel == "") {
                glIdleReason = "Not connected to a sender in the TradeRelay app";
            } else if (!IsValidChannel(Cfg.Channel)) {
                glIdleReason = "The channel name can only contain letters, digits, - and _ (up to 32 characters)";
            } else if (!ParseSettings()) {
                glIdleReason = "The app's settings can't be used: see the cBot's log";
            }

            // Idle keeps the old magic number, so that the old copies still show in the app
            if (glIdleReason == "") glMagic = (Cfg.MagicNumber > 0) ? Cfg.MagicNumber : AutoMagic(Cfg.Channel);

            // A different channel means a different sender: forget what the old one was doing
            if (Cfg.Channel != oldChannel) {
                glSnapTime = 0;
                glSnapReady = false;
                glSnapSymbols.Clear();
                glSnapItems.Clear();
                glStartTime = B.TimeLocal;
                glHeartbeatAlerted = false;
            }

            // The old copies keep the old magic number, so they stay open and this receiver leaves
            // them alone. With a fixed MagicNumber they look like copies of the new sender's trades
            // and would be closed, so the check on the sender's account stays on and pauses instead.
            if (glMagic != oldMagic) {
                glLockedLogin = 0;
                glHavePrevCopies = false;
            }

            glResolved.Clear();

            int timerMs = Math.Max(50, Cfg.PollIntervalMs);
            if (timerMs != glTimerMs) {
                B.SetTimer(timerMs);
                glTimerMs = timerMs;
            }

            BuildSettingsSummary();
            StartDashboard();
            glLastPanel = 0;
            B.Print(text == "" ? "Using the settings from the parameters" : "Using settings from the TradeRelay app, revision " + IntegerToString(glAppRevision));
        }

        // Tells the app what this receiver is doing, once a second
        private void WriteAppStatus(bool running = true)
        {
            if (glAppKey == "") return;
            WriteAppSettingsInForce("receiver", Cfg.Text());
            if (running && B.TickCount - glAppStatusTime < 1000) return;
            glAppStatusTime = B.TickCount;

            double open = 0;
            foreach (ReceiverCopy copy in glCopies) open += copy.profit;

            var text = new StringBuilder(AppStatusCommon("receiver", running, Inputs.UseAppSettings, glStatus, glStatusBadge, glStatusLevel));
            text.Append(StatusLine("channel", Cfg.Channel));
            text.Append(StatusLine("magic", IntegerToString(glMagic)));
            text.Append(StatusLine("senderLogin", IntegerToString(glSnapLogin)));
            text.Append(StatusLine("senderTime", IntegerToString(glSnapTime)));
            text.Append(StatusLine("senderItems", IntegerToString(glSnapItems.Count)));
            text.Append(StatusLine("copies", IntegerToString(glCopies.Count)));
            text.Append(StatusLine("openPnl", DoubleToString(open, 2)));
            text.Append(StatusLine("closedToday", DoubleToString(ClosedProfitToday(), 2)));
            text.Append(StatusLine("halted", glHalted ? "1" : "0"));
            text.Append(StatusLine("lastAction", glLastAction));
            foreach (ReceiverCopy copy in glCopies) {
                text.Append("copy=").Append(IntegerToString(copy.ticket)).Append('|').Append(IdToString(copy.senderId)).Append('|').Append(CleanText(copy.symbol)).Append('|')
                    .Append(IntegerToString(copy.type)).Append('|').Append(DoubleToString(copy.volume, 2)).Append('|').Append(DoubleToString(copy.price, 8)).Append('|')
                    .Append(DoubleToString(copy.sl, 8)).Append('|').Append(DoubleToString(copy.tp, 8)).Append('|').Append(DoubleToString(copy.profit, 2)).Append('\n');
            }
            text.Append("END\n");
            WriteCommonText(AppFile(glAppKey, "receiver", "status"), text.ToString());
        }

        // A stable magic number from the channel name, so each channel gets its own. The same
        // number as the MT5 receiver gives the channel.
        public static long AutoMagic(string channel)
        {
            ulong hash = 5381;
            foreach (char c in channel) hash = ((hash << 5) + hash + c) & 0xFFFFFFFF;
            return 100000000 + (long)(hash % 900000000);
        }

        private double Pip(string symbol)
        {
            return PipSize(symbol);
        }

        // Pip size: from the custom list, else 10 points on 3- and 5-digit prices, else 1 point
        private double PipSize(string symbol)
        {
            double custom = LookupValue(symbol, glPipSizes, 0);
            if (custom > 0) return custom;

            SymbolInfo info = Sym(symbol);
            return (info.Digits == 3 || info.Digits == 5) ? info.Point * 10 : info.Point;
        }

        private bool IsIgnoredTicket(long ticket)
        {
            return glIgnoredTickets.Contains(ticket);
        }

        // "14" is 14:00-14:59, "2:45" is 02:45:00-02:45:59, "7:15-11" is 07:15-11:59
        private static bool ParseTimePoint(string token, bool isEnd, out int seconds)
        {
            seconds = 0;
            string[] hm = Trim(token).Split(':');
            if (hm.Length < 1 || hm.Length > 2 || Trim(hm[0]) == "") return false;

            int hours = (int)StringToInteger(hm[0]);
            if (hours < 0 || hours > 24) return false;
            if (hm.Length == 1) {
                seconds = hours * 3600 + (isEnd ? 3599 : 0);
            } else {
                int minutes = (int)StringToInteger(hm[1]);
                if (minutes < 0 || minutes > 59) return false;
                seconds = hours * 3600 + minutes * 60 + (isEnd ? 59 : 0);
            }
            seconds = Math.Min(seconds, 86399);
            return true;
        }

        private bool ParseTradingTimes(string spec, int list)
        {
            spec = Trim(spec);
            glTimeListUsed[list] = (spec != "");
            spec = spec.Replace(";", ",");

            foreach (string part in spec.Split(',')) {
                string entry = Trim(part);
                if (entry == "") continue;

                string[] range = entry.Split('-');
                if (range.Length < 1 || range.Length > 2) return false;

                if (!ParseTimePoint(range[0], false, out int start) || !ParseTimePoint(range[range.Length - 1], true, out int end)) return false;
                glTimeList.Add(list);
                glTimeStart.Add(start);
                glTimeEnd.Add(end);
            }
            return true;
        }

        private bool InTradingTimes(int list, int secondOfDay)
        {
            if (!glTimeListUsed[list]) return true;

            for (int i = 0; i < glTimeList.Count; i++) {
                if (glTimeList[i] != list) continue;
                bool inside = (glTimeStart[i] <= glTimeEnd[i])
                              ? (secondOfDay >= glTimeStart[i] && secondOfDay <= glTimeEnd[i])
                              : (secondOfDay >= glTimeStart[i] || secondOfDay <= glTimeEnd[i]);   // e.g. 22-2, across midnight
                if (inside) return true;
            }
            return false;
        }

        private bool IsTradingTime()
        {
            DateTime now = DateTimeOffset.FromUnixTimeSeconds(B.TimeBroker).UtcDateTime;
            int secondOfDay = now.Hour * 3600 + now.Minute * 60 + now.Second;
            return InTradingTimes(0, secondOfDay) && InTradingTimes(1 + (int)now.DayOfWeek, secondOfDay);
        }
    }
}
