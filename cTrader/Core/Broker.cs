/* *************************************************************************************
What the receiver needs from the trading platform. The cBot implements it over cTrader's
API (CTraderBroker), and the tests over a simulated account (FakeBroker).

Volumes are in lots and times in unix seconds, as in MT5, so that the receiver's code
reads like the EA's. Order types are MT5's numbers (Mql.ORDER_TYPE_...). A receiver's
copies are marked with its magic number and the sender's id for the trade, which cTrader
keeps in the label as TR<magic>|<sender id>. A position takes the label of the pending
order it fills, so a copy is still recognised although cTrader gives it a new id.
************************************************************************************* */

using System.Collections.Generic;

namespace TradeRelay
{
    public sealed class BrokerPosition
    {
        public long Ticket;              // cTrader's position id
        public long Magic;               // from the label, else 0
        public ulong SenderId;           // from the label, else 0
        public string Comment = "";
        public string Symbol = "";
        public int Type;                 // ORDER_TYPE_BUY or ORDER_TYPE_SELL
        public double Volume;
        public double OpenPrice;
        public double SL;                // 0 = none
        public double TP;
        public long OpenTime;
        public double Profit;            // floating profit + swap, without commission, as in MT5
    }

    public sealed class BrokerOrder
    {
        public long Ticket;
        public long Magic;
        public ulong SenderId;
        public string Comment = "";
        public string Symbol = "";
        public int Type;                 // ORDER_TYPE_BUY_LIMIT to ORDER_TYPE_SELL_STOP, or -1 for other kinds
        public double Volume;
        public double Price;
        public double SL;
        public double TP;
        public long SetupTime;           // when it was placed, or 0 if cTrader doesn't say
        public long Expiration;          // 0 = none
    }

    // All or part of a position, closed
    public sealed class ClosedTrade
    {
        public long PositionId;
        public long Magic;
        public string Comment = "";
        public string Symbol = "";
        public int Type;                 // the position's direction
        public double Volume;            // lots closed
        public double EntryPrice;
        public double ClosePrice;
        public long EntryTime;
        public long CloseTime;
        public double GrossProfit;
        public double Swap;
        public double Commission;        // as charged: negative for a cost
        public double NetProfit => GrossProfit + Swap + Commission;
    }

    public sealed class SymbolInfo
    {
        public string Name = "";
        public int Digits;
        public double Point;             // 10 ^ -digits
        public double TickSize;
        public double TickValue;         // in the account currency, for one tick on 1.00 lot
        public double ContractSize;      // units in 1.00 lot
        public double VolumeMin;
        public double VolumeStep;
        public double VolumeMax;
        public double Bid;
        public double Ask;
        public string ProfitCurrency = "";
        public bool TradingDisabled;
    }

    public sealed class TradeResult
    {
        public bool Ok;
        public string Error = "";
        public bool Retryable;           // worth trying again straight away, e.g. after a timeout
        public long Ticket;              // the new position or order
        public double Price;             // a market order's fill price
    }

    public interface IBroker
    {
        // Time, in unix seconds
        long TimeGMT { get; }            // now
        long TimeCurrent { get; }        // the clock positions, orders and history use (UTC in cTrader)
        long TimeBroker { get; }         // "broker time" for trading hours and the day's start: the time shown in cTrader
        long TimeLocal { get; }          // this PC's clock, for log messages
        ulong TickCount { get; }         // milliseconds, for intervals
        void Sleep(int milliseconds);
        void SetTimer(int milliseconds);

        // The account
        long Login { get; }
        string Server { get; }           // with the login, names the account in the app's files
        string Company { get; }
        string Name { get; }
        string Currency { get; }
        double Balance { get; }
        double Equity { get; }
        double Margin { get; }
        double FreeMargin { get; }
        bool IsLive { get; }
        bool Hedging { get; }
        bool Connected { get; }
        string CommonFolder { get; }     // MT5's shared Common\Files folder, where the senders write

        IReadOnlyList<BrokerPosition> Positions();
        IReadOnlyList<BrokerOrder> Orders();
        IReadOnlyList<ClosedTrade> History(long fromTime);   // closed at or after fromTime

        SymbolInfo GetSymbol(string name);                   // null if this account has no such symbol
        IEnumerable<string> SymbolNames();

        // Round-turn commission for 1.00 lot in the account currency, as the platform states it
        // for the symbol, or 0 if it doesn't say. basis describes it, for the log. MT5 has no
        // such figure, so the EA relies on closed trades and DefaultCommissionPerLot.
        double StatedCommissionPerLot(string symbol, out string basis);

        TradeResult OpenMarket(string symbol, int type, double lots, double sl, double tp, string comment, long magic, ulong senderId, int slippagePoints);
        TradeResult PlacePending(string symbol, int type, double lots, double price, double sl, double tp, long expiration, string comment, long magic, ulong senderId);
        TradeResult ModifyPosition(long ticket, double sl, double tp);
        TradeResult ModifyOrder(long ticket, double price, double sl, double tp);   // keeps its expiration
        TradeResult ClosePosition(long ticket, int slippagePoints);
        TradeResult ClosePositionPartial(long ticket, double lots, int slippagePoints);
        TradeResult DeleteOrder(long ticket);

        void Print(string message);
        void Alert(string message);
        void SendMail(string address, string subject, string body);
    }
}
