// The receiver and the TradeRelay app: settings from the .cfg file, and the .status and
// .settings files the app reads

using static TradeRelay.Mql;

namespace TradeRelay.Tests;

public class AppLinkTests
{
    private static Harness Following()
    {
        var h = new Harness();
        h.Inputs.UseAppSettings = true;
        return h;
    }

    [Fact]
    public void Works_out_the_same_magic_number_as_the_MT5_receiver()
    {
        Assert.Equal(390499946, Receiver.AutoMagic("main"));
        Assert.Equal(390756197, Receiver.AutoMagic("test"));
        Assert.Equal(540610350, Receiver.AutoMagic("abc-123"));
    }

    [Fact]
    public void Reports_its_status_for_the_app_as_a_cTrader_account()
    {
        using var h = new Harness().Start();
        h.Sender.Add(101, "EURUSD", ORDER_TYPE_BUY, 0.5, 1.10010, sl: 1.09900);
        h.Pass();
        h.Pass();   // the copies are counted at the start of a pass, as in the EA

        Assert.EndsWith("5001_cTrader-Demo_Broker.receiver.status", h.AppFile("status"));
        string status = File.ReadAllText(h.AppFile("status"));
        Assert.StartsWith("TRSTATUS|1\n", status);
        Assert.Contains("platform=ctrader\n", status);
        Assert.Contains("role=receiver\n", status);
        Assert.Contains("version=" + Protocol.TR_VERSION + "\n", status);
        Assert.Contains("server=cTrader-Demo Broker\n", status);
        Assert.Contains("tradeMode=demo\n", status);
        Assert.Contains("followsApp=0\n", status);
        Assert.Contains("copies=1\n", status);
        Assert.Contains("|101|EURUSD|0|0.50|", status);
        Assert.EndsWith("END\n", status);
    }

    [Fact]
    public void Takes_its_settings_from_the_app_and_reports_them()
    {
        using var h = Following();
        h.WriteConfig(3, "Channel=test\nLotSizing=0\nFixedLotSize=0.2");
        h.Start();
        h.Sender.Add(101, "EURUSD", ORDER_TYPE_BUY, 0.5, 1.10010, sl: 1.09900);
        h.Pass();

        Assert.Equal(0.2, h.OnlyPosition.Volume, 8);
        string settings = File.ReadAllText(h.AppFile("settings"));
        Assert.StartsWith("TRSET|1|3\n", settings);
        Assert.Contains("LotSizing=0\n", settings);
        Assert.Contains("FixedLotSize=0.20000000\n", settings);
        Assert.Contains("AlertEmailAddress=\n", settings);
        Assert.DoesNotContain("UseAppSettings=", settings);
        Assert.EndsWith("END|3\n", settings);
        Assert.Contains("rev=3\n", File.ReadAllText(h.AppFile("status")));
    }

    [Fact]
    public void Takes_up_a_change_from_the_app_while_running()
    {
        using var h = Following();
        h.WriteConfig(1, "Channel=test");
        h.Start();
        h.Pass();

        h.WriteConfig(2, "Channel=test\nIgnoreNewEntrySignals=true");
        h.Pass();
        h.Sender.Add(101, "EURUSD", ORDER_TYPE_BUY, 0.5, 1.10010, sl: 1.09900);
        h.Pass();
        Assert.Empty(h.Broker.PositionList);
        Assert.Contains("rev=2\n", File.ReadAllText(h.AppFile("status")));
    }

    [Fact]
    public void Copies_only_trades_offered_after_it_was_connected()
    {
        using var h = Following();
        h.WriteConfig(1, "Channel=test", linkedAt: h.Broker.Now);
        h.Start();
        h.Sender.Add(101, "EURUSD", ORDER_TYPE_BUY, 0.5, 1.10010, sl: 1.09900, signalAge: 100);
        h.Sender.Add(102, "EURUSD", ORDER_TYPE_BUY, 0.5, 1.10010, sl: 1.09900, signalAge: 0);
        h.Pass();
        Assert.Equal(102UL, h.OnlyPosition.SenderId);
    }

    [Fact]
    public void Disconnecting_leaves_its_copies_open_and_reconnecting_takes_them_up_again()
    {
        using var h = Following();
        h.WriteConfig(1, "Channel=test");
        h.Start();
        h.Sender.Add(101, "EURUSD", ORDER_TYPE_BUY, 0.5, 1.10010, sl: 1.09900);
        h.Pass();
        Assert.Single(h.Broker.PositionList);

        // Disconnected: idle, so the sender's s/l change isn't followed
        h.WriteConfig(2, "Channel=");
        h.Sender.Item(101).sl = 1.09950;
        h.Pass();
        Assert.Equal("Idle", h.Receiver.StatusBadge);
        Assert.Equal(1.09900, h.OnlyPosition.SL, 5);
        Assert.Contains("copies=1\n", File.ReadAllText(h.AppFile("status")));

        // Connected to the same sender again: the copy is managed again
        h.WriteConfig(3, "Channel=test");
        h.Pass();
        Assert.Equal(1.09950, h.OnlyPosition.SL, 5);
    }

    [Fact]
    public void Goes_idle_with_a_setting_it_doesnt_know()
    {
        using var h = Following();
        h.WriteConfig(1, "Channel=test\nNotASetting=1");
        h.Start();
        h.Pass();

        Assert.Equal("Idle", h.Receiver.StatusBadge);
        Assert.Contains("configError=the setting NotASetting isn't recognised", File.ReadAllText(h.AppFile("status")));
    }

    [Fact]
    public void Ignores_the_app_when_UseAppSettings_is_off()
    {
        using var h = new Harness();
        h.WriteConfig(1, "Channel=other");
        h.Start();
        h.Sender.Add(101, "EURUSD", ORDER_TYPE_BUY, 0.5, 1.10010, sl: 1.09900);
        h.Pass();
        Assert.Single(h.Broker.PositionList);
    }

    [Fact]
    public void Settings_round_trip_through_their_text()
    {
        var settings = new ReceiverSettings();
        Assert.True(settings.Set("LotSizing", "6"));
        Assert.True(settings.Set("CashRiskPercent", "0.75"));
        Assert.True(settings.Set("BackgroundColour", "1,2,3"));
        Assert.True(settings.Set("BalanceDateForDrawdown", "1767225600"));
        Assert.False(settings.Set("LotSizing", "9"));
        Assert.False(settings.Set("UseAppSettings", "false"));

        var copy = new ReceiverSettings();
        foreach (string line in settings.Text().Split('\n', StringSplitOptions.RemoveEmptyEntries)) {
            int eq = line.IndexOf('=');
            Assert.True(copy.Set(line[..eq], line[(eq + 1)..]), line);
        }
        Assert.Equal(ENUM_LOT_SIZING.LOTS_CASH_RISK_EQUITY, copy.LotSizing);
        Assert.Equal(0.75, copy.CashRiskPercent);
        Assert.Equal(new Colour(1, 2, 3), copy.BackgroundColour);
        Assert.Equal(1767225600, copy.BalanceDateForDrawdown);
    }

    [Theory]
    [InlineData("12abc", 12)]
    [InlineData("-5", -5)]
    [InlineData("", 0)]
    [InlineData("x", 0)]
    public void Reads_whole_numbers_as_MQL_does(string text, long expected)
    {
        Assert.Equal(expected, StringToInteger(text));
    }

    [Theory]
    [InlineData("2026.01.31", 1769817600)]
    [InlineData("2026.01.31 08:00", 1769846400)]
    [InlineData("", 0)]
    [InlineData("soon", 0)]
    public void Reads_dates_typed_in_cTrader(string text, long expected)
    {
        Assert.Equal(expected, ParseDate(text));
    }
}
