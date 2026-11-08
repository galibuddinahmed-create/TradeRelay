using System;
using System.Collections.Generic;
using System.Linq;
using static TradeRelay.Mql;

namespace TradeRelay
{
    public sealed partial class Receiver
    {
        /* *************************************************************************************
        Account management
        ************************************************************************************* */

        private void CheckAccountProtection()
        {
            if (glHalted) return;
            if (Cfg.StopTradingBelowEquity <= 0 && Cfg.StopTradingAtDrawdownPercent == 0) return;
            if (B.TickCount - glLastProtectionCheck < 1000) return;
            glLastProtectionCheck = B.TickCount;

            double equity = B.Equity;
            if (Cfg.StopTradingBelowEquity > 0 && equity < Cfg.StopTradingBelowEquity) {
                Halt($"equity {DoubleToString(equity, 2)} fell below StopTradingBelowEquity {DoubleToString(Cfg.StopTradingBelowEquity, 2)}");
                return;
            }

            if (Cfg.StopTradingAtDrawdownPercent != 0) {
                double reference = B.Balance;
                double pnl = FloatingProfit(Cfg.CalculateProfitFromOwnOrdersOnly);
                if (Cfg.BalanceDateForDrawdown > 0) {
                    double realised = RealisedProfitSince(Cfg.BalanceDateForDrawdown, Cfg.CalculateProfitFromOwnOrdersOnly);
                    reference -= realised;
                    pnl += realised;
                }

                double limit = reference * -Math.Abs(Cfg.StopTradingAtDrawdownPercent) / 100;
                if (reference > 0 && pnl < limit) {
                    Halt($"drawdown {DoubleToString(pnl, 2)} passed StopTradingAtDrawdownPercent ({DoubleToString(limit, 2)})");
                }
            }
        }

        private void Halt(string reason)
        {
            glHalted = true;
            glHaltReason = reason;
            string message = "TradeRelay Receiver has stopped trading and is closing its trades: " + reason;
            Log(message);
            B.Alert(message);
            if (Cfg.Problems_AlertByEmail) SendMail($"TradeRelay: trading stopped on a/c {B.Login}", message);
        }

        private double FloatingProfit(bool ownOnly)
        {
            double profit = 0;
            foreach (BrokerPosition position in B.Positions()) {
                if (ownOnly && position.Magic != glMagic) continue;
                profit += position.Profit;
            }
            return profit;
        }

        private double RealisedProfitSince(long from, bool ownOnly)
        {
            double profit = 0;
            foreach (ClosedTrade trade in B.History(from)) {
                if (ownOnly && trade.Magic != glMagic) continue;
                profit += trade.NetProfit;
            }
            return profit;
        }

        // The start of today in broker time (the time shown in cTrader), on the clock positions use
        private long BrokerDayStart()
        {
            long now = B.TimeBroker;
            return now - (now % 86400) - (B.TimeBroker - B.TimeCurrent);
        }

        private int CountOpenOrders(bool ownOnly)
        {
            int count = 0;
            foreach (BrokerPosition position in B.Positions()) {
                if (!ownOnly || position.Magic == glMagic) count++;
            }

            foreach (BrokerOrder order in B.Orders()) {
                if (order.Type < ORDER_TYPE_BUY_LIMIT || order.Type > ORDER_TYPE_SELL_STOP) continue;
                if (!ownOnly || order.Magic == glMagic) count++;
            }
            return count;
        }

        // Trades opened today, plus pending orders placed today which are still waiting
        private int CountTradesToday(bool ownOnly)
        {
            long dayStart = BrokerDayStart();
            int count = 0;

            // Positions opened today, whether they're still open or have closed since
            var opened = new HashSet<long>();
            foreach (BrokerPosition position in B.Positions()) {
                if (position.OpenTime < dayStart) continue;
                if (ownOnly && position.Magic != glMagic) continue;
                opened.Add(position.Ticket);
            }
            foreach (ClosedTrade trade in B.History(dayStart)) {
                if (trade.EntryTime < dayStart) continue;
                if (ownOnly && trade.Magic != glMagic) continue;
                opened.Add(trade.PositionId);
            }
            count += opened.Count;

            foreach (BrokerOrder order in B.Orders()) {
                if (order.Type < ORDER_TYPE_BUY_LIMIT || order.Type > ORDER_TYPE_SELL_STOP) continue;
                if (order.SetupTime < dayStart) continue;
                if (ownOnly && order.Magic != glMagic) continue;
                count++;
            }
            return count;
        }

        // Positions fully closed today at an overall loss
        private int CountLosingTradesToday(bool ownOnly)
        {
            IReadOnlyList<ClosedTrade> today = B.History(BrokerDayStart());
            if (today.Count == 0) return 0;

            var open = new HashSet<long>(B.Positions().Select(position => position.Ticket));
            long earliest = today.Min(trade => trade.EntryTime);
            IReadOnlyList<ClosedTrade> history = B.History(earliest);

            int count = 0;
            foreach (long positionId in today.Select(trade => trade.PositionId).Distinct()) {
                if (open.Contains(positionId)) continue;   // still open (partly closed)

                double pnl = 0;
                long magic = -1;
                foreach (ClosedTrade trade in history.Where(trade => trade.PositionId == positionId)) {
                    magic = trade.Magic;
                    pnl += trade.NetProfit;
                }
                if (ownOnly && magic != glMagic) continue;
                if (pnl < 0) count++;
            }
            return count;
        }
    }
}
