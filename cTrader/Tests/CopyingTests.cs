// The receiver copying a simulated sender's trades onto a simulated cTrader account

using static TradeRelay.Mql;

namespace TradeRelay.Tests;

public class CopyingTests
{
    private const long TestMagic = 390756197;   // AutoMagic("test"), as the MT5 receiver works it out

    [Fact]
    public void Copies_a_market_trade_with_the_extra_spread_on_its_sl_and_tp()
    {
        using var h = new Harness().Start();
        h.Broker.SetPrice("EURUSD", 1.10000, 1.10030);   // spread 3 pips, the sender's 1
        h.Sender.Add(101, "EURUSD", ORDER_TYPE_BUY, 0.5, 1.10010, sl: 1.09900, tp: 1.10300);
        h.Pass();

        BrokerPosition copy = h.OnlyPosition;
        Assert.Equal(ORDER_TYPE_BUY, copy.Type);
        Assert.Equal(0.5, copy.Volume);
        Assert.Equal(1.09880, copy.SL, 5);
        Assert.Equal(1.10280, copy.TP, 5);
        Assert.Equal(TestMagic, copy.Magic);
        Assert.Equal(101UL, copy.SenderId);
        Assert.Equal("TR|101", copy.Comment);
    }

    [Fact]
    public void Closes_the_copy_when_the_sender_closes()
    {
        using var h = new Harness().Start();
        h.Sender.Add(101, "EURUSD", ORDER_TYPE_BUY, 0.5, 1.10010, sl: 1.09900);
        h.Pass();
        Assert.Single(h.Broker.PositionList);

        h.Sender.Remove(101);
        h.Pass();
        Assert.Empty(h.Broker.PositionList);
        Assert.Single(h.Broker.Closed);
    }

    [Fact]
    public void Closes_the_same_part_as_the_sender()
    {
        using var h = new Harness();
        h.Inputs.LotSizeMultiplier = 2;
        h.Start();
        h.Sender.Add(101, "EURUSD", ORDER_TYPE_BUY, 0.5, 1.10010, sl: 1.09900);
        h.Pass();
        Assert.Equal(1.0, h.OnlyPosition.Volume);

        h.Sender.Item(101).volume = 0.2;
        h.Pass();
        Assert.Equal(0.4, h.OnlyPosition.Volume, 8);
    }

    [Fact]
    public void Follows_the_senders_sl_keeping_the_adjustment_it_started_with()
    {
        using var h = new Harness().Start();
        h.Broker.SetPrice("EURUSD", 1.10000, 1.10030);
        h.Sender.Add(101, "EURUSD", ORDER_TYPE_BUY, 0.5, 1.10010, sl: 1.09900);
        h.Pass();
        Assert.Equal(1.09880, h.OnlyPosition.SL, 5);

        // The spread narrows, but the adjustment worked out at the start stays
        h.Broker.SetPrice("EURUSD", 1.10000, 1.10010);
        h.Sender.Item(101).sl = 1.09950;
        h.Pass();
        Assert.Equal(1.09930, h.OnlyPosition.SL, 5);
    }

    [Fact]
    public void Doesnt_copy_again_a_trade_whose_copy_closed_at_its_sl()
    {
        using var h = new Harness().Start();
        h.Sender.Add(101, "EURUSD", ORDER_TYPE_BUY, 0.5, 1.10010, sl: 1.09900);
        h.Pass();
        h.Broker.SetPrice("EURUSD", 1.09890, 1.09900);
        Assert.Empty(h.Broker.PositionList);

        h.Broker.SetPrice("EURUSD", 1.10000, 1.10010);
        h.Pass();
        h.Pass();
        Assert.Empty(h.Broker.PositionList);
    }

    [Fact]
    public void Remembers_what_it_has_copied_after_a_restart()
    {
        using var h = new Harness().Start();
        h.Sender.Add(101, "EURUSD", ORDER_TYPE_BUY, 0.5, 1.10010, sl: 1.09900);
        h.Pass();
        h.Broker.SetPrice("EURUSD", 1.09890, 1.09900);
        h.Receiver.OnDeinit();

        h.Broker.SetPrice("EURUSD", 1.10000, 1.10010);
        h.Start();
        h.Pass();
        Assert.Empty(h.Broker.PositionList);
    }

    [Fact]
    public void Places_a_limit_order_at_the_senders_entry_when_price_has_moved_too_far()
    {
        using var h = new Harness().Start();
        h.Broker.SetPrice("EURUSD", 1.10090, 1.10100);   // 9 pips worse than the sender's 1.10010
        h.Sender.Add(101, "EURUSD", ORDER_TYPE_BUY, 0.5, 1.10010, sl: 1.09900);
        h.Pass();

        BrokerOrder order = h.OnlyOrder;
        Assert.Equal(ORDER_TYPE_BUY_LIMIT, order.Type);
        Assert.Equal(1.10010, order.Price, 5);
        Assert.Equal(h.Broker.Now + 200 * 60, order.Expiration);

        // The sender closes before it fills
        h.Sender.Remove(101);
        h.Pass();
        Assert.Empty(h.Broker.OrderList);
    }

    [Fact]
    public void Copies_a_pending_order_follows_its_price_and_deletes_it_with_the_senders()
    {
        using var h = new Harness().Start();
        h.Sender.Add(201, "EURUSD", ORDER_TYPE_BUY_LIMIT, 0.3, 1.09800, sl: 1.09700, tp: 1.10200);
        h.Pass();
        BrokerOrder order = h.OnlyOrder;
        Assert.Equal(ORDER_TYPE_BUY_LIMIT, order.Type);
        Assert.Equal(1.09800, order.Price, 5);
        Assert.Equal(1.09700, order.SL, 5);

        h.Sender.Item(201).price = 1.09750;
        h.Pass();
        Assert.Equal(1.09750, h.OnlyOrder.Price, 5);

        h.Sender.Remove(201);
        h.Pass();
        Assert.Empty(h.Broker.OrderList);
    }

    [Fact]
    public void Replaces_the_pending_copy_with_a_market_order_when_the_senders_fills_first()
    {
        using var h = new Harness().Start();
        h.Sender.Add(201, "EURUSD", ORDER_TYPE_BUY_LIMIT, 0.3, 1.09800, sl: 1.09700);
        h.Pass();
        Assert.Single(h.Broker.OrderList);

        // The sender's order fills; this account's price is just above its own order
        h.Broker.SetPrice("EURUSD", 1.09805, 1.09815);
        h.Sender.Item(201).type = ORDER_TYPE_BUY;
        h.Pass();

        Assert.Empty(h.Broker.OrderList);
        Assert.Equal(0.3, h.OnlyPosition.Volume);
        Assert.Equal(201UL, h.OnlyPosition.SenderId);
    }

    [Fact]
    public void Recognises_a_filled_pending_copy_by_its_label_when_comments_are_the_senders()
    {
        using var h = new Harness();
        h.Inputs.UseOriginalOrderComments = true;
        h.Start();
        h.Sender.Add(201, "EURUSD", ORDER_TYPE_BUY_LIMIT, 0.3, 1.09800, sl: 1.09700).comment = "my idea";
        h.Pass();
        long orderTicket = h.OnlyOrder.Ticket;

        // This account's order fills first, which in cTrader gives the position a new id
        h.Broker.SetPrice("EURUSD", 1.09790, 1.09800);
        Assert.NotEqual(orderTicket, h.OnlyPosition.Ticket);
        Assert.Equal("my idea", h.OnlyPosition.Comment);
        h.Pass();
        Assert.Single(h.Receiver.Copies);

        // So when the sender cancels its order, the copy is closed
        h.Sender.Remove(201);
        h.Pass();
        Assert.Empty(h.Broker.PositionList);
    }

    [Fact]
    public void Closes_a_filled_pending_copy_if_the_senders_hasnt_filled_in_time()
    {
        using var h = new Harness();
        h.Inputs.RequireSenderFillWithinMinutes = 5;
        h.Start();
        h.Sender.Add(201, "EURUSD", ORDER_TYPE_BUY_LIMIT, 0.3, 1.09800, sl: 1.09700);
        h.Pass();
        h.Broker.SetPrice("EURUSD", 1.09790, 1.09800);
        h.Pass();
        Assert.Single(h.Broker.PositionList);

        h.Broker.Advance(300);
        h.Pass();
        Assert.Empty(h.Broker.PositionList);
    }

    [Fact]
    public void A_refused_pending_copy_stays_done_so_its_fill_isnt_copied_as_in_the_EA()
    {
        using var h = new Harness().Start();
        h.Broker.RefuseNext = "InvalidRequest";
        h.Sender.Add(201, "EURUSD", ORDER_TYPE_BUY_LIMIT, 0.3, 1.09800, sl: 1.09700);
        h.Pass();
        Assert.Empty(h.Broker.OrderList);

        h.Sender.Item(201).type = ORDER_TYPE_BUY;
        h.Broker.SetPrice("EURUSD", 1.09795, 1.09805);
        h.Pass();
        Assert.Empty(h.Broker.PositionList);
    }

    [Fact]
    public void Leaves_pending_orders_alone_when_CopyPendingOrders_is_off()
    {
        using var h = new Harness();
        h.Inputs.CopyPendingOrders = false;
        h.Start();
        h.Sender.Add(201, "EURUSD", ORDER_TYPE_BUY_LIMIT, 0.3, 1.09800, sl: 1.09700);
        h.Pass();
        Assert.Empty(h.Broker.OrderList);
    }

    [Fact]
    public void Inverts_trades_swapping_the_sl_and_tp()
    {
        using var h = new Harness();
        h.Inputs.InvertTrades = true;
        h.Start();
        h.Sender.Add(101, "EURUSD", ORDER_TYPE_BUY, 0.5, 1.10010, sl: 1.09900, tp: 1.10300);
        h.Pass();

        BrokerPosition copy = h.OnlyPosition;
        Assert.Equal(ORDER_TYPE_SELL, copy.Type);
        Assert.Equal(1.10300, copy.SL, 5);
        Assert.Equal(1.09900, copy.TP, 5);
    }

    [Fact]
    public void Finds_this_accounts_name_for_the_senders_symbol()
    {
        using var h = new Harness().Start();
        h.Sender.Symbols.Add(new SenderSymbol { name = "EURUSD.r", profitCurrency = "USD", spread = 0.0001, contractSize = 100000 });
        h.Sender.Add(101, "EURUSD.r", ORDER_TYPE_BUY, 0.5, 1.10010, sl: 1.09900);
        h.Pass();
        Assert.Equal("EURUSD", h.OnlyPosition.Symbol);
    }

    [Fact]
    public void Moves_a_trailing_stop_as_price_moves_in_its_favour()
    {
        using var h = new Harness();
        h.Inputs.TrailingStopPips = 10;
        h.Start();
        h.Sender.Add(101, "EURUSD", ORDER_TYPE_BUY, 0.5, 1.10010, sl: 1.09900);
        h.Pass();
        Assert.Equal(1.09910, h.OnlyPosition.SL, 5);

        h.Broker.SetPrice("EURUSD", 1.10200, 1.10210);
        h.Pass();
        Assert.Equal(1.10100, h.OnlyPosition.SL, 5);
    }
}
