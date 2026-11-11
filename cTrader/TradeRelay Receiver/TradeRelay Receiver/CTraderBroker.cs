/* *************************************************************************************
The receiver's view of the account (IBroker), over cTrader's API.

cTrader counts volume in units and gives the value of a tick per unit, where the
receiver works in lots, as MT5 does: they're converted here. Its market orders take a
s/l and t/p only as distances, so a copy's exact prices are set straight after it fills.
************************************************************************************* */

using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading;
using cAlgo.API;
using cAlgo.API.Internals;
using TradeRelay;
using static TradeRelay.Mql;
using SymbolInfo = TradeRelay.SymbolInfo;
using TradeResult = TradeRelay.TradeResult;

namespace cAlgo.Robots
{
    internal sealed class CTraderBroker : IBroker
    {
        private readonly Robot robot;
        private readonly Dictionary<string, Symbol> symbols = new Dictionary<string, Symbol>();

        public CTraderBroker(Robot robot)
        {
            this.robot = robot;
            CommonFolder = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "MetaQuotes", "Terminal", "Common", "Files");
        }

        private static long Unix(DateTime time) => new DateTimeOffset(DateTime.SpecifyKind(time, DateTimeKind.Utc)).ToUnixTimeSeconds();

        private static DateTime FromUnix(long time) => DateTimeOffset.FromUnixTimeSeconds(time).UtcDateTime;

        // A copy's label: TR<magic>|<sender id>
        internal static string Label(long magic, ulong senderId) => "TR" + magic + "|" + senderId;

        internal static void ParseLabel(string label, out long magic, out ulong senderId)
        {
            magic = 0;
            senderId = 0;
            if (label == null || !label.StartsWith("TR", StringComparison.Ordinal)) return;

            string rest = label.Substring(2);
            int bar = rest.IndexOf('|');
            if (!long.TryParse(bar >= 0 ? rest.Substring(0, bar) : rest, out magic)) magic = 0;
            if (bar >= 0 && !ulong.TryParse(rest.Substring(bar + 1), out senderId)) senderId = 0;
        }

        // Time
        public long TimeGMT => DateTimeOffset.UtcNow.ToUnixTimeSeconds();
        public long TimeCurrent => Unix(robot.Server.TimeInUtc);
        public long TimeBroker => TimeCurrent + (long)robot.Application.UserTimeOffset.TotalSeconds;
        public long TimeLocal => Unix(DateTime.Now);
        public ulong TickCount => (ulong)Environment.TickCount64;
        public void Sleep(int milliseconds) => Thread.Sleep(milliseconds);

        public void SetTimer(int milliseconds)
        {
            robot.Timer.Stop();
            robot.Timer.Start(TimeSpan.FromMilliseconds(milliseconds));
        }

        // The account
        public long Login => robot.Account.Number;
        public string Server => "cTrader-" + robot.Account.BrokerName;
        public string Company => robot.Account.BrokerName ?? "";
        public string Name => robot.Account.UserNickName ?? "";
        public string Currency => robot.Account.Asset?.Name ?? "";
        public double Balance => robot.Account.Balance;
        public double Equity => robot.Account.Equity;
        public double Margin => robot.Account.Margin;
        public double FreeMargin => robot.Account.FreeMargin;
        public bool IsLive => robot.Account.IsLive;
        public bool Hedging => robot.Account.AccountType == AccountType.Hedged;
        public bool Connected => robot.Server.IsConnected;
        public string CommonFolder { get; }

        public IReadOnlyList<BrokerPosition> Positions()
        {
            var result = new List<BrokerPosition>();
            foreach (Position position in robot.Positions) {
                ParseLabel(position.Label, out long magic, out ulong senderId);
                result.Add(new BrokerPosition {
                    Ticket = position.Id,
                    Magic = magic,
                    SenderId = senderId,
                    Comment = position.Comment ?? "",
                    Symbol = position.SymbolName,
                    Type = position.TradeType == TradeType.Buy ? ORDER_TYPE_BUY : ORDER_TYPE_SELL,
                    Volume = position.Quantity,
                    OpenPrice = position.EntryPrice,
                    SL = position.StopLoss ?? 0,
                    TP = position.TakeProfit ?? 0,
                    OpenTime = Unix(position.EntryTime),
                    Profit = position.GrossProfit + position.Swap,
                });
            }
            return result;
        }

        private static int OrderType(PendingOrder order)
        {
            bool buy = order.TradeType == TradeType.Buy;
            if (order.OrderType == PendingOrderType.Limit) return buy ? ORDER_TYPE_BUY_LIMIT : ORDER_TYPE_SELL_LIMIT;
            if (order.OrderType == PendingOrderType.Stop) return buy ? ORDER_TYPE_BUY_STOP : ORDER_TYPE_SELL_STOP;
            return -1;
        }

        public IReadOnlyList<BrokerOrder> Orders()
        {
            var result = new List<BrokerOrder>();
            foreach (PendingOrder order in robot.PendingOrders) {
                ParseLabel(order.Label, out long magic, out ulong senderId);
                result.Add(new BrokerOrder {
                    Ticket = order.Id,
                    Magic = magic,
                    SenderId = senderId,
                    Comment = order.Comment ?? "",
                    Symbol = order.SymbolName,
                    Type = OrderType(order),
                    Volume = order.Quantity,
                    Price = order.TargetPrice,
                    SL = order.StopLoss ?? 0,
                    TP = order.TakeProfit ?? 0,
                    SetupTime = Unix(order.SubmittedTime),
                    Expiration = order.ExpirationTime.HasValue ? Unix(order.ExpirationTime.Value) : 0,
                });
            }
            return result;
        }

        public IReadOnlyList<ClosedTrade> History(long fromTime)
        {
            var result = new List<ClosedTrade>();
            DateTime from = FromUnix(Math.Max(0, fromTime));
            foreach (HistoricalTrade trade in robot.History) {
                if (trade.ClosingTime < from) continue;
                ParseLabel(trade.Label, out long magic, out ulong unused);
                result.Add(new ClosedTrade {
                    PositionId = trade.PositionId,
                    Magic = magic,
                    Comment = trade.Comment ?? "",
                    Symbol = trade.SymbolName,
                    Type = trade.TradeType == TradeType.Buy ? ORDER_TYPE_BUY : ORDER_TYPE_SELL,
                    Volume = trade.Quantity,
                    EntryPrice = trade.EntryPrice,
                    ClosePrice = trade.ClosingPrice,
                    EntryTime = Unix(trade.EntryTime),
                    CloseTime = Unix(trade.ClosingTime),
                    GrossProfit = trade.GrossProfit,
                    Swap = trade.Swap,
                    Commission = trade.Commissions,
                });
            }
            return result;
        }

        private Symbol FindSymbol(string name)
        {
            if (string.IsNullOrEmpty(name)) return null;
            if (symbols.TryGetValue(name, out Symbol symbol)) return symbol;
            symbol = robot.Symbols.Exists(name) ? robot.Symbols.GetSymbol(name) : null;
            if (symbol != null) symbols[name] = symbol;
            return symbol;
        }

        public SymbolInfo GetSymbol(string name)
        {
            Symbol symbol = FindSymbol(name);
            if (symbol == null) return null;

            return new SymbolInfo {
                Name = symbol.Name,
                Digits = symbol.Digits,
                Point = Math.Pow(10, -symbol.Digits),
                TickSize = symbol.TickSize,
                TickValue = symbol.TickValue * symbol.LotSize,   // cTrader's is for one unit
                ContractSize = symbol.LotSize,
                VolumeMin = symbol.VolumeInUnitsToQuantity(symbol.VolumeInUnitsMin),
                VolumeStep = symbol.VolumeInUnitsToQuantity(symbol.VolumeInUnitsStep),
                VolumeMax = symbol.VolumeInUnitsToQuantity(symbol.VolumeInUnitsMax),
                Bid = symbol.Bid,
                Ask = symbol.Ask,
                ProfitCurrency = symbol.QuoteAsset?.Name ?? "",
                TradingDisabled = symbol.TradingMode != SymbolTradingMode.FullAccess,
            };
        }

        public IEnumerable<string> SymbolNames()
        {
            for (int i = 0; i < robot.Symbols.Count; i++) yield return robot.Symbols[i];
        }

        // cTrader charges its commission on opening and again on closing, so a round turn is
        // twice the rate it states, applied to 1.00 lot. Its minimum commission per trade is left
        // out, as it only matters for small trades.
        public double StatedCommissionPerLot(string name, out string basis)
        {
            basis = "";
            Symbol symbol = FindSymbol(name);
            if (symbol == null) return 0;

            try {
                double rate = symbol.Commission;
                if (rate <= 0 || symbol.QuoteAsset == null || robot.Account.Asset == null) return 0;

                string account = robot.Account.Asset.Name;
                string quote = symbol.QuoteAsset.Name;
                double price = (symbol.Bid + symbol.Ask) / 2;
                double lotValue = symbol.LotSize * price;   // in the quote currency
                double eachWay;                             // in the account currency
                switch (symbol.CommissionType) {
                    case SymbolCommissionType.UsdPerMillionUsdVolume:
                        eachWay = robot.AssetConverter.Convert(rate * robot.AssetConverter.Convert(lotValue, quote, "USD") / 1000000, "USD", account);
                        basis = $"{DoubleToString(rate, 2)} USD per million USD traded, each way";
                        break;
                    case SymbolCommissionType.UsdPerOneLot:
                        eachWay = robot.AssetConverter.Convert(rate, "USD", account);
                        basis = $"{DoubleToString(rate, 2)} USD a lot, each way";
                        break;
                    case SymbolCommissionType.PercentageOfTradingVolume:
                        eachWay = robot.AssetConverter.Convert(lotValue * rate / 100, quote, account);
                        basis = $"{DoubleToString(rate, 4)}% of the value traded, each way";
                        break;
                    case SymbolCommissionType.QuoteCurrencyPerOneLot:
                        eachWay = robot.AssetConverter.Convert(rate, quote, account);
                        basis = $"{DoubleToString(rate, 2)} {quote} a lot, each way";
                        break;
                    default:
                        return 0;
                }
                return (eachWay > 0 && !double.IsInfinity(eachWay)) ? 2 * eachWay : 0;
            } catch (Exception e) {
                basis = e.Message;
                return 0;
            }
        }

        private static TradeResult Failed(string error, bool retryable = false) => new TradeResult { Ok = false, Error = error, Retryable = retryable };

        private static TradeResult Failed(cAlgo.API.TradeResult result)
        {
            ErrorCode? error = result.Error;
            return Failed(error.HasValue ? error.Value.ToString() : "the order failed", error == ErrorCode.Timeout);
        }

        private static double Units(Symbol symbol, double lots) => symbol.NormalizeVolumeInUnits(symbol.QuantityToVolumeInUnits(lots), RoundingMode.ToNearest);

        private static bool Differs(Symbol symbol, double? actual, double wanted)
        {
            return Math.Abs((actual ?? 0) - wanted) >= Math.Pow(10, -symbol.Digits) / 2;
        }

        public TradeResult OpenMarket(string name, int type, double lots, double sl, double tp, string comment, long magic, ulong senderId, int slippagePoints)
        {
            Symbol symbol = FindSymbol(name);
            if (symbol == null) return Failed("no such symbol");

            TradeType tradeType = (type == ORDER_TYPE_BUY) ? TradeType.Buy : TradeType.Sell;
            bool isBuy = tradeType == TradeType.Buy;
            double price = isBuy ? symbol.Ask : symbol.Bid;

            // As distances from the price now; corrected to the exact prices once it has filled
            double? slPips = (sl > 0 && (isBuy ? sl < price : sl > price)) ? Math.Abs(price - sl) / symbol.PipSize : (double?)null;
            double? tpPips = (tp > 0 && (isBuy ? tp > price : tp < price)) ? Math.Abs(tp - price) / symbol.PipSize : (double?)null;

            string label = Label(magic, senderId);
            cAlgo.API.TradeResult result;
            if (slippagePoints > 0 && slippagePoints < 9999) {
                double rangePips = slippagePoints * Math.Pow(10, -symbol.Digits) / symbol.PipSize;
                result = robot.ExecuteMarketRangeOrder(tradeType, name, Units(symbol, lots), rangePips, price, label, slPips, tpPips, comment);
            } else {
                result = robot.ExecuteMarketOrder(tradeType, name, Units(symbol, lots), label, slPips, tpPips, comment);
            }
            if (!result.IsSuccessful || result.Position == null) return Failed(result);

            Position position = result.Position;
            if ((sl > 0 || tp > 0) && (Differs(symbol, position.StopLoss, sl) || Differs(symbol, position.TakeProfit, tp))) {
                cAlgo.API.TradeResult modified = robot.ModifyPosition(position, sl > 0 ? sl : (double?)null, tp > 0 ? tp : (double?)null, ProtectionType.Absolute);
                if (!modified.IsSuccessful) Print($"Couldn't set the exact s/l and t/p on #{position.Id}: {modified.Error}");
            }
            return new TradeResult { Ok = true, Ticket = position.Id, Price = position.EntryPrice };
        }

        public TradeResult PlacePending(string name, int type, double lots, double price, double sl, double tp, long expiration, string comment, long magic, ulong senderId)
        {
            Symbol symbol = FindSymbol(name);
            if (symbol == null) return Failed("no such symbol");

            TradeType tradeType = IsBuyType(type) ? TradeType.Buy : TradeType.Sell;
            DateTime? expiry = expiration > 0 ? FromUnix(expiration) : (DateTime?)null;
            double? stopLoss = sl > 0 ? sl : (double?)null;
            double? takeProfit = tp > 0 ? tp : (double?)null;
            string label = Label(magic, senderId);

            cAlgo.API.TradeResult result = (type == ORDER_TYPE_BUY_LIMIT || type == ORDER_TYPE_SELL_LIMIT)
                ? robot.PlaceLimitOrder(tradeType, name, Units(symbol, lots), price, label, stopLoss, takeProfit, ProtectionType.Absolute, expiry, comment)
                : robot.PlaceStopOrder(tradeType, name, Units(symbol, lots), price, label, stopLoss, takeProfit, ProtectionType.Absolute, expiry, comment);
            if (!result.IsSuccessful || result.PendingOrder == null) return Failed(result);
            return new TradeResult { Ok = true, Ticket = result.PendingOrder.Id };
        }

        private Position FindPosition(long ticket) => robot.Positions.FirstOrDefault(position => position.Id == ticket);

        private PendingOrder FindOrder(long ticket) => robot.PendingOrders.FirstOrDefault(order => order.Id == ticket);

        private static TradeResult Done(cAlgo.API.TradeResult result) => result.IsSuccessful ? new TradeResult { Ok = true } : Failed(result);

        public TradeResult ModifyPosition(long ticket, double sl, double tp)
        {
            Position position = FindPosition(ticket);
            if (position == null) return Failed("the position has gone");
            return Done(robot.ModifyPosition(position, sl > 0 ? sl : (double?)null, tp > 0 ? tp : (double?)null, ProtectionType.Absolute));
        }

        public TradeResult ModifyOrder(long ticket, double price, double sl, double tp)
        {
            PendingOrder order = FindOrder(ticket);
            if (order == null) return Failed("the order has gone");
            return Done(robot.ModifyPendingOrder(order, price, sl > 0 ? sl : (double?)null, tp > 0 ? tp : (double?)null, ProtectionType.Absolute, order.ExpirationTime));
        }

        public TradeResult ClosePosition(long ticket, int slippagePoints)
        {
            Position position = FindPosition(ticket);
            if (position == null) return Failed("the position has gone");
            return Done(robot.ClosePosition(position));
        }

        public TradeResult ClosePositionPartial(long ticket, double lots, int slippagePoints)
        {
            Position position = FindPosition(ticket);
            if (position == null) return Failed("the position has gone");
            return Done(robot.ClosePosition(position, Units(position.Symbol, lots)));
        }

        public TradeResult DeleteOrder(long ticket)
        {
            PendingOrder order = FindOrder(ticket);
            if (order == null) return Failed("the order has gone");
            return Done(robot.CancelPendingOrder(order));
        }

        public void Print(string message)
        {
            robot.Print("{0}", message);
        }

        public void Alert(string message)
        {
            Print(message);
            robot.Notifications.ShowPopup("TradeRelay Receiver", message, PopupNotificationState.Information);
        }

        public void SendMail(string address, string subject, string body)
        {
            try {
                robot.Notifications.SendEmail(address, address, subject, body);
            } catch (Exception e) {
                Print("Couldn't send the email alert: " + e.Message);
            }
        }
    }
}
