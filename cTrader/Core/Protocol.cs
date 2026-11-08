/* *************************************************************************************
The files TradeRelay's parts share, as in EAs/TradeRelayCommon.mqh.

The sender writes a snapshot of its open positions and pending orders to a file in the
terminals' shared Common\Files\TradeRelay folder, several times a second. The
receiver reads that snapshot and makes its own account match it.

Snapshot format: one record per line, fields separated by |
   HDR|version|channel|sequence|time (GMT, unix)|ready (0/1)|login|balance|equity|currency|all at market (0/1)
   SYM|symbol|profit currency|spread|commission distance|contract size
   ITEM|id|symbol|type|volume|initial volume|price|sl|tp|signal age|expiry seconds|c:comment
   END|sequence

The id is the position identifier for positions and the ticket for orders. These
are the same number in MT5, so an order keeps its id when it fills.

Signal age is the number of seconds since the sender started offering the trade
for copying, or -1 if receivers should manage existing copies of it but not open
new ones (e.g. it was already open when the sender started, or it is still
waiting for a s/l).

The app and the receivers talk through small files in Common\Files\TradeRelay\app,
named <login>_<server>.<role>.<kind>. A cTrader account's server is cTrader-<broker>.
   .cfg       written by the app: this account's settings, in place of the parameters
   .status    written by the receiver once a second: what it is doing now
   .settings  written by the receiver when its settings change: the settings in force
************************************************************************************* */

using System;
using System.IO;
using System.Text;

namespace TradeRelay
{
    public static class Protocol
    {
        public const string TR_VERSION = "2.40";    // must match TR_VERSION in EAs/TradeRelayCommon.mqh
        public const int TR_PROTOCOL_VERSION = 2;
        public const int TR_APP_PROTOCOL = 1;
        public const string TR_FOLDER = "TradeRelay";
        public const string TR_COMMENT_PREFIX = "TR|";

        public static string SnapshotFile(string channel)
        {
            return Path.Combine(TR_FOLDER, channel + ".txt");
        }

        // Channel names become file names, so only allow letters, digits, - and _
        public static bool IsValidChannel(string channel)
        {
            if (string.IsNullOrEmpty(channel) || channel.Length > 32) return false;
            foreach (char c in channel) {
                bool ok = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_' || c == '-';
                if (!ok) return false;
            }
            return true;
        }

        // Anything unsuited to a file name, replaced with _
        public static string FileSafe(string value)
        {
            var result = new StringBuilder(value.Length);
            foreach (char c in value) {
                bool ok = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_' || c == '-';
                result.Append(ok ? c : '_');
            }
            return result.ToString();
        }

        public static string AppFile(string key, string role, string kind)
        {
            return Path.Combine(TR_FOLDER, "app", key + "." + role + "." + kind);
        }

        // Reads a file in the Common folder, while others may be writing it. False if it can't be opened.
        public static bool ReadCommonText(string folder, string path, out string text)
        {
            text = "";
            try {
                using (var stream = new FileStream(Path.Combine(folder, path), FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
                using (var reader = new StreamReader(stream, new UTF8Encoding(false))) {
                    text = reader.ReadToEnd();
                }
                return true;
            } catch (IOException) {
                return false;
            } catch (UnauthorizedAccessException) {
                return false;
            }
        }

        // Writes to a temporary file and moves it into place, so that a reader never sees it half-written
        public static bool WriteCommonText(string folder, string path, string content)
        {
            string full = Path.Combine(folder, path);
            string temp = full + ".tmp";
            try {
                Directory.CreateDirectory(Path.GetDirectoryName(full));
                File.WriteAllText(temp, content, new UTF8Encoding(false));
                File.Move(temp, full, true);
                return true;
            } catch (IOException) {
                return false;
            } catch (UnauthorizedAccessException) {
                return false;
            }
        }
    }
}
