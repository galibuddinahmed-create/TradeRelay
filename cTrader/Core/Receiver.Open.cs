using System;
using static TradeRelay.Mql;
using static TradeRelay.Protocol;

namespace TradeRelay
{
    public sealed partial class Receiver
    {
        /* *************************************************************************************
        Opening copies
        ************************************************************************************* */

        private void OpenCopy(SenderItem item)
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

            if (Cfg.IgnoreNewEntrySignals) {
                SetDone(item.id);
                Log("Ignoring new sender trade " + id + " (IgnoreNewEntrySignals)");
                return;
            }
            if (senderPending && !Cfg.CopyPendingOrders) {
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

            SymbolInfo tick = Sym(symbol);
            if (tick.Bid <= 0 || tick.Ask <= 0) return;   // no prices yet: try again shortly

            double pip = Pip(symbol);
            if (Cfg.MaxSpreadPips > 0 && tick.Ask - tick.Bid > Cfg.MaxSpreadPips * pip) {
                Reject(item, $"the spread is {DoubleToString((tick.Ask - tick.Bid) / pip, 1)} pips (MaxSpreadPips is {DoubleToString(Cfg.MaxSpreadPips, 1)})");
                return;
            }

            // Work out the order to place
            int orderType = type;
            double entry = 0;
            long expiration = 0;
            bool linked = false;

            if (senderPending) {
                entry = NormalisePrice(symbol, item.price);
                if (item.expirySeconds > 0) expiration = B.TimeCurrent + item.expirySeconds;

            } else if (Cfg.EntryOffsetPips != 0) {
                double offset = Math.Abs(Cfg.EntryOffsetPips) * pip;
                if (Cfg.EntryOffsetPips > 0) {
                    orderType = isBuy ? ORDER_TYPE_BUY_STOP : ORDER_TYPE_SELL_STOP;
                    entry = isBuy ? item.price + offset : item.price - offset;
                } else {
                    orderType = isBuy ? ORDER_TYPE_BUY_LIMIT : ORDER_TYPE_SELL_LIMIT;
                    entry = isBuy ? item.price - offset : item.price + offset;
                }
                entry = NormalisePrice(symbol, entry);
                linked = true;

            } else {
                entry = isBuy ? tick.Ask : tick.Bid;
                double slippage = isBuy ? tick.Ask - item.price : item.price - tick.Bid;
                bool atMarket = Cfg.TradeAllOrdersAtMarket || glSnapAtMarket;

                if (!atMarket && slippage > Cfg.AllowSlippagePips * pip + tick.Point / 2) {
                    if (!Cfg.PlaceLimitOrderIfSlipped) {
                        Reject(item, $"price is {DoubleToString(slippage / pip, 1)} pips worse than the sender's entry (AllowSlippagePips is {DoubleToString(Cfg.AllowSlippagePips, 1)})");
                        return;
                    }
                    orderType = isBuy ? ORDER_TYPE_BUY_LIMIT : ORDER_TYPE_SELL_LIMIT;
                    entry = NormalisePrice(symbol, item.price);
                    if (Cfg.LimitOrderExpirationMinutes > 0) expiration = B.TimeCurrent + Cfg.LimitOrderExpirationMinutes * 60L;
                    linked = true;
                    Log($"Price is {DoubleToString(slippage / pip, 1)} pips worse than the sender's entry; placing a limit order at {PriceText(symbol, entry)} instead");
                }
            }
            bool isMarketOrder = (orderType == ORDER_TYPE_BUY || orderType == ORDER_TYPE_SELL);

            // S/L and t/p, adjusted for spread and commission
            double senderSL = Cfg.InvertTrades ? item.tp : item.sl;
            double senderTP = Cfg.InvertTrades ? item.sl : item.tp;
            double slBuffer = 0, tpBuffer = 0;
            if (senderSL > 0 || senderTP > 0) CalculateCosts(item.symbol, symbol, orderType, out slBuffer, out tpBuffer);
            double sl = InitialSL(symbol, orderType, entry, senderSL, slBuffer);
            double tp = InitialTP(symbol, orderType, entry, senderTP, tpBuffer);

            // Lots
            string why = "";
            double lots = CalculateLots(item, symbol, entry, sl, ref why);
            if (lots <= 0) {
                Reject(item, why);
                return;
            }
            if (Cfg.MaxCashRiskPerTrade > 0) {
                if (sl <= 0) {
                    Reject(item, "it has no s/l, so its risk can't be checked against MaxCashRiskPerTrade");
                    return;
                }
                double risk = lots * LossPerLot(symbol, entry, sl);
                if (risk > Cfg.MaxCashRiskPerTrade) {
                    Reject(item, $"it would risk {DoubleToString(risk, 2)} at the s/l (MaxCashRiskPerTrade is {DoubleToString(Cfg.MaxCashRiskPerTrade, 2)})");
                    return;
                }
            }

            TradeResult result = PlaceOrder(symbol, orderType, lots, entry, sl, tp, expiration, CopyComment(item), item.id);
            if (!result.Ok) {
                Reject(item, "the order failed: " + result.Error);
                return;
            }

            long ticket = result.Ticket;
            SetDone(item.id);
            SetRecord("ivol", item.id, lots);
            SetRecord("map", (ulong)ticket, item.id);
            if (linked) SetRecord("lim", (ulong)ticket, 1);
            if (senderSL > 0) SaveBuffer(item.id, slBuffer, senderSL);
            if (senderTP > 0) SaveTPBuffer(item.id, tpBuffer, senderTP);
            ClearAttempts(key);

            double fillPrice = (isMarketOrder && result.Price > 0) ? result.Price : entry;
            Log($"Copied sender trade {id} as #{IntegerToString(ticket)}: {TypeName(orderType)} {DoubleToString(lots, 2)} lots {symbol} @ {PriceText(symbol, fillPrice)}, "
                + $"s/l {PriceText(symbol, sl)} (sender {PriceText(symbol, senderSL)}), t/p {PriceText(symbol, tp)} (sender {PriceText(symbol, senderTP)})");

            // ImmediateCloseOnSlippagePips and TrimLotsAfterSlippage: compare the fill with the price
            // quoted when the order was sent, which the lots were worked out from
            double slipped = isMarketOrder ? (isBuy ? fillPrice - entry : entry - fillPrice) : 0;
            bool closeNow = (Cfg.ImmediateCloseOnSlippagePips > 0 && slipped > Cfg.ImmediateCloseOnSlippagePips * pip);
            if (Cfg.TrimLotsAfterSlippage && !closeNow && slipped > tick.Point / 2) {
                lots = TrimToRisk(item, ticket, symbol, lots, entry, fillPrice, sl);
            }

            var info = new AlertInfo {
                ticket = ticket,
                positionId = ticket,
                symbol = symbol,
                type = orderType,
                lots = lots,
                openTime = B.TimeCurrent,
                openPrice = fillPrice,
                sl = sl,
                tp = tp,
                comment = CopyComment(item),
            };
            if (Cfg.NewOrders_AlertOnScreen) B.Alert(FillTemplate(Cfg.OrderOpen_ScreenAlertText, info));
            if (Cfg.NewOrders_AlertByEmail) SendMail(FillTemplate(Cfg.OrderOpen_EmailSubjectLine, info), FillTemplate(Cfg.OrderOpen_EmailBody, info));

            if (closeNow) {
                var copy = new ReceiverCopy { ticket = ticket, isPending = false, symbol = symbol };
                CloseCopy(copy, $"it filled {DoubleToString(slipped / pip, 1)} pips worse than expected (ImmediateCloseOnSlippagePips is {DoubleToString(Cfg.ImmediateCloseOnSlippagePips, 1)})");
            }
        }

        // Reasons not to copy a new trade, or "" to go ahead
        private string CheckEntryFilters(SenderItem item, string symbol, int type)
        {
            if (!Text.PassesFilterList(symbol, glPermittedSymbols, glPermittedExclude)) return symbol + " isn't allowed by PermittedSymbols";
            if (Cfg.BuySellOnly == ENUM_BUY_SELL.BUYSELL_BUYS_ONLY && !IsBuyType(type)) return "BuySellOnly allows buys only";
            if (Cfg.BuySellOnly == ENUM_BUY_SELL.BUYSELL_SELLS_ONLY && IsBuyType(type)) return "BuySellOnly allows sells only";
            if (!IsTradingTime()) return "it's outside the trading times";

            double senderLots = Math.Max(item.initialVolume, item.volume);
            if (Cfg.MinSenderLotSize > 0 && senderLots < Cfg.MinSenderLotSize) return $"the sender's {DoubleToString(senderLots, 2)} lots is below MinSenderLotSize";
            if (Cfg.MaxSenderLotSize > 0 && senderLots > Cfg.MaxSenderLotSize) return $"the sender's {DoubleToString(senderLots, 2)} lots is above MaxSenderLotSize";

            if (Cfg.MaxSignalAgeSeconds > 0) {
                long age = item.signalAge + (B.TimeGMT - glSnapTime);
                if (age > Cfg.MaxSignalAgeSeconds) return $"the sender offered it {age} seconds ago (MaxSignalAgeSeconds is {Cfg.MaxSignalAgeSeconds})";
            }

            if (Cfg.CheckForExistingPosition != ENUM_EXISTING_CHECK.EXISTING_OFF && HasExistingTrade(symbol, type)) return "there's already a trade on " + symbol + " (CheckForExistingPosition)";

            if (Cfg.MaxOpenOrders_Total > 0 && CountOpenOrders(false) + 1 > Cfg.MaxOpenOrders_Total) return "MaxOpenOrders_Total reached";
            if (Cfg.MaxOpenOrders_FromCopier > 0 && CountOpenOrders(true) + 1 > Cfg.MaxOpenOrders_FromCopier) return "MaxOpenOrders_FromCopier reached";
            if (Cfg.MaxTradesPerDay_Total > 0 && CountTradesToday(false) >= Cfg.MaxTradesPerDay_Total) return "MaxTradesPerDay_Total reached";
            if (Cfg.MaxTradesPerDay_FromCopier > 0 && CountTradesToday(true) >= Cfg.MaxTradesPerDay_FromCopier) return "MaxTradesPerDay_FromCopier reached";
            if (Cfg.MaxLosingTradesPerDay_Total > 0 && CountLosingTradesToday(false) >= Cfg.MaxLosingTradesPerDay_Total) return "MaxLosingTradesPerDay_Total reached";
            if (Cfg.MaxLosingTradesPerDay_FromCopier > 0 && CountLosingTradesToday(true) >= Cfg.MaxLosingTradesPerDay_FromCopier) return "MaxLosingTradesPerDay_FromCopier reached";
            return "";
        }

        private bool HasExistingTrade(string symbol, int type)
        {
            bool isBuy = IsBuyType(type);

            foreach (BrokerPosition position in B.Positions()) {
                if (position.Symbol != symbol) continue;
                if (Cfg.CheckForExistingPosition == ENUM_EXISTING_CHECK.EXISTING_ANY) return true;
                if ((position.Type == ORDER_TYPE_BUY) == isBuy) return true;
            }

            foreach (BrokerOrder order in B.Orders()) {
                if (order.Symbol != symbol) continue;
                if (order.Type < ORDER_TYPE_BUY_LIMIT || order.Type > ORDER_TYPE_SELL_STOP) continue;
                if (Cfg.CheckForExistingPosition == ENUM_EXISTING_CHECK.EXISTING_ANY) return true;
                if (IsBuyType(order.Type) == isBuy) return true;
            }
            return false;
        }

        private string CopyComment(SenderItem item)
        {
            if (Cfg.UseCustomOrderComment != "") return Left(Cfg.UseCustomOrderComment, 31);
            if (Cfg.UseOriginalOrderComments && item.comment != "") return Left(item.comment, 31);
            return TR_COMMENT_PREFIX + IdToString(item.id);
        }

        private static string Left(string value, int length)
        {
            return value.Length <= length ? value : value.Substring(0, length);
        }

        // Places a market or pending order, retrying market orders after timeouts
        private TradeResult PlaceOrder(string symbol, int orderType, double lots, double price, double sl, double tp, long expiration, string comment, ulong senderId)
        {
            bool isMarket = (orderType == ORDER_TYPE_BUY || orderType == ORDER_TYPE_SELL);

            int attempts = isMarket ? 1 + Math.Max(0, Cfg.OrderRetries) : 1;
            TradeResult result = new TradeResult { Error = "not sent" };
            for (int attempt = 0; attempt < attempts; attempt++) {
                if (isMarket) {
                    result = B.OpenMarket(symbol, orderType, lots, sl, tp, comment, glMagic, senderId, Math.Max(0, Cfg.MarketOrderSlippageParameter));
                } else {
                    result = B.PlacePending(symbol, orderType, lots, price, sl, tp, expiration, comment, glMagic, senderId);
                }

                if (result.Ok || !result.Retryable) return result;
                B.Sleep(100);
            }
            return result;
        }

        // Marks a sender trade as not to be copied, and reports why
        private void Reject(SenderItem item, string reason)
        {
            SetDone(item.id);

            string message = $"Not copying sender trade {IdToString(item.id)} ({TypeName(item.type)} {item.symbol}): {reason}";
            Log(message);
            if (Cfg.RejectedOrders_AlertOnScreen) B.Alert("TradeRelay Receiver: " + message);
            if (Cfg.RejectedOrders_AlertByEmail) SendMail($"TradeRelay: trade not copied on a/c {B.Login}", message);
        }
    }
}
