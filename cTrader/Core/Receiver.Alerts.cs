using System;
using System.Collections.Generic;
using System.Linq;
using static TradeRelay.Dash;
using static TradeRelay.Mql;
using static TradeRelay.Protocol;
using static TradeRelay.Text;

namespace TradeRelay
{
    public sealed partial class Receiver
    {
        /* *************************************************************************************
        Alerts
        ************************************************************************************* */

        private static AlertInfo FillAlertInfo(ReceiverCopy copy)
        {
            return new AlertInfo {
                ticket = copy.ticket,
                positionId = copy.positionId,
                symbol = copy.symbol,
                type = copy.type,
                lots = copy.volume,
                openTime = copy.openTime,
                openPrice = copy.price,
                comment = copy.comment,
                sl = copy.sl,
                tp = copy.tp,
            };
        }

        private static string TypeName(int type)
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

        // Replaces the {PLACEHOLDERS} used in the alert text settings
        private string FillTemplate(string text, AlertInfo info)
        {
            string symbol = info.symbol;
            double pip = (symbol != "") ? Pip(symbol) : 0;
            double pnlPips = 0;
            if (pip > 0 && info.closePrice > 0 && info.openPrice > 0) {
                pnlPips = (IsBuyType(info.type) ? info.closePrice - info.openPrice : info.openPrice - info.closePrice) / pip;
            }

            return text
                .Replace("{CHANNEL}", Cfg.Channel)
                .Replace("{ACC}", IntegerToString(B.Login))
                .Replace("{TICKET}", IntegerToString(info.ticket))
                .Replace("{POSITIONID}", IntegerToString(info.positionId))
                .Replace("{SYMBOL}", symbol)
                .Replace("{LOTS}", DoubleToString(info.lots, 2))
                .Replace("{BUYSELL}", TypeName(info.type))
                .Replace("{OPENTIME}", info.openTime > 0 ? TimeToString(info.openTime) : "")
                .Replace("{OPENPRICE}", symbol != "" ? PriceText(symbol, info.openPrice) : "")
                .Replace("{CLOSETIME}", info.closeTime > 0 ? TimeToString(info.closeTime) : "")
                .Replace("{CLOSEPRICE}", symbol != "" ? PriceText(symbol, info.closePrice) : "")
                .Replace("{CLOSEORDELETE}", info.deleted ? "deleted" : "closed")
                .Replace("{PNL}", DoubleToString(info.profit, 2))
                .Replace("{PNLPIPS}", DoubleToString(pnlPips, 1))
                .Replace("{SWAP}", DoubleToString(info.swap, 2))
                .Replace("{COMM}", DoubleToString(info.commission, 2))
                .Replace("{TOTALPNL}", DoubleToString(info.profit + info.swap + info.commission, 2))
                .Replace("{COMMENT}", info.comment)
                .Replace("{MAGIC}", IntegerToString(glMagic))
                .Replace("{SL}", symbol != "" ? PriceText(symbol, info.sl) : "")
                .Replace("{TP}", symbol != "" ? PriceText(symbol, info.tp) : "")
                .Replace("{LOCALTIME}", TimeToString(B.TimeLocal))
                .Replace("{BROKERTIME}", TimeToString(B.TimeBroker))
                .Replace("{CURR}", B.Currency)
                .Replace("{BALANCE}", DoubleToString(B.Balance, 2))
                .Replace("{EQUITY}", DoubleToString(B.Equity, 2))
                .Replace("{FREEMARGIN}", DoubleToString(B.FreeMargin, 2))
                .Replace("{MARGININUSE}", DoubleToString(B.Margin, 2))
                .Replace("{COMPANY}", B.Company)
                .Replace("{TERMINALPATH}", "cTrader")
                .Replace("{CRLF}", "\r\n");
        }

        private void CheckHeartbeatAlert(bool haveSnapshot)
        {
            if (Cfg.AlertIfHeartbeatMissingSeconds <= 0) return;

            // Time since the last update, or since the receiver started if there has been none
            long since = haveSnapshot ? glSnapTime : B.TimeGMT - (B.TimeLocal - glStartTime);
            long missing = B.TimeGMT - since;

            if (missing <= Cfg.AlertIfHeartbeatMissingSeconds) {
                if (glHeartbeatAlerted) Log("The sender's heartbeat is back");
                glHeartbeatAlerted = false;
                return;
            }
            if (glHeartbeatAlerted) return;
            glHeartbeatAlerted = true;

            var info = new AlertInfo();
            Log($"No heartbeat from the sender for {missing} seconds");
            if (Cfg.NoHeartbeat_AlertOnScreen) B.Alert(FillTemplate(Cfg.NoHeartbeat_ScreenAlertText, info));
            if (Cfg.NoHeartbeat_AlertByEmail) SendMail(FillTemplate(Cfg.NoHeartbeat_EmailSubjectLine, info), FillTemplate(Cfg.NoHeartbeat_EmailBody, info));
        }

        // Logs a problem once (reset hourly), and emails it if Problems_AlertByEmail is on
        private void Problem(string key, string message)
        {
            bool first = LogOnce(key, message);
            if (!first) glLastAction = TimeToString(B.TimeLocal, false) + "  " + message;
            if (first && Cfg.Problems_AlertByEmail) {
                SendMail($"TradeRelay: problem on a/c {B.Login}", message);
            }
        }

        // cTrader sends email only to an address given with each message
        private void SendMail(string subject, string body)
        {
            string address = Mql.Trim(Cfg.AlertEmailAddress);
            if (address == "") {
                LogOnce("email", "An email alert wasn't sent because AlertEmailAddress is blank");
                return;
            }
            B.SendMail(address, subject, body);
        }


        /* *************************************************************************************
        Helpers
        ************************************************************************************* */

        private bool CanAttempt(string key)
        {
            return !glRetryNext.TryGetValue(key, out ulong next) || B.TickCount >= next;
        }

        // Backs off after each failure: base delay, doubling up to a minute. Returns the failure count.
        private int RecordFailure(string key, int baseDelayMs)
        {
            glRetryCount.TryGetValue(key, out int count);
            count++;
            glRetryCount[key] = count;
            ulong delay = (ulong)baseDelayMs << Math.Min(count - 1, 6);
            glRetryNext[key] = B.TickCount + Math.Min(delay, 60000UL);
            return count;
        }

        // Waits before the next attempt without counting a failure
        private void Throttle(string key, int delayMs)
        {
            if (!glRetryCount.ContainsKey(key)) glRetryCount[key] = 0;
            glRetryNext[key] = B.TickCount + (ulong)delayMs;
        }

        private void ClearAttempts(string key)
        {
            glRetryNext.Remove(key);
            glRetryCount.Remove(key);
        }

        // Forgets attempts which haven't been made for 10 minutes
        private void PruneRetries()
        {
            ulong now = B.TickCount;
            foreach (string key in glRetryNext.Where(pair => pair.Value + 600000 < now).Select(pair => pair.Key).ToList()) ClearAttempts(key);
        }

        private void Log(string message)
        {
            B.Print(message);
            glLastAction = TimeToString(B.TimeLocal, false) + "  " + message;
        }

        // Logs a message only the first time its key is seen (reset hourly). Returns true if logged.
        private bool LogOnce(string key, string message)
        {
            if (!glLogged.Add(key)) return false;
            Log(message);
            return true;
        }


        /* *************************************************************************************
        Dashboard
        ************************************************************************************* */

        private void SetStatus(string status, string badge, int level)
        {
            glStatus = status;
            glStatusBadge = badge;
            glStatusLevel = level;
            ShowPanel(false);
        }

        // This receiver's closed profit today, refreshed every 5 seconds
        private double ClosedProfitToday()
        {
            if (glClosedTodayTime == 0 || B.TickCount - glClosedTodayTime >= 5000) {
                glClosedToday = RealisedProfitSince(BrokerDayStart(), true);
                glClosedTodayTime = B.TickCount;
            }
            return glClosedToday;
        }

        private void ShowPanel(bool force)
        {
            if (!Cfg.ShowDashboard) return;
            if (!force && B.TickCount - glLastPanel < 500) return;
            glLastPanel = B.TickCount;

            string account = "#" + IntegerToString(B.Login);
            glDashboard.Begin(Joined(Cfg.UserDescription, Joined(account, Cfg.Channel == "" ? "not connected" : "channel " + Cfg.Channel)), glStatusBadge, glStatusLevel);

            glDashboard.Section("Live");
            glDashboard.Row("Status", glStatus, glStatusLevel == DASH_OK ? (Colour?)null : LevelColour(glStatusLevel));

            if (glSnapTime > 0) {
                long age = B.TimeGMT - glSnapTime;
                glDashboard.Row("Sender", "#" + IntegerToString(glSnapLogin) + Sep() + "updated " + TimeAgo(age),
                                age > Cfg.MaxHeartbeatAgeSeconds ? LevelColour(DASH_WARNING) : (Colour?)null);
            } else {
                glDashboard.Row("Sender", "Not found yet", LevelColour(DASH_WARNING));
            }

            glDashboard.Row("Trades", IntegerToString(glSnapItems.Count) + " from the sender" + Sep() + IntegerToString(glCopies.Count) + " copied here");

            double open = glCopies.Sum(copy => copy.profit);
            double closed = ClosedProfitToday();
            string currency = " " + B.Currency;
            glDashboard.Row("Open P/L", SignedMoney(open) + currency, PnlColour(open));
            glDashboard.Row("Closed today", SignedMoney(closed) + currency, PnlColour(closed));

            glDashboard.Section("Settings");
            for (int i = 0; i < glSettingLabels.Count; i++) glDashboard.Row(glSettingLabels[i], glSettingValues[i]);

            if (glLastAction != "") {
                glDashboard.Section("Last action");
                glDashboard.Text(glLastAction);
            }
            glDashboard.Render();
        }

        private void AddSetting(string label, string value)
        {
            if (value == "") return;
            glSettingLabels.Add(label);
            glSettingValues.Add(value);
        }

        private static string Times()
        {
            return "×";
        }

        private static string Pips(double value)
        {
            return Num(value, 1) + " pips";
        }

        // "0.1-5", "0.1+" or "up to 5"
        private static string RangeText(double low, double high)
        {
            if (low > 0 && high > 0) return Num(low) + "-" + Num(high);
            if (low > 0) return Num(low) + "+";
            return "up to " + Num(high);
        }

        private string LotSizingText()
        {
            switch (Cfg.LotSizing) {
                case ENUM_LOT_SIZING.LOTS_FIXED:             return "Fixed " + Num(Cfg.FixedLotSize) + " lots";
                case ENUM_LOT_SIZING.LOTS_RISK_FACTOR:       return "Sender lots " + Times() + " account ratio " + Times() + " " + Num(Cfg.RiskFactor)
                                                                    + (Cfg.CalculateRiskFactorFromBalance ? " (balance)" : " (equity)");
                case ENUM_LOT_SIZING.LOTS_EQUITY_PER_LOT:    return "1 lot per " + Money(Cfg.EquityPerLot, 0) + " of equity";
                case ENUM_LOT_SIZING.LOTS_BALANCE_PER_LOT:   return "1 lot per " + Money(Cfg.BalancePerLot, 0) + " of balance";
                case ENUM_LOT_SIZING.LOTS_CASH_RISK_FIXED:   return "Risk " + Money(Cfg.CashRiskFixed) + " per trade, incl. commission";
                case ENUM_LOT_SIZING.LOTS_CASH_RISK_EQUITY:  return "Risk " + Num(Cfg.CashRiskPercent) + "% of equity per trade, incl. commission";
                case ENUM_LOT_SIZING.LOTS_CASH_RISK_BALANCE: return "Risk " + Num(Cfg.CashRiskPercent) + "% of balance per trade, incl. commission";
                case ENUM_LOT_SIZING.LOTS_NOTIONAL:          return Money(Cfg.NotionalDepositVolume, 0) + " notional per trade";
            }
            return "Sender lots " + Times() + " " + Num(Cfg.LotSizeMultiplier);
        }

        private static string SpreadText(ENUM_SPREAD_BUFFER setting)
        {
            if (setting == ENUM_SPREAD_BUFFER.SPREAD_BUFFER_DIFFERENCE) return "extra spread";
            if (setting == ENUM_SPREAD_BUFFER.SPREAD_BUFFER_FULL) return "full spread";
            return "";
        }

        // e.g. "S/L further by extra spread + commission · t/p closer by extra spread"
        private string CostsText()
        {
            string sl = SpreadText(Cfg.SpreadBuffer);
            string commission = "";
            if (Cfg.CommissionBuffer == ENUM_COMMISSION_BUFFER.COMMISSION_BUFFER_FULL) commission = "commission";
            if (Cfg.CommissionBuffer == ENUM_COMMISSION_BUFFER.COMMISSION_BUFFER_DIFFERENCE) commission = "extra commission";
            if (commission != "") sl = (sl == "") ? commission : sl + " + " + commission;
            string tp = SpreadText(Cfg.TPSpreadAdjust);
            if (sl == "" && tp == "") return "Off";

            string text = "";
            if (sl != "") text = "s/l further by " + sl;
            if (tp != "") text = Joined(text, "t/p closer by " + tp);
            if (Cfg.SpreadAdjustSides == ENUM_ADJUST_SIDES.ADJUST_SELLS_ONLY && (Cfg.SpreadBuffer != ENUM_SPREAD_BUFFER.SPREAD_BUFFER_NONE || Cfg.TPSpreadAdjust != ENUM_SPREAD_BUFFER.SPREAD_BUFFER_NONE)) {
                text = Joined(text, "spread on sells only");
            }
            if (Cfg.CommissionBuffer != ENUM_COMMISSION_BUFFER.COMMISSION_BUFFER_NONE && Cfg.DefaultCommissionPerLot > 0) text = Joined(text, "default commission " + Num(Cfg.DefaultCommissionPerLot) + "/lot");
            if (!Cfg.BufferOnSenderModify) text = Joined(text, "first s/l and t/p only");
            return Capitalised(text);
        }

        private string EntryText()
        {
            string text;
            if (Cfg.EntryOffsetPips != 0) {
                text = (Cfg.EntryOffsetPips > 0 ? "Stop" : "Limit") + " order " + Pips(Math.Abs(Cfg.EntryOffsetPips)) + " from the sender's entry";
            } else if (Cfg.TradeAllOrdersAtMarket) {
                text = "Always at market";
            } else {
                text = "At market within " + Pips(Cfg.AllowSlippagePips) + " of the sender";
                if (Cfg.PlaceLimitOrderIfSlipped) {
                    text += ", else a limit order" + (Cfg.LimitOrderExpirationMinutes > 0 ? " for " + IntegerToString(Cfg.LimitOrderExpirationMinutes) + " min" : "");
                } else {
                    text += ", else skipped";
                }
            }
            if (Cfg.ImmediateCloseOnSlippagePips > 0) text = Joined(text, "closed if it fills " + Pips(Cfg.ImmediateCloseOnSlippagePips) + " worse");
            if (Cfg.TrimLotsAfterSlippage) text = Joined(text, "lots trimmed to the risk if it fills worse");
            if (!Cfg.CopyPendingOrders) text = Joined(text, "pending orders not copied");
            if (Cfg.MaxSignalAgeSeconds > 0) text = Joined(text, "only signals under " + IntegerToString(Cfg.MaxSignalAgeSeconds) + "s old");
            return text;
        }

        private string StopLossText()
        {
            if (Cfg.TrailingStopPips > 0) return "Trailing " + Pips(Cfg.TrailingStopPips);
            if (Cfg.FixedSLPips > 0) return "Fixed " + Pips(Cfg.FixedSLPips);

            string text = Cfg.InvertTrades ? "Sender's t/p (inverted)" : "Sender's s/l";
            if (Cfg.MinSLPips > 0) text = Joined(text, "at least " + Pips(Cfg.MinSLPips));
            if (Cfg.MaxSLPips > 0) text = Joined(text, "at most " + Pips(Cfg.MaxSLPips));
            if (!Cfg.MirrorSLandTPChanges) text = Joined(text, "later changes not copied");
            return text;
        }

        private string TakeProfitText()
        {
            if (Cfg.FixedTPPips > 0) return "Fixed " + Pips(Cfg.FixedTPPips);

            string text = Cfg.InvertTrades ? "Sender's s/l (inverted)" : "Sender's t/p";
            if (Cfg.MaxTPPips > 0) text = Joined(text, "at most " + Pips(Cfg.MaxTPPips));
            if (!Cfg.MirrorSLandTPChanges) text = Joined(text, "later changes not copied");
            return text;
        }

        private string ExitsText()
        {
            string text = "";
            if (Cfg.IgnoreAllExitSignals) text = "the sender's closes are ignored";
            else if (Cfg.PreventPartialExits) text = "a partial close closes the whole copy";
            else if (Cfg.IgnorePartialExits) text = "partial closes ignored";
            if (Cfg.RequireSenderFillWithinMinutes > 0) text = Joined(text, "unmatched pending fills closed after " + IntegerToString(Cfg.RequireSenderFillWithinMinutes) + " min");
            int ctIgnored = glIgnoredTickets.Count;
            if (ctIgnored > 0) text = Joined(text, IntegerToString(ctIgnored) + (ctIgnored == 1 ? " ticket" : " tickets") + " left alone");
            return Capitalised(text);
        }

        private string FiltersText()
        {
            string text = "";
            if (Cfg.IgnoreNewEntrySignals) text = "NO NEW TRADES";
            if (glPermittedSymbols.Count > 0) text = Joined(text, (glPermittedExclude ? "not " : "only ") + string.Join(", ", glPermittedSymbols));
            if (Cfg.BuySellOnly == ENUM_BUY_SELL.BUYSELL_BUYS_ONLY) text = Joined(text, "buys only");
            if (Cfg.BuySellOnly == ENUM_BUY_SELL.BUYSELL_SELLS_ONLY) text = Joined(text, "sells only");
            if (Cfg.MaxSpreadPips > 0) text = Joined(text, "spread up to " + Pips(Cfg.MaxSpreadPips));
            if (Cfg.MinSenderLotSize > 0 || Cfg.MaxSenderLotSize > 0) text = Joined(text, "sender lots " + RangeText(Cfg.MinSenderLotSize, Cfg.MaxSenderLotSize));
            if (Cfg.IgnoreOrdersSmallerThanLots > 0 || Cfg.IgnoreOrdersLargerThanLots > 0) text = Joined(text, "lots " + RangeText(Cfg.IgnoreOrdersSmallerThanLots, Cfg.IgnoreOrdersLargerThanLots));
            if (Cfg.CheckForExistingPosition == ENUM_EXISTING_CHECK.EXISTING_ANY) text = Joined(text, "one trade per symbol");
            if (Cfg.CheckForExistingPosition == ENUM_EXISTING_CHECK.EXISTING_SAME_DIRECTION) text = Joined(text, "one trade per symbol and direction");
            return Capitalised(text);
        }

        private string HoursText()
        {
            string text = Mql.Trim(Cfg.IncludeTradingTimes);

            string[] names = { "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat" };
            string[] days = {
                Cfg.Sunday_TradingTimes, Cfg.Monday_TradingTimes, Cfg.Tuesday_TradingTimes, Cfg.Wednesday_TradingTimes,
                Cfg.Thursday_TradingTimes, Cfg.Friday_TradingTimes, Cfg.Saturday_TradingTimes,
            };
            // Monday first, as in the settings
            for (int k = 1; k <= 7; k++) {
                int i = k % 7;
                string day = Mql.Trim(days[i]);
                if (day != "" && day != "00:00-23:59" && day != "0:00-23:59" && day != "0-23") text = Joined(text, names[i] + " " + day);
            }
            return (text == "") ? "" : text + " (cTrader's time)";
        }

        private string ProtectionText()
        {
            string text = "";
            if (Cfg.StopTradingBelowEquity > 0) text = Joined(text, "stop below " + Money(Cfg.StopTradingBelowEquity, 0) + " equity");
            if (Cfg.StopTradingAtDrawdownPercent != 0) {
                text = Joined(text, "stop at -" + Num(Math.Abs(Cfg.StopTradingAtDrawdownPercent)) + "% drawdown" + (Cfg.CalculateProfitFromOwnOrdersOnly ? " of its own trades" : ""));
            }
            if (Cfg.MaxCashRiskPerTrade > 0) text = Joined(text, "max risk " + Money(Cfg.MaxCashRiskPerTrade) + " per trade");
            if (Cfg.MaxOpenOrders_Total > 0) text = Joined(text, "max " + IntegerToString(Cfg.MaxOpenOrders_Total) + " open");
            if (Cfg.MaxOpenOrders_FromCopier > 0) text = Joined(text, "max " + IntegerToString(Cfg.MaxOpenOrders_FromCopier) + " copies open");
            if (Cfg.MaxTradesPerDay_Total > 0) text = Joined(text, IntegerToString(Cfg.MaxTradesPerDay_Total) + " trades a day");
            if (Cfg.MaxTradesPerDay_FromCopier > 0) text = Joined(text, IntegerToString(Cfg.MaxTradesPerDay_FromCopier) + " copies a day");
            if (Cfg.MaxLosingTradesPerDay_Total > 0) text = Joined(text, IntegerToString(Cfg.MaxLosingTradesPerDay_Total) + " losses a day");
            if (Cfg.MaxLosingTradesPerDay_FromCopier > 0) text = Joined(text, IntegerToString(Cfg.MaxLosingTradesPerDay_FromCopier) + " losing copies a day");
            return (text == "") ? "Off" : Capitalised(text);
        }

        private string OptionsText()
        {
            string text = "magic " + IntegerToString(glMagic);
            if (Cfg.InvertTrades) text = Joined(text, "trades inverted");
            if (Cfg.UseCustomOrderComment != "") text = Joined(text, "comment \"" + Cfg.UseCustomOrderComment + "\"");
            else if (Cfg.UseOriginalOrderComments) text = Joined(text, "sender's comments");
            if (glMapSender.Count > 0) text = Joined(text, IntegerToString(glMapSender.Count) + " symbol mappings");
            if (Mql.Trim(Cfg.ForexSymbolSuffix) != "") text = Joined(text, "forex suffix " + Mql.Trim(Cfg.ForexSymbolSuffix));
            if (glPipSizes.Count > 0) text = Joined(text, "custom pip sizes");
            if (Cfg.NewOrders_AlertByEmail || Cfg.ClosedOrders_AlertByEmail || Cfg.RejectedOrders_AlertByEmail || Cfg.Problems_AlertByEmail || Cfg.NoHeartbeat_AlertByEmail) {
                text = Joined(text, "email alerts" + (Mql.Trim(Cfg.AlertEmailAddress) == "" ? " (no address)" : ""));
            }
            return Capitalised(text);
        }

        // The main settings, in words, for the dashboard
        private void BuildSettingsSummary()
        {
            glSettingLabels.Clear();
            glSettingValues.Clear();

            if (glAppText != "") AddSetting("Set by", "TradeRelay app");
            AddSetting("Lot sizing", LotSizingText());

            string limits = "";
            if (Cfg.LotSizing != ENUM_LOT_SIZING.LOTS_FIXED && Cfg.MinLots > 0) limits = Joined(limits, "min " + Num(Cfg.MinLots));
            if (Cfg.LotSizing != ENUM_LOT_SIZING.LOTS_FIXED && Cfg.MaxLots > 0) limits = Joined(limits, "max " + Num(Cfg.MaxLots));
            if (Cfg.LotSizing != ENUM_LOT_SIZING.LOTS_FIXED && Cfg.RoundUpToBrokerMinimum) limits = Joined(limits, "up to the broker's minimum");
            if (Cfg.LotSizingAlwaysRoundDown) limits = Joined(limits, "always rounded down");
            if (Cfg.CentAccount) limits = Joined(limits, "cent account");
            if (glLotMultipliers.Count > 0) limits = Joined(limits, "per-symbol multipliers");
            AddSetting("Lot limits", Capitalised(limits));

            // In the same order as the setting groups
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
    }
}
