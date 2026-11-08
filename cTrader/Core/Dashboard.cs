/* *************************************************************************************
The dashboard's content, as in CDashboard in EAs/TradeRelayCommon.mqh. The cBot draws it
with chart controls; the tests don't draw it.
************************************************************************************* */

namespace TradeRelay
{
    public static class Dash
    {
        // Status levels, which set the colour of the status badge
        public const int DASH_OK = 0;
        public const int DASH_WARNING = 1;
        public const int DASH_ERROR = 2;
        public const int DASH_NEUTRAL = 3;

        public static readonly Colour Green = new Colour(46, 204, 113);
        public static readonly Colour Red = new Colour(235, 87, 87);

        public static Colour LevelColour(int level)
        {
            switch (level) {
                case DASH_OK:      return Green;
                case DASH_WARNING: return new Colour(243, 180, 40);
                case DASH_ERROR:   return Red;
            }
            return new Colour(150, 160, 172);
        }

        // Green for positive, red for negative, else the normal text colour (null)
        public static Colour? PnlColour(double value)
        {
            if (value > 0.005) return Green;
            if (value < -0.005) return Red;
            return null;
        }
    }

    public interface IDashboard
    {
        void Init(string title, string version, ENUM_DASHBOARD_CORNER corner, int scalePercent, Colour background, Colour text, Colour accent);

        // Starts the content for the next Render
        void Begin(string subtitle, string status, int level);
        void Section(string title);
        void Row(string label, string value, Colour? colour = null);
        void Text(string text, Colour? colour = null);
        void Render();
        void Destroy();
    }

    // For when nothing is drawn
    public sealed class NoDashboard : IDashboard
    {
        public void Init(string title, string version, ENUM_DASHBOARD_CORNER corner, int scalePercent, Colour background, Colour text, Colour accent) { }
        public void Begin(string subtitle, string status, int level) { }
        public void Section(string title) { }
        public void Row(string label, string value, Colour? colour = null) { }
        public void Text(string text, Colour? colour = null) { }
        public void Render() { }
        public void Destroy() { }
    }
}
