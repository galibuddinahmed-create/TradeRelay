// A simulated cTrader account for the tests: market orders fill at the price, pending
// orders fill when the price reaches them (as a new position with a new id, keeping the
// order's label and comment, as cTrader does), and s/l and t/p close positions.

namespace TradeRelay.Tests;

public sealed class FakeBroker : IBroker
{
    public long Now = 1_800_000_000;          // 2027-01-15 08:00 UTC
    public ulong Ticks = 10_000_000;
    public long BrokerOffsetSeconds = 2 * 3600;
    public int TimerMs;

    public FakeBroker(string commonFolder)
    {
        CommonFolder = commonFolder;
        AddSymbol("EURUSD", 5, 0.00001, 1.0, 100000, "USD", 1.10000, 1.10010);
        AddSymbol("XAUUSD", 2, 0.01, 1.0, 100, "USD", 2000.00, 2000.30);
    }

    public void Advance(double seconds)
    {
        Now += (long)seconds;
        Ticks += (ulong)(seconds * 1000);
    }

    public long TimeGMT => Now;
    public long TimeCurrent => Now;
    public long TimeBroker => Now + BrokerOffsetSeconds;
    public long TimeLocal => Now;
    public ulong TickCount => Ticks;
    public void Sleep(int milliseconds) => Ticks += (ulong)milliseconds;
    public void SetTimer(int milliseconds) => TimerMs = milliseconds;

    public long Login { get; set; } = 5001;
    public string Server { get; set; } = "cTrader-Demo Broker";
    public string Company => "Demo Broker";
    public string Name => "Tester";
    public string Currency { get; set; } = "USD";
    public double BalanceValue = 10000;
    public double? EquityOverride;
    public double Balance => BalanceValue;
    public double Equity => EquityOverride ?? BalanceValue + PositionList.Sum(position => position.Profit);
    public double Margin => 0;
    public double FreeMargin => Equity;
    public bool IsLive { get; set; }
    public bool Hedging { get; set; } = true;
    public bool Connected { get; set; } = true;
    public string CommonFolder { get; }

    public readonly Dictionary<string, SymbolInfo> Symbols = new();
    public readonly List<BrokerPosition> PositionList = new();
    public readonly List<BrokerOrder> OrderList = new();
    public readonly List<ClosedTrade> Closed = new();
    public readonly List<string> Printed = new();
    public readonly List<string> Alerts = new();
    public readonly List<(string address, string subject)> Mails = new();
    public double CommissionPerLot;           // round-turn, charged when a position closes
    public string RefuseNext;                 // the next order is refused with this error
    public double NextFillSlippage;           // the next market order fills this much worse than the price
    private long nextTicket = 1000;

    public void AddSymbol(string name, int digits, double tickSize, double tickValue, double contractSize, string profitCurrency, double bid, double ask)
    {
        Symbols[name] = new SymbolInfo {
            Name = name, Digits = digits, Point = Math.Pow(10, -digits), TickSize = tickSize, TickValue = tickValue, ContractSize = contractSize,
            VolumeMin = 0.01, VolumeStep = 0.01, VolumeMax = 100, Bid = bid, Ask = ask, ProfitCurrency = profitCurrency,
        };
    }

    public IReadOnlyList<BrokerPosition> Positions() => PositionList.ToList();
    public IReadOnlyList<BrokerOrder> Orders() => OrderList.ToList();
    public IReadOnlyList<ClosedTrade> History(long fromTime) => Closed.Where(trade => trade.CloseTime >= fromTime).ToList();

    public SymbolInfo GetSymbol(string name)
    {
        if (!Symbols.TryGetValue(name, out SymbolInfo info)) return null;
        return new SymbolInfo {
            Name = info.Name, Digits = info.Digits, Point = info.Point, TickSize = info.TickSize, TickValue = info.TickValue, ContractSize = info.ContractSize,
            VolumeMin = info.VolumeMin, VolumeStep = info.VolumeStep, VolumeMax = info.VolumeMax, Bid = info.Bid, Ask = info.Ask,
            ProfitCurrency = info.ProfitCurrency, TradingDisabled = info.TradingDisabled,
        };
    }

    public IEnumerable<string> SymbolNames() => Symbols.Keys.ToList();

    // The commission the platform states, by symbol
    public readonly Dictionary<string, double> StatedCommission = new();

    public double StatedCommissionPerLot(string symbol, out string basis)
    {
        basis = "as the test sets it";
        return StatedCommission.TryGetValue(symbol, out double commission) ? commission : 0;
    }

    private bool Refused(out TradeResult result)
    {
        result = null;
        if (RefuseNext == null) return false;
        result = new TradeResult { Ok = false, Error = RefuseNext };
        RefuseNext = null;
        return true;
    }

    public TradeResult OpenMarket(string symbol, int type, double lots, double sl, double tp, string comment, long magic, ulong senderId, int slippagePoints)
    {
        if (Refused(out TradeResult refused)) return refused;
        SymbolInfo info = Symbols[symbol];
        double price = type == Mql.ORDER_TYPE_BUY ? info.Ask + NextFillSlippage : info.Bid - NextFillSlippage;
        price = Math.Round(price, info.Digits);
        NextFillSlippage = 0;
        var position = new BrokerPosition {
            Ticket = ++nextTicket, Magic = magic, SenderId = senderId, Comment = comment, Symbol = symbol, Type = type,
            Volume = lots, OpenPrice = price, SL = sl, TP = tp, OpenTime = Now,
        };
        PositionList.Add(position);
        return new TradeResult { Ok = true, Ticket = position.Ticket, Price = price };
    }

    public TradeResult PlacePending(string symbol, int type, double lots, double price, double sl, double tp, long expiration, string comment, long magic, ulong senderId)
    {
        if (Refused(out TradeResult refused)) return refused;
        SymbolInfo info = Symbols[symbol];
        bool valid = type switch {
            Mql.ORDER_TYPE_BUY_LIMIT => price < info.Ask,
            Mql.ORDER_TYPE_SELL_LIMIT => price > info.Bid,
            Mql.ORDER_TYPE_BUY_STOP => price > info.Ask,
            Mql.ORDER_TYPE_SELL_STOP => price < info.Bid,
            _ => false,
        };
        if (!valid) return new TradeResult { Ok = false, Error = "InvalidRequest" };

        var order = new BrokerOrder {
            Ticket = ++nextTicket, Magic = magic, SenderId = senderId, Comment = comment, Symbol = symbol, Type = type,
            Volume = lots, Price = price, SL = sl, TP = tp, SetupTime = Now, Expiration = expiration,
        };
        OrderList.Add(order);
        return new TradeResult { Ok = true, Ticket = order.Ticket };
    }

    public TradeResult ModifyPosition(long ticket, double sl, double tp)
    {
        BrokerPosition position = PositionList.FirstOrDefault(p => p.Ticket == ticket);
        if (position == null) return new TradeResult { Error = "EntityNotFound" };
        position.SL = sl;
        position.TP = tp;
        return new TradeResult { Ok = true };
    }

    public TradeResult ModifyOrder(long ticket, double price, double sl, double tp)
    {
        BrokerOrder order = OrderList.FirstOrDefault(o => o.Ticket == ticket);
        if (order == null) return new TradeResult { Error = "EntityNotFound" };
        order.Price = price;
        order.SL = sl;
        order.TP = tp;
        return new TradeResult { Ok = true };
    }

    private void Close(BrokerPosition position, double lots, double price)
    {
        SymbolInfo info = Symbols[position.Symbol];
        double direction = position.Type == Mql.ORDER_TYPE_BUY ? 1 : -1;
        double gross = (price - position.OpenPrice) * direction / info.TickSize * info.TickValue * lots;
        double commission = -CommissionPerLot * lots;
        Closed.Add(new ClosedTrade {
            PositionId = position.Ticket, Magic = position.Magic, Comment = position.Comment, Symbol = position.Symbol, Type = position.Type,
            Volume = lots, EntryPrice = position.OpenPrice, ClosePrice = price, EntryTime = position.OpenTime, CloseTime = Now,
            GrossProfit = Math.Round(gross, 2), Commission = commission,
        });
        BalanceValue += Math.Round(gross, 2) + commission;
        position.Volume = Math.Round(position.Volume - lots, 8);
        if (position.Volume <= 0.0000001) PositionList.Remove(position);
    }

    private double ClosePrice(BrokerPosition position)
    {
        SymbolInfo info = Symbols[position.Symbol];
        return position.Type == Mql.ORDER_TYPE_BUY ? info.Bid : info.Ask;
    }

    public TradeResult ClosePosition(long ticket, int slippagePoints)
    {
        if (Refused(out TradeResult refused)) return refused;
        BrokerPosition position = PositionList.FirstOrDefault(p => p.Ticket == ticket);
        if (position == null) return new TradeResult { Error = "EntityNotFound" };
        Close(position, position.Volume, ClosePrice(position));
        return new TradeResult { Ok = true };
    }

    public TradeResult ClosePositionPartial(long ticket, double lots, int slippagePoints)
    {
        BrokerPosition position = PositionList.FirstOrDefault(p => p.Ticket == ticket);
        if (position == null) return new TradeResult { Error = "EntityNotFound" };
        Close(position, lots, ClosePrice(position));
        return new TradeResult { Ok = true };
    }

    public TradeResult DeleteOrder(long ticket)
    {
        BrokerOrder order = OrderList.FirstOrDefault(o => o.Ticket == ticket);
        if (order == null) return new TradeResult { Error = "EntityNotFound" };
        OrderList.Remove(order);
        return new TradeResult { Ok = true };
    }

    public void Print(string message) => Printed.Add(message);
    public void Alert(string message) => Alerts.Add(message);
    public void SendMail(string address, string subject, string body) => Mails.Add((address, subject));

    // Moves the price: fills pending orders it reaches, closes positions at their s/l or t/p,
    // and updates the floating profit
    public void SetPrice(string symbol, double bid, double ask)
    {
        SymbolInfo info = Symbols[symbol];
        info.Bid = bid;
        info.Ask = ask;

        foreach (BrokerOrder order in OrderList.Where(o => o.Symbol == symbol).ToList()) {
            bool filled = order.Type switch {
                Mql.ORDER_TYPE_BUY_LIMIT => ask <= order.Price,
                Mql.ORDER_TYPE_SELL_LIMIT => bid >= order.Price,
                Mql.ORDER_TYPE_BUY_STOP => ask >= order.Price,
                Mql.ORDER_TYPE_SELL_STOP => bid <= order.Price,
                _ => false,
            };
            if (!filled) continue;
            OrderList.Remove(order);
            PositionList.Add(new BrokerPosition {
                Ticket = ++nextTicket, Magic = order.Magic, SenderId = order.SenderId, Comment = order.Comment, Symbol = symbol,
                Type = Mql.IsBuyType(order.Type) ? Mql.ORDER_TYPE_BUY : Mql.ORDER_TYPE_SELL, Volume = order.Volume, OpenPrice = order.Price,
                SL = order.SL, TP = order.TP, OpenTime = Now,
            });
        }

        foreach (BrokerPosition position in PositionList.Where(p => p.Symbol == symbol).ToList()) {
            bool buy = position.Type == Mql.ORDER_TYPE_BUY;
            double price = buy ? bid : ask;
            if (position.SL > 0 && (buy ? price <= position.SL : price >= position.SL)) {
                Close(position, position.Volume, position.SL);
            } else if (position.TP > 0 && (buy ? price >= position.TP : price <= position.TP)) {
                Close(position, position.Volume, position.TP);
            } else {
                double direction = buy ? 1 : -1;
                position.Profit = Math.Round((price - position.OpenPrice) * direction / info.TickSize * info.TickValue * position.Volume, 2);
            }
        }
    }
}
