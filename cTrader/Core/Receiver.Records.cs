/* *************************************************************************************
Records kept so that they survive restarts. The EA keeps them in the terminal's global
variables; here they are lines in Common\Files\TradeRelay\ctrader\<account>.<magic>.records,
under the same names:
   TR.<magic>.done.<sender id>   sender trade already copied or skipped
   TR.<magic>.buf.<sender id>    s/l adjustment
   TR.<magic>.base.<sender id>   sender's s/l when the s/l adjustment was worked out
   TR.<magic>.tpb.<sender id>    t/p adjustment
   TR.<magic>.tpbase.<sender id> sender's t/p when the t/p adjustment was worked out
   TR.<magic>.ivol.<sender id>   lots this account opened
   TR.<magic>.map.<ticket>       sender id, for copies whose comment doesn't hold it
   TR.<magic>.lim.<ticket>       order is a slippage/offset order for a sender position
************************************************************************************* */

using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;
using static TradeRelay.Mql;
using static TradeRelay.Protocol;

namespace TradeRelay
{
    public sealed partial class Receiver
    {
        private readonly Dictionary<string, double> glRecords = new Dictionary<string, double>();
        private string glRecordsFile = "";
        private bool glRecordsDirty = false;

        // The records for this account and magic number, loaded when either changes
        private Dictionary<string, double> Records()
        {
            string key = AppAccountKey();
            string file = Path.Combine(TR_FOLDER, "ctrader", (key == "" ? "unknown" : key) + "." + IntegerToString(glMagic) + ".records");
            if (file == glRecordsFile) return glRecords;

            FlushRecords();
            glRecords.Clear();
            glRecordsFile = file;
            if (ReadCommonText(file, out string text)) {
                foreach (string raw in text.Split('\n')) {
                    string line = raw.TrimEnd();
                    int eq = line.IndexOf('=');
                    if (eq > 0) glRecords[line.Substring(0, eq)] = StringToDouble(line.Substring(eq + 1));
                }
            }
            return glRecords;
        }

        // Saves the records if they have changed. Once a pass, so that a pass's changes go together.
        private void FlushRecords()
        {
            if (!glRecordsDirty || glRecordsFile == "") return;

            var text = new StringBuilder();
            foreach (KeyValuePair<string, double> record in glRecords) {
                text.Append(record.Key).Append('=').Append(record.Value.ToString("R", CultureInfo.InvariantCulture)).Append('\n');
            }
            if (WriteCommonText(glRecordsFile, text.ToString())) glRecordsDirty = false;
        }

        private string GVName(string kind, ulong id)
        {
            return "TR." + IntegerToString(glMagic) + "." + kind + "." + IdToString(id);
        }

        private bool RecordExists(string kind, ulong id) => Records().ContainsKey(GVName(kind, id));

        private bool TryGetRecord(string kind, ulong id, out double value) => Records().TryGetValue(GVName(kind, id), out value);

        private void SetRecord(string kind, ulong id, double value)
        {
            Records()[GVName(kind, id)] = value;
            glRecordsDirty = true;
        }

        private void DeleteRecord(string kind, ulong id)
        {
            if (Records().Remove(GVName(kind, id))) glRecordsDirty = true;
        }

        private bool IsDone(ulong senderId)
        {
            return RecordExists("done", senderId);
        }

        private void SetDone(ulong senderId)
        {
            SetRecord("done", senderId, B.TimeCurrent);
        }

        private void ClearDone(ulong senderId)
        {
            DeleteRecord("done", senderId);
        }

        private void SaveBuffer(ulong senderId, double buffer, double baseSL)
        {
            SetRecord("buf", senderId, buffer);
            SetRecord("base", senderId, baseSL);
        }

        private bool LoadBuffer(ulong senderId, out double buffer, out double baseSL)
        {
            baseSL = 0;
            return TryGetRecord("buf", senderId, out buffer) & TryGetRecord("base", senderId, out baseSL);
        }

        private void SaveTPBuffer(ulong senderId, double buffer, double baseTP)
        {
            SetRecord("tpb", senderId, buffer);
            SetRecord("tpbase", senderId, baseTP);
        }

        private bool LoadTPBuffer(ulong senderId, out double buffer, out double baseTP)
        {
            baseTP = 0;
            return TryGetRecord("tpb", senderId, out buffer) & TryGetRecord("tpbase", senderId, out baseTP);
        }

        private ulong MappedSenderId(long ticket)
        {
            return TryGetRecord("map", (ulong)ticket, out double value) ? (ulong)value : 0;
        }

        // Deletes records for sender trades which have closed, and for tickets which no longer exist
        private void CleanUp()
        {
            string prefix = "TR." + IntegerToString(glMagic) + ".";
            var tickets = new HashSet<long>(B.Positions().Select(position => position.Ticket).Concat(B.Orders().Select(order => order.Ticket)));
            var toDelete = new List<string>();

            foreach (string name in Records().Keys) {
                if (!name.StartsWith(prefix)) continue;

                string rest = name.Substring(prefix.Length);
                int dot = rest.IndexOf('.');
                if (dot < 0) continue;
                string kind = rest.Substring(0, dot);
                ulong id = (ulong)StringToInteger(rest.Substring(dot + 1));

                bool keep;
                if (kind == "map" || kind == "lim") {
                    keep = tickets.Contains((long)id);
                } else {
                    keep = (FindSenderItem(id) >= 0 || HasCopy(id));
                }
                if (!keep) toDelete.Add(name);
            }

            foreach (string name in toDelete) glRecords.Remove(name);
            if (toDelete.Count > 0) glRecordsDirty = true;

            PruneRetries();

            // Hourly, allow one-off messages to repeat and re-check symbol mappings
            if (B.TimeLocal - glLastLogReset >= 3600) {
                glLogged.Clear();
                glResolved.Clear();
                glLastLogReset = B.TimeLocal;
            }
        }
    }
}
