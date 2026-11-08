/* *************************************************************************************
The TradeRelay desktop app, as in EAs/TradeRelayCommon.mqh

The .cfg and .settings files are name=value lines between a header and an end record,
which tell a complete file from a damaged one. Names starting with @ aren't settings.
   TRCFG|1|revision
   Channel=...
   @LinkedAt=...
   END|revision

A receiver with a blank channel from the app is idle: it doesn't copy or manage
anything. Its existing copies stay open at their own s/l and t/p, and it takes them up
again if it is connected to the same channel, as their magic number comes from it.
************************************************************************************* */

using System.IO;
using System.Text;
using static TradeRelay.Mql;
using static TradeRelay.Protocol;

namespace TradeRelay
{
    public sealed partial class Receiver
    {
        private string glAppKey = "";          // the account the settings in force are for
        private string glAppText = "";         // the app's settings in force, "" = the parameters
        private long glAppRevision = 0;
        private long glAppLinkedAt = 0;        // copy only what the sender offered after this time (GMT, unix)
        private string glAppError = "";
        private ulong glAppChecked = 0;
        private ulong glAppStatusTime = 0;
        private bool glAppSettingsPending = false;
        private string glIdleReason = "";      // why this receiver isn't working, "" = it is

        public string IdleReason => glIdleReason;

        // <login>_<server>, with anything unsuited to a file name replaced. "" until the account is known.
        private string AppAccountKey()
        {
            if (B.Login <= 0 || B.Server == "") return "";
            return IntegerToString(B.Login) + "_" + FileSafe(B.Server);
        }

        private bool ReadCommonText(string path, out string text) => Protocol.ReadCommonText(B.CommonFolder, path, out text);

        private bool WriteCommonText(string path, string content) => Protocol.WriteCommonText(B.CommonFolder, path, content);

        // Back to the start, before the account is known. Until it is, a receiver which follows
        // the app doesn't know its settings, so it waits.
        private void ResetAppLink(bool useApp)
        {
            glAppKey = "";
            glAppText = "";
            glAppRevision = 0;
            glAppLinkedAt = 0;
            glAppError = "";
            glAppChecked = 0;
            glAppStatusTime = 0;
            glAppSettingsPending = false;
            glIdleReason = useApp ? "Waiting for the account details" : "";
        }

        // True if the app's settings for this account have changed, with their text ("" = none).
        // Looks once a second, but straight away if the account has changed. If the file goes
        // away, the settings in force stay until the cBot restarts.
        private bool AppSettingsChanged(string role, ref string text)
        {
            string key = AppAccountKey();
            if (key == "") return false;
            if (key == glAppKey && B.TickCount - glAppChecked < 1000) return false;
            glAppChecked = B.TickCount;

            string path = AppFile(key, role, "cfg");
            text = "";
            if (File.Exists(Path.Combine(B.CommonFolder, path)) && !ReadCommonText(path, out text)) return false;   // try again next time
            if (key == glAppKey && (text == "" || text == glAppText)) return false;

            glAppKey = key;
            glAppText = text;
            glAppSettingsPending = true;
            return true;
        }

        // For a receiver which doesn't follow the app: it still tells the app what it is doing
        private void NoteAppAccount()
        {
            string key = AppAccountKey();
            if (key == "" || key == glAppKey) return;

            glAppKey = key;
            glAppSettingsPending = true;
        }

        // Sets the settings from the text of a .cfg file. False, with the reason in glAppError,
        // if the file is damaged or has a setting this version of the cBot doesn't know.
        private bool ApplyAppSettings(string text)
        {
            glAppError = "";
            glAppRevision = 0;
            glAppLinkedAt = 0;
            long headerRevision = -1, endRevision = -2;

            foreach (string raw in text.Split('\n')) {
                string line = raw.TrimEnd();
                if (line == "") continue;

                if (line.StartsWith("TRCFG|")) {
                    string[] f = line.Split('|');
                    if (f.Length >= 3 && StringToInteger(f[1]) == TR_APP_PROTOCOL) headerRevision = StringToInteger(f[2]);
                    continue;
                }
                if (line.StartsWith("END|")) {
                    endRevision = StringToInteger(line.Substring(4));
                    continue;
                }

                int eq = line.IndexOf('=');
                if (eq <= 0) continue;
                string name = line.Substring(0, eq);
                string value = line.Substring(eq + 1);

                if (name == "@LinkedAt") {
                    glAppLinkedAt = StringToInteger(value);
                } else if (name[0] != '@' && !Cfg.Set(name, value)) {
                    glAppError = "the setting " + name + " isn't recognised or its value is out of range; update the cBot from the app";
                    return false;
                }
            }

            if (headerRevision < 0 || headerRevision != endRevision) {
                glAppError = "the settings file is damaged or from a different version";
                return false;
            }
            glAppRevision = headerRevision;
            return true;
        }

        private static string StatusLine(string name, string value)
        {
            return name + "=" + CleanText(value) + "\n";
        }

        // The start of the .status file, as the MT5 EAs write it, with the platform
        private string AppStatusCommon(string role, bool running, bool useApp, string status, string badge, int level)
        {
            var text = new StringBuilder("TRSTATUS|" + IntegerToString(TR_APP_PROTOCOL) + "\n");
            text.Append(StatusLine("role", role));
            text.Append(StatusLine("platform", "ctrader"));
            text.Append(StatusLine("version", TR_VERSION));
            text.Append(StatusLine("time", IntegerToString(B.TimeGMT)));
            text.Append(StatusLine("running", running ? "1" : "0"));
            text.Append(StatusLine("followsApp", useApp ? "1" : "0"));
            text.Append(StatusLine("rev", IntegerToString(glAppRevision)));
            text.Append(StatusLine("configError", glAppError));
            text.Append(StatusLine("status", status));
            text.Append(StatusLine("badge", badge));
            text.Append(StatusLine("level", IntegerToString(level)));
            text.Append(StatusLine("login", IntegerToString(B.Login)));
            text.Append(StatusLine("server", B.Server));
            text.Append(StatusLine("company", B.Company));
            text.Append(StatusLine("name", B.Name));
            text.Append(StatusLine("tradeMode", B.IsLive ? "real" : "demo"));
            text.Append(StatusLine("hedging", B.Hedging ? "1" : "0"));
            text.Append(StatusLine("connected", B.Connected ? "1" : "0"));
            text.Append(StatusLine("algoAllowed", "1"));   // a running cBot is allowed to trade
            text.Append(StatusLine("currency", B.Currency));
            text.Append(StatusLine("balance", DoubleToString(B.Balance, 2)));
            text.Append(StatusLine("equity", DoubleToString(B.Equity, 2)));
            text.Append(StatusLine("dataPath", ""));
            return text.ToString();
        }

        // Writes the settings in force for the app, if they have changed since the last time
        private void WriteAppSettingsInForce(string role, string settingsText)
        {
            if (!glAppSettingsPending || glAppKey == "") return;

            string revision = IntegerToString(glAppRevision);
            string text = "TRSET|" + IntegerToString(TR_APP_PROTOCOL) + "|" + revision + "\n" + settingsText + "END|" + revision + "\n";
            if (WriteCommonText(AppFile(glAppKey, role, "settings"), text)) glAppSettingsPending = false;
        }
    }
}
