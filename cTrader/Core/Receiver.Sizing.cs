using System;
using System.Collections.Generic;
using System.Linq;
using static TradeRelay.Mql;

namespace TradeRelay
{
    public sealed partial class Receiver
    {
        /* *************************************************************************************
        Lot sizing
        ************************************************************************************* */

        private double CalculateLots(SenderItem item, string symbol, double entry, double sl, ref string why)
        {
            double senderLots = Math.Max(item.initialVolume, item.volume) * Text.LookupValue(symbol, glLotMultipliers, 1.0);

            // Convert via notional volume, in case the brokers' contract sizes differ (e.g. indices)
            double contractRatio = 1;
            int s = FindSenderSymbol(item.symbol);
            double receiverContract = Sym(symbol).ContractSize;
            if (s >= 0 && glSnapSymbols[s].contractSize > 0 && receiverContract > 0) contractRatio = glSnapSymbols[s].contractSize / receiverContract;

            double accountScale = Cfg.CentAccount ? 0.01 : 1.0;
            double balance = B.Balance;
            double equity = B.Equity;
            double lots = 0;
            bool fixedSize = false;

            switch (Cfg.LotSizing) {
                case ENUM_LOT_SIZING.LOTS_FIXED:
                    lots = Cfg.FixedLotSize;
                    fixedSize = true;
                    break;

                case ENUM_LOT_SIZING.LOTS_RISK_FACTOR: {
                    double mine = Cfg.CalculateRiskFactorFromBalance ? balance : equity;
                    double theirs = Cfg.CalculateRiskFactorFromBalance ? glSnapBalance : glSnapEquity;
                    if (theirs <= 0) {why = "the sender's account size is unknown"; return 0;}
                    if (glSnapCurrency != B.Currency) {
                        LogOnce("currency", "Account-ratio sizing compares the sender's " + glSnapCurrency + " account with this " + B.Currency + " account without converting");
                    }
                    lots = senderLots * contractRatio * mine * accountScale / theirs * Cfg.RiskFactor;
                    break;
                }

                case ENUM_LOT_SIZING.LOTS_EQUITY_PER_LOT:
                    if (Cfg.EquityPerLot <= 0) {why = "EquityPerLot must be above zero"; return 0;}
                    lots = equity * accountScale / Cfg.EquityPerLot;
                    break;

                case ENUM_LOT_SIZING.LOTS_BALANCE_PER_LOT:
                    if (Cfg.BalancePerLot <= 0) {why = "BalancePerLot must be above zero"; return 0;}
                    lots = balance * accountScale / Cfg.BalancePerLot;
                    break;

                case ENUM_LOT_SIZING.LOTS_CASH_RISK_FIXED:
                case ENUM_LOT_SIZING.LOTS_CASH_RISK_EQUITY:
                case ENUM_LOT_SIZING.LOTS_CASH_RISK_BALANCE: {
                    if (sl <= 0) {why = "cash-risk sizing needs a s/l (the sender's, or FixedSLPips / MaxSLPips)"; return 0;}
                    double lossPerLot = LossPerLot(symbol, entry, sl);
                    if (lossPerLot <= 0) {why = "couldn't work out the loss per lot on " + symbol; return 0;}

                    double cash = Cfg.CashRiskFixed;
                    if (Cfg.LotSizing == ENUM_LOT_SIZING.LOTS_CASH_RISK_EQUITY) cash = equity * Cfg.CashRiskPercent / 100;
                    if (Cfg.LotSizing == ENUM_LOT_SIZING.LOTS_CASH_RISK_BALANCE) cash = balance * Cfg.CashRiskPercent / 100;
                    lots = cash / lossPerLot;
                    break;
                }

                case ENUM_LOT_SIZING.LOTS_NOTIONAL: {
                    SymbolInfo info = Sym(symbol);
                    if (info.TickSize <= 0 || info.TickValue <= 0 || entry <= 0) {why = "couldn't work out the notional value of " + symbol; return 0;}
                    lots = Cfg.NotionalDepositVolume / (entry / info.TickSize * info.TickValue);
                    break;
                }

                default:
                    lots = senderLots * contractRatio * Cfg.LotSizeMultiplier;
                    break;
            }

            if (!fixedSize) {
                if (Cfg.MinLots > 0 && lots < Cfg.MinLots) lots = Cfg.MinLots;
                if (Cfg.MaxLots > 0 && lots > Cfg.MaxLots) lots = Cfg.MaxLots;
            }

            lots = NormaliseLots(symbol, lots, fixedSize, ref why);
            if (lots <= 0) return 0;

            if (Cfg.IgnoreOrdersSmallerThanLots > 0 && lots < Cfg.IgnoreOrdersSmallerThanLots - 0.000001) {
                why = DoubleToString(lots, 2) + " lots is below IgnoreOrdersSmallerThanLots";
                return 0;
            }
            if (Cfg.IgnoreOrdersLargerThanLots > 0 && lots > Cfg.IgnoreOrdersLargerThanLots + 0.000001) {
                why = DoubleToString(lots, 2) + " lots is above IgnoreOrdersLargerThanLots";
                return 0;
            }
            return lots;
        }

        // Loss per lot if the s/l is hit, including this account's commission
        private double LossPerLot(string symbol, double entry, double sl)
        {
            SymbolInfo info = Sym(symbol);
            if (info.TickSize <= 0 || info.TickValue <= 0) return 0;

            return Math.Abs(entry - sl) / info.TickSize * info.TickValue + GetCommissionPerLot(symbol, Cfg.DefaultCommissionPerLot);
        }

        // TrimLotsAfterSlippage: a market copy filled worse than the price its lots were worked out
        // from, so at its s/l it would lose more than intended. Closes the lots it wouldn't have
        // traded had it known the fill price. Returns the lots left open.
        private double TrimToRisk(SenderItem item, long ticket, string symbol, double lots, double quoted, double fillPrice, double sl)
        {
            if (Cfg.LotSizing != ENUM_LOT_SIZING.LOTS_CASH_RISK_FIXED && Cfg.LotSizing != ENUM_LOT_SIZING.LOTS_CASH_RISK_EQUITY && Cfg.LotSizing != ENUM_LOT_SIZING.LOTS_CASH_RISK_BALANCE) return lots;
            if (sl <= 0) return lots;

            string why = "";
            double fitted = CalculateLots(item, symbol, fillPrice, sl, ref why);
            if (fitted <= 0) {
                Log($"Left #{IntegerToString(ticket)} at {DoubleToString(lots, 2)} lots although it filled worse than quoted: {why}");
                return lots;
            }

            double step = Sym(symbol).VolumeStep;
            if (step <= 0) step = 0.01;
            double toClose = NormalizeDouble(Math.Round((lots - fitted) / step, MidpointRounding.AwayFromZero) * step, 8);
            if (toClose < step / 2) return lots;

            TradeResult result = B.ClosePositionPartial(ticket, toClose, Math.Max(0, Cfg.MarketOrderSlippageParameter));
            if (!result.Ok) {
                Problem("trim" + IntegerToString(ticket), $"Couldn't trim #{IntegerToString(ticket)} after it filled worse than quoted: {result.Error}");
                return lots;
            }

            // Later partial closes are in proportion to the lots left
            SetRecord("ivol", item.id, fitted);

            Log($"Trimmed #{IntegerToString(ticket)} from {DoubleToString(lots, 2)} to {DoubleToString(fitted, 2)} lots: it filled "
                + $"{DoubleToString(Math.Abs(fillPrice - quoted) / Pip(symbol), 1)} pips worse than the {PriceText(symbol, quoted)} it was sized on (TrimLotsAfterSlippage)");
            return fitted;
        }

        // Rounds to the volume step, and applies the broker's minimum and maximum
        private double NormaliseLots(string symbol, double lots, bool fixedSize, ref string why)
        {
            SymbolInfo info = Sym(symbol);
            double step = info.VolumeStep;
            double minLots = info.VolumeMin;
            double maxLots = info.VolumeMax;
            if (step <= 0) step = (minLots > 0) ? minLots : 0.01;
            int digits = (int)Math.Max(0.0, Math.Min(8.0, Math.Ceiling(-Math.Log10(step) - 0.000001)));

            double rounded = Cfg.LotSizingAlwaysRoundDown ? Math.Floor(lots / step + 0.000001) * step : Math.Round(lots / step, MidpointRounding.AwayFromZero) * step;
            if (rounded < minLots - 0.000001) {
                if (!Cfg.RoundUpToBrokerMinimum && !fixedSize) {
                    why = $"the lot size works out at {DoubleToString(lots, 4)}, below the broker's minimum of {DoubleToString(minLots, digits)}";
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

        private double InitialSL(string symbol, int type, double entry, double senderSL, double buffer)
        {
            double pip = Pip(symbol);
            bool isBuy = IsBuyType(type);

            if (Cfg.TrailingStopPips > 0) return NormalisePrice(symbol, isBuy ? entry - Cfg.TrailingStopPips * pip : entry + Cfg.TrailingStopPips * pip);
            if (Cfg.FixedSLPips > 0) return NormalisePrice(symbol, isBuy ? entry - Cfg.FixedSLPips * pip : entry + Cfg.FixedSLPips * pip);

            return ClampSL(symbol, type, entry, WidenSL(symbol, type, senderSL, buffer));
        }

        private double InitialTP(string symbol, int type, double entry, double senderTP, double buffer)
        {
            if (Cfg.FixedTPPips > 0) {
                double distance = Cfg.FixedTPPips * Pip(symbol);
                return NormalisePrice(symbol, IsBuyType(type) ? entry + distance : entry - distance);
            }
            return ClampTP(symbol, type, entry, ShrinkTP(symbol, type, entry, senderTP, buffer));
        }

        // Applies MinSLPips and MaxSLPips (which also supplies a s/l when there is none).
        // A s/l on the profit side of the entry, e.g. locking in profit, is left alone.
        private double ClampSL(string symbol, int type, double entry, double sl)
        {
            double pip = Pip(symbol);
            bool isBuy = IsBuyType(type);

            if (sl <= 0) {
                if (Cfg.MaxSLPips > 0) return NormalisePrice(symbol, isBuy ? entry - Cfg.MaxSLPips * pip : entry + Cfg.MaxSLPips * pip);
                return 0;
            }

            double distance = isBuy ? entry - sl : sl - entry;
            if (distance <= 0) return sl;

            double limited = distance;
            if (Cfg.MinSLPips > 0 && limited < Cfg.MinSLPips * pip) limited = Cfg.MinSLPips * pip;
            if (Cfg.MaxSLPips > 0 && limited > Cfg.MaxSLPips * pip) limited = Cfg.MaxSLPips * pip;
            if (limited == distance) return sl;

            return NormalisePrice(symbol, isBuy ? entry - limited : entry + limited);
        }

        // Applies MaxTPPips (which also supplies a t/p when there is none)
        private double ClampTP(string symbol, int type, double entry, double tp)
        {
            if (Cfg.MaxTPPips <= 0) return tp;

            double maxDistance = Cfg.MaxTPPips * Pip(symbol);
            bool isBuy = IsBuyType(type);
            double distance = isBuy ? tp - entry : entry - tp;
            if (tp > 0 && distance <= maxDistance) return tp;

            return NormalisePrice(symbol, isBuy ? entry + maxDistance : entry - maxDistance);
        }

        // The cost adjustments for a trade, as price distances on this account's symbol:
        // how far to move the s/l away from the entry (spread + commission), and how far
        // to move the t/p towards it (spread)
        private void CalculateCosts(string senderSymbol, string symbol, int type, out double slBuffer, out double tpBuffer)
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
            double extraSpread = Math.Max(0, spread - senderSpread);
            bool spreadApplies = (Cfg.SpreadAdjustSides == ENUM_ADJUST_SIDES.ADJUST_BOTH_SIDES) || !IsBuyType(type);

            double slSpread = 0, tpSpread = 0;
            if (spreadApplies) {
                if (Cfg.SpreadBuffer == ENUM_SPREAD_BUFFER.SPREAD_BUFFER_FULL) slSpread = spread;
                if (Cfg.SpreadBuffer == ENUM_SPREAD_BUFFER.SPREAD_BUFFER_DIFFERENCE) slSpread = extraSpread;
                if (Cfg.TPSpreadAdjust == ENUM_SPREAD_BUFFER.SPREAD_BUFFER_FULL) tpSpread = spread;
                if (Cfg.TPSpreadAdjust == ENUM_SPREAD_BUFFER.SPREAD_BUFFER_DIFFERENCE) tpSpread = extraSpread;
            }

            double commission = (Cfg.CommissionBuffer != ENUM_COMMISSION_BUFFER.COMMISSION_BUFFER_NONE) ? GetCommissionDistance(symbol, Cfg.DefaultCommissionPerLot) : 0;
            double slCommission = 0;
            if (Cfg.CommissionBuffer == ENUM_COMMISSION_BUFFER.COMMISSION_BUFFER_FULL) slCommission = commission;
            if (Cfg.CommissionBuffer == ENUM_COMMISSION_BUFFER.COMMISSION_BUFFER_DIFFERENCE) slCommission = Math.Max(0, commission - senderCommission);

            slBuffer = slSpread + slCommission;
            tpBuffer = tpSpread;

            int digits = Sym(symbol).Digits + 1;
            B.Print($"Cost adjustments for {TypeName(type)} {symbol}: spread {DoubleToString(spread, digits)} (sender {DoubleToString(senderSpread, digits)}), "
                    + $"commission {DoubleToString(commission, digits)} (sender {DoubleToString(senderCommission, digits)}). "
                    + $"S/L further by {DoubleToString(slSpread, digits)} + {DoubleToString(slCommission, digits)}; t/p closer by {DoubleToString(tpSpread, digits)}");
        }

        // Moves a t/p closer to the entry by the buffer, rounded inwards to the tick size.
        // Left as it is if that would take it past the entry.
        private double ShrinkTP(string symbol, int type, double entry, double tp, double buffer)
        {
            if (tp <= 0) return 0;
            if (buffer <= 0) return NormalisePrice(symbol, tp);

            SymbolInfo info = Sym(symbol);
            int digits = info.Digits;
            double tickSize = info.TickSize;
            if (tickSize <= 0) tickSize = info.Point;

            bool isBuy = IsBuyType(type);
            double shrunk = isBuy ? tp - buffer : tp + buffer;
            if (tickSize > 0) shrunk = isBuy ? Math.Floor(shrunk / tickSize + 0.000001) * tickSize : Math.Ceiling(shrunk / tickSize - 0.000001) * tickSize;
            shrunk = NormalizeDouble(shrunk, digits);

            bool beyondEntry = isBuy ? shrunk <= entry : shrunk >= entry;
            return beyondEntry ? NormalisePrice(symbol, tp) : shrunk;
        }

        // Moves a s/l further away from the entry by the buffer, rounded outwards to the tick size
        private double WidenSL(string symbol, int type, double sl, double buffer)
        {
            if (sl <= 0) return 0;
            if (buffer <= 0) return NormalisePrice(symbol, sl);

            SymbolInfo info = Sym(symbol);
            int digits = info.Digits;
            double tickSize = info.TickSize;
            if (tickSize <= 0) tickSize = info.Point;
            if (tickSize <= 0) return NormalizeDouble(IsBuyType(type) ? sl - buffer : sl + buffer, digits);

            if (IsBuyType(type)) {
                return NormalizeDouble(Math.Floor((sl - buffer) / tickSize + 0.000001) * tickSize, digits);
            } else {
                return NormalizeDouble(Math.Ceiling((sl + buffer) / tickSize - 0.000001) * tickSize, digits);
            }
        }

        // The s/l this account should have, given the sender's current s/l (its t/p when
        // inverting). The buffer is worked out once, when the trade first has a s/l, and then
        // reused so that the s/l doesn't shift every time the spread changes.
        private double DesiredSL(ulong senderId, string senderSymbol, string symbol, int type, double senderSL)
        {
            if (senderSL <= 0) return 0;

            if (!LoadBuffer(senderId, out double buffer, out double baseSL)) {
                CalculateCosts(senderSymbol, symbol, type, out buffer, out double tpBuffer);
                baseSL = senderSL;
                SaveBuffer(senderId, buffer, baseSL);
            }

            if (Cfg.BufferOnSenderModify || IsSamePrice(symbol, senderSL, baseSL)) return WidenSL(symbol, type, senderSL, buffer);
            return NormalisePrice(symbol, senderSL);
        }

        // The t/p this account should have, given the sender's current t/p (its s/l when
        // inverting). Like the s/l, the adjustment is worked out once and then reused.
        private double DesiredTP(ulong senderId, string senderSymbol, string symbol, int type, double senderTP, double entry)
        {
            if (senderTP <= 0) return 0;

            if (!LoadTPBuffer(senderId, out double buffer, out double baseTP)) {
                CalculateCosts(senderSymbol, symbol, type, out double slBuffer, out buffer);
                baseTP = senderTP;
                SaveTPBuffer(senderId, buffer, baseTP);
            }

            if (Cfg.BufferOnSenderModify || IsSamePrice(symbol, senderTP, baseTP)) return ShrinkTP(symbol, type, entry, senderTP, buffer);
            return NormalisePrice(symbol, senderTP);
        }


        /* *************************************************************************************
        Prices and costs
        ************************************************************************************* */

        private static readonly SymbolInfo NoSymbol = new SymbolInfo();

        // A symbol's details and prices now, or zeros if this account has no such symbol (as MT5 gives)
        private SymbolInfo Sym(string symbol)
        {
            return B.GetSymbol(symbol) ?? NoSymbol;
        }

        // Current spread, as a price distance
        private double GetSpread(string symbol)
        {
            SymbolInfo info = Sym(symbol);
            return (info.Ask > 0 && info.Bid > 0 && info.Ask > info.Bid) ? info.Ask - info.Bid : 0;
        }

        // Cached round-turn commission per lot, by symbol
        private readonly Dictionary<string, (double commission, long time)> glCommission = new Dictionary<string, (double, long)>();

        // Round-turn commission per lot, in account currency, taken from the most recent
        // fully-closed position on the symbol in the last 90 days. Without one, it is the
        // commission cTrader states for the symbol, and failing that defaultCommission (the EA
        // goes straight to defaultCommission, as MT5 doesn't state commissions). Cached for an hour.
        private double GetCommissionPerLot(string symbol, double defaultCommission)
        {
            if (glCommission.TryGetValue(symbol, out var cached) && B.TimeCurrent - cached.time < 3600) return cached.commission;

            double fromHistory = -1;
            IReadOnlyList<ClosedTrade> history = B.History(B.TimeCurrent - 90 * 86400L);
            var open = new HashSet<long>(B.Positions().Select(position => position.Ticket));
            foreach (ClosedTrade trade in history.Where(trade => trade.Symbol == symbol).OrderByDescending(trade => trade.CloseTime)) {
                // Only use a position which is fully closed
                if (open.Contains(trade.PositionId)) continue;

                double costs = 0, lots = 0;
                foreach (ClosedTrade part in history.Where(part => part.PositionId == trade.PositionId)) {
                    costs += part.Commission;
                    lots += part.Volume;
                }
                if (lots > 0) {
                    fromHistory = Math.Abs(costs) / lots;
                    break;
                }
            }

            double stated = B.StatedCommissionPerLot(symbol, out string basis);
            double commission;
            if (fromHistory >= 0) {
                commission = fromHistory;
                // A check on how the stated commission is read, which only a real account can show
                if (stated > 0 && Math.Abs(stated - fromHistory) > 0.25 * Math.Max(stated, fromHistory)) {
                    LogOnce("commissioncheck" + symbol, $"Commission on {symbol}: the last closed trade charged {DoubleToString(fromHistory, 2)} {B.Currency} a lot, "
                        + $"but cTrader states {DoubleToString(stated, 2)} ({basis}). Using the closed trade's.");
                }
            } else if (stated > 0) {
                commission = stated;
                LogOnce("commission" + symbol, $"Commission on {symbol}: {DoubleToString(stated, 2)} {B.Currency} a lot round turn, as cTrader states it ({basis}), "
                    + "until a trade on it has closed");
            } else {
                commission = defaultCommission;
            }

            glCommission[symbol] = (commission, B.TimeCurrent);
            return commission;
        }

        // Round-turn commission per lot, converted into a price distance on the symbol.
        // Being a price distance, it can be compared between accounts in different currencies.
        private double GetCommissionDistance(string symbol, double defaultCommission)
        {
            double commission = GetCommissionPerLot(symbol, defaultCommission);
            SymbolInfo info = Sym(symbol);
            if (commission <= 0 || info.TickSize <= 0 || info.TickValue <= 0) return 0;

            return commission / info.TickValue * info.TickSize;
        }

        private double NormalisePrice(string symbol, double price)
        {
            if (price <= 0) return 0;

            SymbolInfo info = Sym(symbol);
            if (info.TickSize > 0) price = Math.Round(price / info.TickSize, MidpointRounding.AwayFromZero) * info.TickSize;
            return NormalizeDouble(price, info.Digits);
        }

        private bool IsSamePrice(string symbol, double a, double b)
        {
            return Math.Abs(a - b) < Sym(symbol).Point / 2;
        }

        private string PriceText(string symbol, double price)
        {
            return (price > 0) ? DoubleToString(price, Sym(symbol).Digits) : "none";
        }
    }
}
