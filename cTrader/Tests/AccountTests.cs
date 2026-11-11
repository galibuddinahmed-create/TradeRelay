// Lot sizing, account protection and limits, and when the receiver holds back

using static TradeRelay.Mql;

namespace TradeRelay.Tests;

public class AccountTests
{
    // % risk: 1% of 10,000 equity is 100 to lose at a 10-pip s/l on EURUSD, where a pip is
    // worth 10 a lot, plus 7 a lot commission. Loss per lot 107, so 0.93 lots.
    [Fact]
    public void Percent_risk_counts_the_commission_in_the_lot_size()
    {
        using var h = new Harness();
        h.Inputs.LotSizing = ENUM_LOT_SIZING.LOTS_CASH_RISK_EQUITY;
        h.Inputs.CashRiskPercent = 1;
        h.Inputs.DefaultCommissionPerLot = 7;
        h.Start();
        h.Sender.Add(101, "EURUSD", ORDER_TYPE_BUY, 1, 1.10010, sl: 1.09910);
        h.Pass();

        Assert.Equal(0.93, h.OnlyPosition.Volume, 8);
        Assert.Equal(1.09910, h.OnlyPosition.SL, 5);
    }

    // With the commission also added to the s/l, it is 0.7 pips further: loss per lot 107 + 7 = 114
    [Fact]
    public void Percent_risk_with_the_commission_on_the_sl_trades_less()
    {
        using var h = new Harness();
        h.Inputs.LotSizing = ENUM_LOT_SIZING.LOTS_CASH_RISK_EQUITY;
        h.Inputs.CashRiskPercent = 1;
        h.Inputs.DefaultCommissionPerLot = 7;
        h.Inputs.CommissionBuffer = ENUM_COMMISSION_BUFFER.COMMISSION_BUFFER_FULL;
        h.Start();
        h.Sender.Add(101, "EURUSD", ORDER_TYPE_BUY, 1, 1.10010, sl: 1.09910);
        h.Pass();

        Assert.Equal(1.09903, h.OnlyPosition.SL, 5);
        Assert.Equal(0.88, h.OnlyPosition.Volume, 8);
    }

    [Fact]
    public void Takes_the_commission_from_the_last_closed_trade_on_the_symbol()
    {
        using var h = new Harness();
        h.Inputs.LotSizing = ENUM_LOT_SIZING.LOTS_CASH_RISK_FIXED;
        h.Inputs.CashRiskFixed = 100;
        h.Inputs.DefaultCommissionPerLot = 7;
        h.Start();
        h.Broker.Closed.Add(new ClosedTrade { PositionId = 1, Symbol = "EURUSD", Volume = 2, Commission = -12, CloseTime = h.Broker.Now - 3600, EntryTime = h.Broker.Now - 7200 });
        h.Sender.Add(101, "EURUSD", ORDER_TYPE_BUY, 1, 1.10010, sl: 1.09910);
        h.Pass();

        Assert.Equal(0.94, h.OnlyPosition.Volume, 8);   // 100 / (100 + 6)
    }

    // A new account has no closed trades to take the commission from, so it uses cTrader's own
    // figure rather than DefaultCommissionPerLot: the same 0.93 lots as at 7 a lot above
    [Fact]
    public void Takes_the_commission_cTrader_states_for_a_symbol_with_no_closed_trades()
    {
        using var h = new Harness();
        h.Inputs.LotSizing = ENUM_LOT_SIZING.LOTS_CASH_RISK_EQUITY;
        h.Inputs.CashRiskPercent = 1;
        h.Start();
        h.Broker.StatedCommission["EURUSD"] = 7;
        h.Sender.Add(101, "EURUSD", ORDER_TYPE_BUY, 1, 1.10010, sl: 1.09910);
        h.Pass();

        Assert.Equal(0.93, h.OnlyPosition.Volume, 8);
        Assert.Contains(h.Broker.Printed, line => line.Contains("Commission on EURUSD: 7.00 USD a lot round turn, as cTrader states it"));
    }

    [Fact]
    public void A_closed_trade_on_the_symbol_comes_before_the_stated_commission()
    {
        using var h = new Harness();
        h.Inputs.LotSizing = ENUM_LOT_SIZING.LOTS_CASH_RISK_FIXED;
        h.Inputs.CashRiskFixed = 100;
        h.Start();
        h.Broker.StatedCommission["EURUSD"] = 7;
        h.Broker.Closed.Add(new ClosedTrade { PositionId = 1, Symbol = "EURUSD", Volume = 2, Commission = -12, CloseTime = h.Broker.Now - 3600, EntryTime = h.Broker.Now - 7200 });
        h.Sender.Add(101, "EURUSD", ORDER_TYPE_BUY, 1, 1.10010, sl: 1.09910);
        h.Pass();

        Assert.Equal(0.94, h.OnlyPosition.Volume, 8);   // 100 / (100 + 6)
    }

    // Sized at the 1.10010 quoted: 100 to lose over 10 pips is 1.00 lot. It fills 2.5 pips worse,
    // at 1.10035, where 12.5 pips to the s/l would lose 125, so 0.20 lots are closed to leave 0.80.
    [Fact]
    public void Trims_a_copy_that_fills_worse_to_the_lots_for_its_fill_price()
    {
        using var h = new Harness();
        h.Inputs.LotSizing = ENUM_LOT_SIZING.LOTS_CASH_RISK_FIXED;
        h.Inputs.CashRiskFixed = 100;
        h.Inputs.TrimLotsAfterSlippage = true;
        h.Start();
        h.Broker.NextFillSlippage = 0.00025;
        h.Sender.Add(101, "EURUSD", ORDER_TYPE_BUY, 1, 1.10010, sl: 1.09910);
        h.Pass();

        Assert.Equal(0.80, h.OnlyPosition.Volume, 8);
        Assert.Equal(1.10035, h.OnlyPosition.OpenPrice, 5);
        Assert.Equal(0.20, Assert.Single(h.Broker.Closed).Volume, 8);
        Assert.Contains(h.Broker.Printed, line => line.Contains("from 1.00 to 0.80 lots: it filled 2.5 pips worse than the 1.10010 it was sized on"));

        // When the sender closes half, so does the copy: half of what's left
        h.Sender.Item(101).volume = 0.5;
        h.Pass();
        Assert.Equal(0.40, h.OnlyPosition.Volume, 8);
    }

    [Theory]
    [InlineData(false, 0.00025)]   // the setting is off
    [InlineData(true, -0.00025)]   // it filled better, so risks less: nothing to do
    public void Leaves_the_lots_alone_unless_trimming_and_the_fill_is_worse(bool trim, double slippage)
    {
        using var h = new Harness();
        h.Inputs.LotSizing = ENUM_LOT_SIZING.LOTS_CASH_RISK_FIXED;
        h.Inputs.CashRiskFixed = 100;
        h.Inputs.TrimLotsAfterSlippage = trim;
        h.Start();
        h.Broker.NextFillSlippage = slippage;
        h.Sender.Add(101, "EURUSD", ORDER_TYPE_BUY, 1, 1.10010, sl: 1.09910);
        h.Pass();

        Assert.Equal(1.00, h.OnlyPosition.Volume, 8);
        Assert.Empty(h.Broker.Closed);
    }

    [Fact]
    public void Doesnt_trim_when_the_lots_dont_depend_on_the_sl()
    {
        using var h = new Harness();
        h.Inputs.TrimLotsAfterSlippage = true;   // with the default sizing, the sender's lots x 1
        h.Start();
        h.Broker.NextFillSlippage = 0.00025;
        h.Sender.Add(101, "EURUSD", ORDER_TYPE_BUY, 1, 1.10010, sl: 1.09910);
        h.Pass();

        Assert.Equal(1.00, h.OnlyPosition.Volume, 8);
    }

    [Fact]
    public void Skips_a_trade_that_would_risk_more_than_MaxCashRiskPerTrade()
    {
        using var h = new Harness();
        h.Inputs.LotSizing = ENUM_LOT_SIZING.LOTS_FIXED;
        h.Inputs.FixedLotSize = 1;
        h.Inputs.MaxCashRiskPerTrade = 50;
        h.Start();
        h.Sender.Add(101, "EURUSD", ORDER_TYPE_BUY, 1, 1.10010, sl: 1.09910);
        h.Pass();

        Assert.Empty(h.Broker.PositionList);
        Assert.Contains(h.Broker.Printed, line => line.Contains("MaxCashRiskPerTrade"));
    }

    [Fact]
    public void Stops_and_closes_its_copies_when_equity_falls_below_the_limit()
    {
        using var h = new Harness();
        h.Inputs.StopTradingBelowEquity = 9000;
        h.Start();
        h.Sender.Add(101, "EURUSD", ORDER_TYPE_BUY, 0.5, 1.10010, sl: 1.09900);
        h.Pass();
        Assert.Single(h.Broker.PositionList);

        h.Broker.EquityOverride = 8500;
        h.Pass();
        Assert.Empty(h.Broker.PositionList);
        Assert.True(h.Receiver.Halted);
        Assert.Equal("Stopped", h.Receiver.StatusBadge);
    }

    [Fact]
    public void Copies_no_more_than_MaxTradesPerDay()
    {
        using var h = new Harness();
        h.Inputs.MaxTradesPerDay_FromCopier = 1;
        h.Start();
        h.Sender.Add(101, "EURUSD", ORDER_TYPE_BUY, 0.5, 1.10010, sl: 1.09900);
        h.Sender.Add(102, "EURUSD", ORDER_TYPE_BUY, 0.5, 1.10010, sl: 1.09900);
        h.Pass();

        Assert.Equal(101UL, h.OnlyPosition.SenderId);
        Assert.Contains(h.Broker.Printed, line => line.Contains("MaxTradesPerDay_FromCopier reached"));
    }

    [Fact]
    public void Copies_only_within_the_trading_hours_in_cTraders_time()
    {
        // It is 08:00 UTC, which is 10:00 in cTrader's time (UTC+2 here)
        using var outside = new Harness();
        outside.Inputs.IncludeTradingTimes = "12-14";
        outside.Start();
        outside.Sender.Add(101, "EURUSD", ORDER_TYPE_BUY, 0.5, 1.10010, sl: 1.09900);
        outside.Pass();
        Assert.Empty(outside.Broker.PositionList);

        using var inside = new Harness();
        inside.Inputs.IncludeTradingTimes = "9-11";
        inside.Start();
        inside.Sender.Add(101, "EURUSD", ORDER_TYPE_BUY, 0.5, 1.10010, sl: 1.09900);
        inside.Pass();
        Assert.Single(inside.Broker.PositionList);
    }

    [Fact]
    public void Doesnt_close_anything_on_an_old_or_incomplete_snapshot()
    {
        using var h = new Harness().Start();
        h.Sender.Add(101, "EURUSD", ORDER_TYPE_BUY, 0.5, 1.10010, sl: 1.09900);
        h.Pass();
        h.Sender.Remove(101);

        h.Sender.Write(h.Folder, h.Broker.Now, complete: false);
        h.Pass(writeSnapshot: false);
        Assert.Single(h.Broker.PositionList);

        h.Sender.Write(h.Folder, h.Broker.Now - 30);
        h.Pass(writeSnapshot: false);
        Assert.Single(h.Broker.PositionList);
        Assert.Equal("Paused", h.Receiver.StatusBadge);
    }

    [Fact]
    public void Pauses_when_the_sender_switches_to_another_account()
    {
        using var h = new Harness().Start();
        h.Sender.Add(101, "EURUSD", ORDER_TYPE_BUY, 0.5, 1.10010, sl: 1.09900);
        h.Pass();

        h.Sender.Login = 7002;
        h.Sender.Remove(101);
        h.Pass();
        Assert.Single(h.Broker.PositionList);
        Assert.Contains("switched", h.Receiver.Status);
    }

    [Fact]
    public void Ignores_a_sender_on_another_protocol_version()
    {
        using var h = new Harness().Start();
        h.Sender.Add(101, "EURUSD", ORDER_TYPE_BUY, 0.5, 1.10010, sl: 1.09900);
        h.Sender.Write(h.Folder, h.Broker.Now);
        string file = Path.Combine(h.Folder, "TradeRelay", "test.txt");
        File.WriteAllText(file, File.ReadAllText(file).Replace("HDR|2|", "HDR|1|"));
        h.Pass(writeSnapshot: false);
        Assert.Empty(h.Broker.PositionList);
    }

    [Fact]
    public void Needs_a_hedging_account()
    {
        using var h = new Harness();
        h.Broker.Hedging = false;
        h.Start();
        h.Sender.Add(101, "EURUSD", ORDER_TYPE_BUY, 0.5, 1.10010, sl: 1.09900);
        h.Pass();
        Assert.Empty(h.Broker.PositionList);
        Assert.Contains("hedging", h.Receiver.Status);
    }
}
