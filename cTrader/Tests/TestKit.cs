// A simulated MT5 sender, which writes its snapshot as the Sender EA does, and a harness
// that runs the receiver against it and a FakeBroker in a temporary Common folder.

using System.Globalization;
using System.Text;

namespace TradeRelay.Tests;

public sealed class FakeSender
{
    public string Channel = "test";
    public long Login = 7001;
    public long Sequence;
    public bool Ready = true;
    public double Balance = 10000;
    public double Equity = 10000;
    public string Currency = "USD";
    public bool AtMarket;
    public readonly List<SenderSymbol> Symbols = new();
    public readonly List<SenderItem> Items = new();

    public FakeSender()
    {
        Symbols.Add(new SenderSymbol { name = "EURUSD", profitCurrency = "USD", spread = 0.00010, commissionDistance = 0, contractSize = 100000 });
        Symbols.Add(new SenderSymbol { name = "XAUUSD", profitCurrency = "USD", spread = 0.30, commissionDistance = 0, contractSize = 100 });
    }

    private static string N(double value) => value.ToString("0.########", CultureInfo.InvariantCulture);

    public SenderItem Add(ulong id, string symbol, int type, double lots, double price, double sl = 0, double tp = 0, long signalAge = 0)
    {
        var item = new SenderItem { id = id, symbol = symbol, type = type, volume = lots, initialVolume = lots, price = price, sl = sl, tp = tp, signalAge = signalAge };
        Items.Add(item);
        return item;
    }

    public void Remove(ulong id) => Items.RemoveAll(item => item.id == id);

    public SenderItem Item(ulong id) => Items.First(item => item.id == id);

    public void Write(string commonFolder, long time, bool complete = true)
    {
        Sequence++;
        var text = new StringBuilder();
        text.Append($"HDR|2|{Channel}|{Sequence}|{time}|{(Ready ? 1 : 0)}|{Login}|{N(Balance)}|{N(Equity)}|{Currency}|{(AtMarket ? 1 : 0)}\n");
        foreach (SenderSymbol symbol in Symbols) {
            text.Append($"SYM|{symbol.name}|{symbol.profitCurrency}|{N(symbol.spread)}|{N(symbol.commissionDistance)}|{N(symbol.contractSize)}\n");
        }
        foreach (SenderItem item in Items) {
            text.Append($"ITEM|{item.id}|{item.symbol}|{item.type}|{N(item.volume)}|{N(item.initialVolume)}|{N(item.price)}|{N(item.sl)}|{N(item.tp)}|{item.signalAge}|{item.expirySeconds}|c:{item.comment}\n");
        }
        if (complete) text.Append($"END|{Sequence}\n");

        string folder = Path.Combine(commonFolder, "TradeRelay");
        Directory.CreateDirectory(folder);
        File.WriteAllText(Path.Combine(folder, Channel + ".txt"), text.ToString());
    }
}

public sealed class Harness : IDisposable
{
    public readonly string Folder;
    public readonly FakeBroker Broker;
    public readonly FakeSender Sender = new();
    public readonly ReceiverSettings Inputs = new() { Channel = "test", UseAppSettings = false, CommissionBuffer = ENUM_COMMISSION_BUFFER.COMMISSION_BUFFER_NONE };
    public Receiver Receiver;

    public Harness()
    {
        Folder = Path.Combine(Path.GetTempPath(), "traderelay-tests", Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(Folder);
        Broker = new FakeBroker(Folder);
    }

    public Harness Start()
    {
        Receiver = new Receiver(Broker, new NoDashboard(), Inputs);
        Assert.True(Receiver.OnInit());
        return this;
    }

    // The sender publishes, then the receiver has a pass a second later
    public void Pass(bool writeSnapshot = true)
    {
        if (writeSnapshot) Sender.Write(Folder, Broker.Now);
        Broker.Advance(1);
        Receiver.OnTimer();
    }

    public BrokerPosition OnlyPosition => Assert.Single(Broker.PositionList);
    public BrokerOrder OnlyOrder => Assert.Single(Broker.OrderList);

    public string AppFile(string kind) => Path.Combine(Folder, "TradeRelay", "app", $"{Broker.Login}_{Protocol.FileSafe(Broker.Server)}.receiver.{kind}");

    public void WriteConfig(long revision, string values, long linkedAt = 0)
    {
        string text = $"TRCFG|1|{revision}\n{values.Trim()}\n" + (linkedAt > 0 ? $"@LinkedAt={linkedAt}\n" : "") + $"END|{revision}\n";
        Directory.CreateDirectory(Path.GetDirectoryName(AppFile("cfg")));
        File.WriteAllText(AppFile("cfg"), text);
    }

    public void Dispose()
    {
        try { Directory.Delete(Folder, true); } catch (IOException) { }
    }
}
