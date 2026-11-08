using System;
using System.Collections.Generic;
using System.Linq;
using static TradeRelay.Mql;
using static TradeRelay.Protocol;

namespace TradeRelay
{
    public sealed partial class Receiver
    {
        /* *************************************************************************************
        Reading the sender's snapshot
        ************************************************************************************* */

        private bool ReadSnapshot()
        {
            if (!ReadCommonText(SnapshotFile(Cfg.Channel), out string content) || content == "") return false;

            glSnapSymbols.Clear();
            glSnapItems.Clear();
            long headerSequence = -1, endSequence = -2;

            foreach (string raw in content.Split('\n')) {
                string line = raw.TrimEnd();
                if (line == "") continue;

                string[] f = line.Split('|');
                int ct = f.Length;

                if (f[0] == "HDR" && ct >= 11) {
                    if (StringToInteger(f[1]) != TR_PROTOCOL_VERSION) {
                        LogOnce("version", "The sender uses a different TradeRelay version; update the EAs and this cBot together");
                        return false;
                    }
                    if (!string.Equals(f[2], Cfg.Channel, StringComparison.OrdinalIgnoreCase)) return false;
                    headerSequence = StringToInteger(f[3]);
                    glSnapTime = StringToInteger(f[4]);
                    glSnapReady = (f[5] == "1");
                    glSnapLogin = StringToInteger(f[6]);
                    glSnapBalance = StringToDouble(f[7]);
                    glSnapEquity = StringToDouble(f[8]);
                    glSnapCurrency = f[9];
                    glSnapAtMarket = (f[10] == "1");

                } else if (f[0] == "SYM" && ct >= 6) {
                    glSnapSymbols.Add(new SenderSymbol {
                        name = f[1],
                        profitCurrency = f[2],
                        spread = StringToDouble(f[3]),
                        commissionDistance = StringToDouble(f[4]),
                        contractSize = StringToDouble(f[5]),
                    });

                } else if (f[0] == "ITEM" && ct >= 12) {
                    glSnapItems.Add(new SenderItem {
                        id = (ulong)StringToInteger(f[1]),
                        symbol = f[2],
                        type = (int)StringToInteger(f[3]),
                        volume = StringToDouble(f[4]),
                        initialVolume = StringToDouble(f[5]),
                        price = StringToDouble(f[6]),
                        sl = StringToDouble(f[7]),
                        tp = StringToDouble(f[8]),
                        signalAge = StringToInteger(f[9]),
                        expirySeconds = StringToInteger(f[10]),
                        comment = f[11].Length >= 2 ? f[11].Substring(2) : "",
                    });

                } else if (f[0] == "END" && ct >= 2) {
                    endSequence = StringToInteger(f[1]);
                }
            }

            // A complete snapshot has matching header and end records
            if (headerSequence < 0 || headerSequence != endSequence) return false;
            glSnapSequence = headerSequence;
            return true;
        }

        private int FindSenderItem(ulong id)
        {
            for (int i = 0; i < glSnapItems.Count; i++) {
                if (glSnapItems[i].id == id) return i;
            }
            return -1;
        }

        private int FindSenderSymbol(string name)
        {
            for (int i = 0; i < glSnapSymbols.Count; i++) {
                if (glSnapSymbols[i].name == name) return i;
            }
            return -1;
        }


        /* *************************************************************************************
        This account's copies
        ************************************************************************************* */

        private bool CanTrade(ref string reason)
        {
            if (!B.Connected) {reason = "cTrader isn't connected to the broker"; return false;}
            if (!B.Hedging)   {reason = "the receiver needs a hedging account"; return false;}
            return true;
        }

        private void CollectCopies()
        {
            glCopies.Clear();

            foreach (BrokerPosition position in B.Positions()) {
                if (position.Magic != glMagic) continue;

                ulong senderId = SenderIdFromComment(position.Comment);
                if (senderId == 0) senderId = position.SenderId;
                if (senderId == 0) senderId = MappedSenderId(position.Ticket);
                if (senderId == 0) {
                    LogOnce("unknown" + IntegerToString(position.Ticket), "Position #" + IntegerToString(position.Ticket) + " has this receiver's label but no sender ID; leaving it alone");
                    continue;
                }

                glCopies.Add(new ReceiverCopy {
                    ticket = position.Ticket,
                    positionId = position.Ticket,
                    senderId = senderId,
                    isPending = false,
                    type = position.Type,
                    symbol = position.Symbol,
                    volume = position.Volume,
                    price = position.OpenPrice,
                    sl = position.SL,
                    tp = position.TP,
                    openTime = position.OpenTime,
                    comment = position.Comment,
                    profit = position.Profit,
                });
            }

            foreach (BrokerOrder order in B.Orders()) {
                if (order.Magic != glMagic) continue;
                if (order.Type < ORDER_TYPE_BUY_LIMIT || order.Type > ORDER_TYPE_SELL_STOP) continue;

                ulong senderId = SenderIdFromComment(order.Comment);
                if (senderId == 0) senderId = order.SenderId;
                if (senderId == 0) senderId = MappedSenderId(order.Ticket);
                if (senderId == 0) continue;

                glCopies.Add(new ReceiverCopy {
                    ticket = order.Ticket,
                    senderId = senderId,
                    isPending = true,
                    isLinkedOrder = RecordExists("lim", (ulong)order.Ticket),
                    type = order.Type,
                    symbol = order.Symbol,
                    volume = order.Volume,
                    price = order.Price,
                    sl = order.SL,
                    tp = order.TP,
                    openTime = order.SetupTime,
                    comment = order.Comment,
                });
            }
        }

        private bool HasCopy(ulong senderId)
        {
            return glCopies.Any(copy => copy.senderId == senderId);
        }

        private bool HasCopyTicket(long ticket)
        {
            return glCopies.Any(copy => copy.ticket == ticket);
        }

        private static ulong SenderIdFromComment(string comment)
        {
            if (!comment.StartsWith(TR_COMMENT_PREFIX, StringComparison.Ordinal)) return 0;
            return (ulong)StringToInteger(comment.Substring(TR_COMMENT_PREFIX.Length));
        }

        // Copies which have disappeared since the last pass have closed (or been deleted)
        private void DetectClosedCopies()
        {
            if (glHavePrevCopies) {
                foreach (ReceiverCopy previous in glPrevCopies) {
                    if (!HasCopyTicket(previous.ticket)) OnCopyClosed(previous);
                }
            }

            glPrevCopies.Clear();
            foreach (ReceiverCopy copy in glCopies) glPrevCopies.Add(copy.Clone());
            glHavePrevCopies = true;
        }

        private void OnCopyClosed(ReceiverCopy copy)
        {
            AlertInfo info = FillAlertInfo(copy);
            info.deleted = copy.isPending;
            info.closeTime = B.TimeCurrent;

            if (!copy.isPending && copy.positionId > 0) {
                double closedLots = 0;
                foreach (ClosedTrade trade in B.History(copy.openTime).Where(trade => trade.PositionId == copy.positionId).OrderBy(trade => trade.CloseTime)) {
                    info.profit += trade.GrossProfit;
                    info.swap += trade.Swap;
                    info.commission += trade.Commission;
                    info.closePrice = trade.ClosePrice;
                    info.closeTime = trade.CloseTime;
                    closedLots += trade.Volume;
                }
                info.lots = Math.Max(info.lots, closedLots);
            }

            Log(string.Format("{0} #{1} {2} {3} (sender trade {4}){5}", copy.isPending ? "Pending order" : "Position", IntegerToString(copy.ticket),
                              copy.symbol, copy.isPending ? "has gone" : "has closed", IdToString(copy.senderId),
                              copy.isPending ? "" : ", p/l " + DoubleToString(info.profit + info.swap + info.commission, 2)));
            if (Cfg.ClosedOrders_AlertOnScreen) B.Alert(FillTemplate(Cfg.OrderClose_ScreenAlertText, info));
            if (Cfg.ClosedOrders_AlertByEmail) SendMail(FillTemplate(Cfg.OrderClose_EmailSubjectLine, info), FillTemplate(Cfg.OrderClose_EmailBody, info));
        }


        /* *************************************************************************************
        Synchronising this account with the sender
        ************************************************************************************* */

        private void Synchronise()
        {
            // Manage the trades already copied
            foreach (ReceiverCopy copy in glCopies.ToList()) {
                if (IsIgnoredTicket(copy.ticket)) continue;

                int idx = FindSenderItem(copy.senderId);
                if (idx < 0) {
                    if (copy.isPending) {
                        CloseCopy(copy, "the sender's order has gone");
                    } else if (!Cfg.IgnoreAllExitSignals) {
                        CloseCopy(copy, "the sender's trade has closed");
                    }
                } else {
                    ManageCopy(copy, glSnapItems[idx]);
                }
            }

            // Copy new sender trades. A "done" record means this sender trade has already been
            // copied (or deliberately skipped), so a copy which has since closed on this
            // account, e.g. at its s/l, is not opened again.
            foreach (SenderItem item in glSnapItems.ToList()) {
                if (HasCopy(item.id)) continue;
                if (IsDone(item.id)) continue;

                // Connected in the app to copy only new trades: leave what the sender offered before that
                if (glAppLinkedAt > 0 && item.signalAge >= 0 && glSnapTime - item.signalAge < glAppLinkedAt) {
                    SetDone(item.id);
                    Log("Not copying sender trade " + IdToString(item.id) + ": it was open before this receiver was connected in the app");
                    continue;
                }
                OpenCopy(item);
            }

            if (B.TimeLocal - glLastCleanup >= 60) {
                CleanUp();
                glLastCleanup = B.TimeLocal;
            }
        }

        private static int InvertType(int type)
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
        private int CopyType(int senderType)
        {
            return Cfg.InvertTrades ? InvertType(senderType) : senderType;
        }

        private void ManageCopy(ReceiverCopy copy, SenderItem item)
        {
            bool senderIsPosition = (item.type == ORDER_TYPE_BUY || item.type == ORDER_TYPE_SELL);
            int expectedType = CopyType(item.type);

            if (!copy.isPending) {
                if (senderIsPosition && expectedType != copy.type) {
                    if (!Cfg.IgnoreAllExitSignals) CloseCopy(copy, "the sender's position changed direction");
                    return;
                }
                if (senderIsPosition) {
                    SyncPartialClose(copy, item);
                } else if (Cfg.RequireSenderFillWithinMinutes > 0 && B.TimeCurrent - copy.openTime >= Cfg.RequireSenderFillWithinMinutes * 60L) {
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

        private void CloseCopy(ReceiverCopy copy, string reason)
        {
            string key = "c" + IntegerToString(copy.ticket);
            if (!CanAttempt(key)) return;

            TradeResult result = copy.isPending ? B.DeleteOrder(copy.ticket) : B.ClosePosition(copy.ticket, Math.Max(0, Cfg.MarketOrderSlippageParameter));

            string what = (copy.isPending ? "pending order #" : "position #") + IntegerToString(copy.ticket);
            if (result.Ok) {
                ClearAttempts(key);
                Log("Closing " + what + " because " + reason);
            } else {
                RecordFailure(key, 1000);
                Problem("close" + IntegerToString(copy.ticket), "Couldn't close " + what + " (" + reason + "): " + result.Error);
            }
        }

        private void CloseAllCopies()
        {
            foreach (ReceiverCopy copy in glCopies.ToList()) {
                if (!IsIgnoredTicket(copy.ticket)) CloseCopy(copy, "trading has stopped: " + glHaltReason);
            }
        }

        // Closes the same fraction of this position as the sender has closed of its own
        private void SyncPartialClose(ReceiverCopy copy, SenderItem item)
        {
            if (Cfg.IgnoreAllExitSignals) return;
            if (item.initialVolume <= 0 || item.volume >= item.initialVolume - 0.00000001) return;

            if (Cfg.PreventPartialExits) {
                CloseCopy(copy, "the sender partially closed its trade (PreventPartialExits)");
                return;
            }
            if (Cfg.IgnorePartialExits) return;

            SymbolInfo info = Sym(copy.symbol);
            double step = info.VolumeStep;
            double minLots = info.VolumeMin;
            double initial = GetReceiverInitialVolume(copy, item.id);
            if (step <= 0 || initial <= 0) return;

            // Keep at least the minimum lot size until the sender closes the rest
            double target = Math.Round(initial * item.volume / item.initialVolume / step, MidpointRounding.AwayFromZero) * step;
            if (target < minLots) target = minLots;

            double toClose = NormalizeDouble(Math.Round((copy.volume - target) / step, MidpointRounding.AwayFromZero) * step, 8);
            if (toClose < step / 2) return;

            string key = "p" + IntegerToString(copy.ticket);
            if (!CanAttempt(key)) return;

            TradeResult result = B.ClosePositionPartial(copy.ticket, toClose, Math.Max(0, Cfg.MarketOrderSlippageParameter));
            if (result.Ok) {
                ClearAttempts(key);
                Log($"Partially closed {DoubleToString(toClose, 2)} lots of #{IntegerToString(copy.ticket)} to match the sender");
            } else {
                RecordFailure(key, 1000);
                Problem("partial" + IntegerToString(copy.ticket), "Couldn't partially close #" + IntegerToString(copy.ticket) + ": " + result.Error);
            }
        }

        // Lots this account originally opened for the sender trade: recorded when the
        // copy was placed, else what's open plus what has been closed of the position
        private double GetReceiverInitialVolume(ReceiverCopy copy, ulong senderId)
        {
            if (TryGetRecord("ivol", senderId, out double recorded)) return recorded;

            double initial = 0;
            if (copy.positionId > 0) {
                initial = copy.volume + B.History(copy.openTime).Where(trade => trade.PositionId == copy.positionId).Sum(trade => trade.Volume);
            }

            // Unknown: better to skip the partial close than to close the wrong amount
            if (initial < copy.volume) return 0;
            return initial;
        }

        // Mirrors the sender's s/l (with the cost buffer and limits), t/p and pending entry price
        private void SyncStops(ReceiverCopy copy, SenderItem item)
        {
            if (!Cfg.MirrorSLandTPChanges) return;

            double price = copy.price;
            if (copy.isPending && !copy.isLinkedOrder) price = NormalisePrice(copy.symbol, item.price);

            double senderSL = Cfg.InvertTrades ? item.tp : item.sl;
            double senderTP = Cfg.InvertTrades ? item.sl : item.tp;

            double sl = copy.sl;
            if (Cfg.TrailingStopPips <= 0 && Cfg.FixedSLPips <= 0) {
                sl = ClampSL(copy.symbol, copy.type, price, DesiredSL(item.id, item.symbol, copy.symbol, copy.type, senderSL));
            }
            double tp = copy.tp;
            if (Cfg.FixedTPPips <= 0) tp = ClampTP(copy.symbol, copy.type, price, DesiredTP(item.id, item.symbol, copy.symbol, copy.type, senderTP, price));

            if (IsSamePrice(copy.symbol, sl, copy.sl) && IsSamePrice(copy.symbol, tp, copy.tp) && IsSamePrice(copy.symbol, price, copy.price)) return;

            string key = "m" + IntegerToString(copy.ticket);
            if (!CanAttempt(key)) return;

            TradeResult result = copy.isPending ? B.ModifyOrder(copy.ticket, price, sl, tp) : B.ModifyPosition(copy.ticket, sl, tp);

            if (result.Ok) {
                ClearAttempts(key);
                Log($"Updated #{IntegerToString(copy.ticket)}: s/l {PriceText(copy.symbol, sl)}, t/p {PriceText(copy.symbol, tp)}"
                    + (copy.isPending ? ", entry " + PriceText(copy.symbol, price) : ""));
            } else {
                RecordFailure(key, 2000);
                Problem("modify" + IntegerToString(copy.ticket), "Couldn't update #" + IntegerToString(copy.ticket) + ": " + result.Error);
            }
        }

        // The sender's pending order has filled but this account's hasn't: replace it with a
        // market order, subject to the usual slippage settings
        private void ConvertPendingToMarket(ReceiverCopy copy, SenderItem item)
        {
            string key = "x" + IntegerToString(copy.ticket);
            if (!CanAttempt(key)) return;

            if (!B.DeleteOrder(copy.ticket).Ok) {
                RecordFailure(key, 1000);
                return;
            }

            Log("The sender's pending order " + IdToString(item.id) + " has filled; replacing pending order #" + IntegerToString(copy.ticket) + " with a market order");
            ClearDone(item.id);
            OpenCopy(item);
        }

        // Classic trailing stop. Moves in steps of a tenth of the distance (at least a pip),
        // at most once a second, to avoid flooding the broker with modifications.
        private void ApplyTrailingStops()
        {
            if (Cfg.TrailingStopPips <= 0) return;

            foreach (ReceiverCopy copy in glCopies) {
                if (copy.isPending || IsIgnoredTicket(copy.ticket)) continue;

                string symbol = copy.symbol;
                SymbolInfo info = Sym(symbol);
                if (info.Bid <= 0) continue;

                double pip = Pip(symbol);
                double distance = Cfg.TrailingStopPips * pip;
                double step = Math.Max(pip, distance / 10);
                bool isBuy = (copy.type == ORDER_TYPE_BUY);
                double sl = NormalisePrice(symbol, isBuy ? info.Bid - distance : info.Ask + distance);
                double current = copy.sl;

                bool better = (current <= 0) || (isBuy ? sl >= current + step : sl <= current - step);
                if (!better) continue;

                string key = "t" + IntegerToString(copy.ticket);
                if (!CanAttempt(key)) continue;

                TradeResult result = B.ModifyPosition(copy.ticket, sl, copy.tp);
                if (result.Ok) {
                    copy.sl = sl;   // so that a t/p update later in this pass keeps the new s/l
                    Throttle(key, 1000);
                } else {
                    RecordFailure(key, 2000);
                    Problem("trail" + IntegerToString(copy.ticket), "Couldn't move the trailing stop on #" + IntegerToString(copy.ticket) + ": " + result.Error);
                }
            }
        }
    }
}
