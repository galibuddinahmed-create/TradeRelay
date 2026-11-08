/* *************************************************************************************
TradeRelay Receiver for cTrader

Copies the trades of a TradeRelay Sender in an MT5 terminal on the same computer. The
receiver's logic is in cTrader\Core (a port of the MT5 receiver); this is the cBot that
runs it. It needs full access, to read the sender's files in MT5's shared folder and to
write its own beside them for the TradeRelay app.
************************************************************************************* */

using System;
using cAlgo.API;
using TradeRelay;

namespace cAlgo.Robots
{
    [Robot(AccessRights = AccessRights.FullAccess, TimeZone = TimeZones.UTC)]
    public partial class TradeRelayReceiver : Robot
    {
        private Receiver receiver;
        private string lastError = "";
        private DateTime lastErrorTime = DateTime.MinValue;

        protected override void OnStart()
        {
            var dashboard = new ChartDashboard(this);
            receiver = new Receiver(new CTraderBroker(this), dashboard, ReadInputs());
            dashboard.Clicked += () => receiver.OnDashboardClick();
            if (!receiver.OnInit()) Stop();
        }

        protected override void OnTimer()
        {
            // A problem in one pass is reported, but doesn't stop the receiver managing its copies
            try {
                receiver.OnTimer();
            } catch (Exception e) {
                string error = e.GetType().Name + ": " + e.Message;
                if (error != lastError || DateTime.UtcNow - lastErrorTime > TimeSpan.FromMinutes(1)) {
                    Print("{0}", "Error: " + error + "\n" + e.StackTrace);
                    lastError = error;
                    lastErrorTime = DateTime.UtcNow;
                }
            }
        }

        protected override void OnStop()
        {
            receiver?.OnDeinit();
        }
    }
}
