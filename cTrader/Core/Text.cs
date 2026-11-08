/* *************************************************************************************
Text formatting and settings lists, as in EAs/TradeRelayCommon.mqh
************************************************************************************* */

using System;
using System.Collections.Generic;
using System.Globalization;

namespace TradeRelay
{
    public static class Text
    {
        // " · ", as a separator in dashboard values
        public static string Sep()
        {
            return " · ";
        }

        public static string Joined(string text, string addition)
        {
            if (addition == "") return text;
            return (text == "") ? addition : text + Sep() + addition;
        }

        // A number without trailing zeros: 0.5, 2, 1.25
        public static string Num(double value, int maxDigits = 2)
        {
            string text = Mql.DoubleToString(value, maxDigits);
            if (text.Contains('.')) text = text.TrimEnd('0').TrimEnd('.');
            return text;
        }

        // 12,345.67
        public static string Money(double value, int digits = 2)
        {
            string text = Mql.DoubleToString(Math.Abs(value), digits);
            int dot = text.IndexOf('.');
            string whole = (dot >= 0) ? text.Substring(0, dot) : text;
            string fraction = (dot >= 0) ? text.Substring(dot) : "";

            string grouped = "";
            int len = whole.Length;
            for (int i = 0; i < len; i++) {
                if (i > 0 && (len - i) % 3 == 0) grouped += ",";
                grouped += whole[i];
            }
            return (value < 0 ? "-" : "") + grouped + fraction;
        }

        // +12.50 / -3.20
        public static string SignedMoney(double value)
        {
            return (value > 0 ? "+" : "") + Money(value);
        }

        public static string Capitalised(string text)
        {
            if (text == "") return text;
            return text.Substring(0, 1).ToUpperInvariant() + text.Substring(1);
        }

        public static string TimeAgo(long seconds)
        {
            if (seconds < 0) seconds = 0;
            if (seconds < 120) return seconds.ToString(CultureInfo.InvariantCulture) + "s ago";
            if (seconds < 7200) return (seconds / 60).ToString(CultureInfo.InvariantCulture) + " min ago";
            return (seconds / 3600).ToString(CultureInfo.InvariantCulture) + " h ago";
        }

        // Parses a list such as "EURUSD,GBPUSD" or "!EURUSD,GBPUSD". A leading ! means
        // everything except the listed entries. Entries keep their case.
        public static void ParseFilterList(string spec, List<string> entries, out bool exclude)
        {
            entries.Clear();
            spec = Mql.Trim(spec);
            exclude = spec.StartsWith("!", StringComparison.Ordinal);
            if (exclude) spec = spec.Substring(1);
            spec = spec.Replace(";", ",");

            foreach (string part in spec.Split(',')) {
                string entry = Mql.Trim(part);
                if (entry != "") entries.Add(entry);
            }
        }

        // Exact, case-sensitive match against a list from ParseFilterList. An empty list matches everything.
        public static bool PassesFilterList(string value, List<string> entries, bool exclude)
        {
            if (entries.Count == 0) return true;
            bool listed = entries.Contains(value);
            return exclude ? !listed : listed;
        }

        // Parses a list of NAME=value pairs, such as "XAUUSD=0.1,GER40=1". Names are stored
        // in upper case. Returns false if the list is malformed.
        public static bool ParseKeyValues(string spec, Dictionary<string, double> values)
        {
            values.Clear();
            foreach (string part in (spec ?? "").Replace(";", ",").Split(',')) {
                string entry = Mql.Trim(part);
                if (entry == "") continue;

                string[] kv = entry.Split('=');
                if (kv.Length != 2) return false;
                string key = Mql.Trim(kv[0]);
                string value = Mql.Trim(kv[1]);
                if (key == "" || value == "") return false;
                values.TryAdd(key.ToUpperInvariant(), Mql.StringToDouble(value));   // the first wins, as in the EA
            }
            return true;
        }

        public static double LookupValue(string key, Dictionary<string, double> values, double fallback)
        {
            return values.TryGetValue(key.ToUpperInvariant(), out double value) ? value : fallback;
        }
    }
}
