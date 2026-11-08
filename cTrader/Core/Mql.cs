/* *************************************************************************************
The parts of MQL5 that the receiver's code relies on, so that the C# port reads like
EAs/TradeRelay Receiver.mq5 and behaves the same: order types as MT5 numbers them,
lenient number parsing, and colours as red,green,blue.
************************************************************************************* */

using System;
using System.Globalization;

namespace TradeRelay
{
    public static class Mql
    {
        // MT5's order types. Copies and sender trades use these numbers throughout, and in
        // the files the app reads.
        public const int ORDER_TYPE_BUY = 0;
        public const int ORDER_TYPE_SELL = 1;
        public const int ORDER_TYPE_BUY_LIMIT = 2;
        public const int ORDER_TYPE_SELL_LIMIT = 3;
        public const int ORDER_TYPE_BUY_STOP = 4;
        public const int ORDER_TYPE_SELL_STOP = 5;

        // As MQL's StringToInteger: the leading whole number, else 0
        public static long StringToInteger(string value)
        {
            value = (value ?? "").Trim();
            int end = 0;
            if (end < value.Length && (value[end] == '-' || value[end] == '+')) end++;
            while (end < value.Length && char.IsDigit(value[end])) end++;
            return long.TryParse(value.Substring(0, end), NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture, out long result) ? result : 0;
        }

        // As MQL's StringToDouble: the leading number, else 0
        public static double StringToDouble(string value)
        {
            value = (value ?? "").Trim();
            for (int end = value.Length; end > 0; end--) {
                if (double.TryParse(value.Substring(0, end), NumberStyles.Float, CultureInfo.InvariantCulture, out double result)) return result;
            }
            return 0;
        }

        public static string DoubleToString(double value, int digits)
        {
            return Math.Round(value, digits, MidpointRounding.AwayFromZero).ToString("F" + digits, CultureInfo.InvariantCulture);
        }

        public static double NormalizeDouble(double value, int digits)
        {
            return Math.Round(value, Math.Max(0, Math.Min(15, digits)), MidpointRounding.AwayFromZero);
        }

        public static bool SettingToBool(string value)
        {
            return value == "true" || value == "1";
        }

        // A date typed in cTrader's parameters, such as 2026.01.31 or 2026.01.31 08:00, as unix
        // seconds. Blank or unreadable = 0, i.e. not set.
        public static long ParseDate(string value)
        {
            value = (value ?? "").Trim();
            if (value == "") return 0;
            string[] formats = { "yyyy.MM.dd", "yyyy.MM.dd HH:mm", "yyyy.MM.dd HH:mm:ss", "yyyy-MM-dd", "yyyy-MM-dd HH:mm", "yyyy-MM-dd HH:mm:ss" };
            if (!DateTime.TryParseExact(value, formats, CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal | DateTimeStyles.AdjustToUniversal, out DateTime date)) return 0;
            return new DateTimeOffset(date, TimeSpan.Zero).ToUnixTimeSeconds();
        }

        // As MQL's TimeToString: with the date, or the time of day only
        public static string TimeToString(long time, bool withDate = true)
        {
            DateTime value = DateTimeOffset.FromUnixTimeSeconds(Math.Max(0, time)).UtcDateTime;
            return value.ToString(withDate ? "yyyy.MM.dd HH:mm:ss" : "HH:mm:ss", CultureInfo.InvariantCulture);
        }

        // Buy, buy-limit and buy-stop
        public static bool IsBuyType(int type)
        {
            return type == ORDER_TYPE_BUY || type == ORDER_TYPE_BUY_LIMIT || type == ORDER_TYPE_BUY_STOP;
        }

        public static string Trim(string value)
        {
            return (value ?? "").Trim();
        }

        public static string IdToString(ulong id)
        {
            return id.ToString(CultureInfo.InvariantCulture);
        }

        public static string IntegerToString(long value)
        {
            return value.ToString(CultureInfo.InvariantCulture);
        }

        // Removes characters which would break the snapshot and status formats
        public static string CleanText(string value)
        {
            return (value ?? "").Replace("|", "/").Replace("\r", " ").Replace("\n", " ");
        }
    }

    // A colour as the app writes it: red,green,blue
    public readonly struct Colour : IEquatable<Colour>
    {
        public readonly byte R, G, B;

        public Colour(int r, int g, int b)
        {
            R = (byte)Math.Max(0, Math.Min(255, r));
            G = (byte)Math.Max(0, Math.Min(255, g));
            B = (byte)Math.Max(0, Math.Min(255, b));
        }

        public static Colour Parse(string value)
        {
            string[] parts = (value ?? "").Split(',');
            if (parts.Length != 3) return new Colour(0, 0, 0);
            return new Colour((int)Mql.StringToInteger(parts[0]), (int)Mql.StringToInteger(parts[1]), (int)Mql.StringToInteger(parts[2]));
        }

        // Blends two colours: weight 0 = a, 1 = b
        public static Colour Mix(Colour a, Colour b, double weight)
        {
            return new Colour((int)Math.Round(a.R + (b.R - a.R) * weight), (int)Math.Round(a.G + (b.G - a.G) * weight), (int)Math.Round(a.B + (b.B - a.B) * weight));
        }

        public bool Equals(Colour other) => R == other.R && G == other.G && B == other.B;
        public override bool Equals(object obj) => obj is Colour other && Equals(other);
        public override int GetHashCode() => (R << 16) | (G << 8) | B;
        public override string ToString() => $"{R},{G},{B}";
    }
}
