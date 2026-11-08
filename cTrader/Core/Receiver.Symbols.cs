using System;
using System.Text;

namespace TradeRelay
{
    public sealed partial class Receiver
    {
        /* *************************************************************************************
        Symbol mapping
        ************************************************************************************* */

        private bool ParseSymbolMap(string map)
        {
            glMapSender.Clear();
            glMapReceiver.Clear();

            foreach (string part in (map ?? "").Replace(";", ",").Split(',')) {
                string entry = Mql.Trim(part);
                if (entry == "") continue;

                string[] kv = entry.Split('=');
                if (kv.Length != 2) return false;
                string from = Mql.Trim(kv[0]);
                string to = Mql.Trim(kv[1]);
                if (from == "" || to == "") return false;

                glMapSender.Add(from.ToUpperInvariant());
                glMapReceiver.Add(to);
            }
            return true;
        }

        private string ResolveSymbol(string senderSymbol)
        {
            if (glResolved.TryGetValue(senderSymbol, out string resolved)) return resolved;

            string result = FindReceiverSymbol(senderSymbol);
            if (result != "" && result != senderSymbol) B.Print("The sender's " + senderSymbol + " is copied as " + result);

            glResolved[senderSymbol] = result;
            return result;
        }

        private static string AlphaNumeric(string value)
        {
            var result = new StringBuilder();
            foreach (char c in value.ToUpperInvariant()) {
                if ((c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')) result.Append(c);
            }
            return result.ToString();
        }

        // Six letters at the start of the name, e.g. EURUSD in EURUSDC or EURUSD.r
        private static bool IsForexName(string letters)
        {
            if (letters.Length < 6) return false;
            for (int i = 0; i < 6; i++) {
                if (letters[i] < 'A' || letters[i] > 'Z') return false;
            }
            return true;
        }

        private string FindReceiverSymbol(string senderSymbol)
        {
            // 1. CustomSymbolMappings
            string upper = senderSymbol.ToUpperInvariant();
            for (int i = 0; i < glMapSender.Count; i++) {
                if (glMapSender[i] == upper) return glMapReceiver[i];
            }

            // 2. The same name
            if (B.GetSymbol(senderSymbol) != null) return senderSymbol;

            // 3. ForexSymbolSuffix, if set: the six-letter pair plus this account's suffix
            string target = AlphaNumeric(senderSymbol);
            string suffix = Mql.Trim(Cfg.ForexSymbolSuffix);
            if (suffix != "" && IsForexName(target)) {
                string lowerSuffix = suffix.ToLowerInvariant();
                if (lowerSuffix == "none" || lowerSuffix == "(none)") suffix = "";
                string candidate = target.Substring(0, 6) + suffix;
                return (B.GetSymbol(candidate) != null) ? candidate : "";
            }

            // 4. Automatic: the closest name where one starts with the other, ignoring
            //    punctuation, with the same profit currency, e.g. EURUSDC -> EURUSD, US30 -> US30.cash.
            //    cTrader has no Market Watch selection, so a tie goes to the first found.
            if (target.Length < 3) return "";

            string profitCurrency = "";
            int s = FindSenderSymbol(senderSymbol);
            if (s >= 0) profitCurrency = glSnapSymbols[s].profitCurrency;

            string best = "";
            int bestDiff = 100;
            foreach (string name in B.SymbolNames()) {
                string candidate = AlphaNumeric(name);
                if (candidate.Length < 3) continue;
                if (!candidate.StartsWith(target, StringComparison.Ordinal) && !target.StartsWith(candidate, StringComparison.Ordinal)) continue;

                int diff = Math.Abs(candidate.Length - target.Length);
                if (diff > 5 || diff >= bestDiff) continue;

                SymbolInfo info = B.GetSymbol(name);
                if (info == null) continue;
                if (profitCurrency != "" && info.ProfitCurrency != profitCurrency) continue;
                if (info.TradingDisabled) continue;

                best = name;
                bestDiff = diff;
            }
            return best;
        }
    }
}
