/* *************************************************************************************
The dashboard, drawn with cTrader's chart controls: a header with the title, status badge
and subtitle, then the receiver's sections and rows, as the MT5 receiver draws them.
Clicking the header collapses or expands it.
************************************************************************************* */

using System;
using System.Collections.Generic;
using System.Linq;
using cAlgo.API;
using TradeRelay;

namespace cAlgo.Robots
{
    internal sealed class ChartDashboard : IDashboard
    {
        private enum Kind { Section, Row, Text }

        private sealed class Item
        {
            public Kind Kind;
            public string Label = "";
            public string Value = "";
            public Colour? Colour;
        }

        private readonly Robot robot;
        private Border root;
        private bool collapsed;
        private double scale = 1;
        private ENUM_DASHBOARD_CORNER corner;
        private string title = "", version = "";
        private Colour background, text, accent;

        // Content for the next Render
        private string subtitle = "", status = "";
        private int level;
        private readonly List<Item> items = new List<Item>();

        public event Action Clicked;

        public ChartDashboard(Robot robot)
        {
            this.robot = robot;
        }

        private static Color ToColor(Colour colour) => Color.FromArgb(255, colour.R, colour.G, colour.B);

        private double Px(double value) => Math.Round(value * scale);

        public void Init(string title, string version, ENUM_DASHBOARD_CORNER corner, int scalePercent, Colour background, Colour text, Colour accent)
        {
            this.title = title;
            this.version = version;
            this.corner = corner;
            scale = Math.Max(50, Math.Min(300, scalePercent)) / 100.0;
            this.background = background;
            this.text = text;
            this.accent = accent;
        }

        public void Begin(string subtitle, string status, int level)
        {
            this.subtitle = subtitle;
            this.status = status;
            this.level = level;
            items.Clear();
        }

        public void Section(string title) => items.Add(new Item { Kind = Kind.Section, Label = title });
        public void Row(string label, string value, Colour? colour = null) => items.Add(new Item { Kind = Kind.Row, Label = label, Value = value, Colour = colour });
        public void Text(string value, Colour? colour = null) => items.Add(new Item { Kind = Kind.Text, Value = value, Colour = colour });

        private TextBlock Label(string value, Colour colour, double size, bool bold = false)
        {
            return new TextBlock {
                Text = value,
                ForegroundColor = ToColor(colour),
                FontSize = Px(size),
                FontWeight = bold ? FontWeight.Bold : FontWeight.Normal,
            };
        }

        public void Render()
        {
            Colour header = Colour.Mix(background, text, 0.07);
            Colour muted = Colour.Mix(text, background, 0.42);
            Colour statusColour = Dash.LevelColour(level);
            double width = Px(384);

            // Header: accent bar, title and version, subtitle, and the status badge on the right
            var titleLine = new StackPanel { Orientation = Orientation.Horizontal };
            titleLine.AddChild(Label(title, text, 16, true));
            titleLine.AddChild(new TextBlock { Text = " " + version, ForegroundColor = ToColor(muted), FontSize = Px(11), VerticalAlignment = VerticalAlignment.Bottom });

            var titles = new StackPanel { Orientation = Orientation.Vertical, Width = width - Px(140) };
            titles.AddChild(titleLine);
            var subtitleText = Label(subtitle, muted, 12);
            subtitleText.TextWrapping = TextWrapping.NoWrap;
            titles.AddChild(subtitleText);

            var badge = new Border {
                BackgroundColor = ToColor(Colour.Mix(header, statusColour, 0.20)),
                CornerRadius = Px(11),
                Padding = new Thickness(Px(10), Px(3), Px(10), Px(3)),
                VerticalAlignment = VerticalAlignment.Top,
                HorizontalAlignment = HorizontalAlignment.Right,
                Child = Label("● " + status.ToUpperInvariant(), statusColour, 11, true),
            };

            var headerLine = new StackPanel { Orientation = Orientation.Horizontal };
            headerLine.AddChild(new Border { Width = Px(3), Height = Px(30), BackgroundColor = ToColor(accent), Margin = new Thickness(0, 0, Px(10), 0) });
            headerLine.AddChild(titles);
            headerLine.AddChild(badge);

            var headerButton = new Button {
                Content = headerLine,
                BackgroundColor = ToColor(header),
                BorderThickness = 0,
                CornerRadius = Px(9),
                Padding = new Thickness(Px(12), Px(10), Px(12), Px(10)),
                HorizontalContentAlignment = HorizontalAlignment.Left,
            };
            headerButton.Click += args => {
                collapsed = !collapsed;
                Clicked?.Invoke();
            };

            var panel = new StackPanel { Orientation = Orientation.Vertical };
            panel.AddChild(headerButton);

            if (!collapsed) {
                var body = new StackPanel { Orientation = Orientation.Vertical, Margin = new Thickness(Px(14), Px(2), Px(14), Px(10)) };
                double labelWidth = Px(108);
                foreach (Item item in items) {
                    if (item.Kind == Kind.Section) {
                        var caption = Label(item.Label.ToUpperInvariant(), Colour.Mix(accent, text, 0.25), 10, true);
                        caption.Margin = new Thickness(0, Px(10), 0, Px(4));
                        body.AddChild(caption);
                    } else if (item.Kind == Kind.Row) {
                        var row = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 0, 0, Px(3)) };
                        var label = Label(item.Label, muted, 12);
                        label.Width = labelWidth;
                        row.AddChild(label);
                        var value = Label(item.Value, item.Colour ?? text, 12);
                        value.Width = width - 2 * Px(14) - labelWidth;
                        value.TextWrapping = TextWrapping.Wrap;
                        row.AddChild(value);
                        body.AddChild(row);
                    } else {
                        var line = Label(item.Value, item.Colour ?? muted, 11);
                        line.TextWrapping = TextWrapping.Wrap;
                        line.Margin = new Thickness(0, 0, 0, Px(3));
                        body.AddChild(line);
                    }
                }
                panel.AddChild(body);
            }

            bool top = corner == ENUM_DASHBOARD_CORNER.DASHBOARD_TOP_LEFT || corner == ENUM_DASHBOARD_CORNER.DASHBOARD_TOP_RIGHT;
            bool left = corner == ENUM_DASHBOARD_CORNER.DASHBOARD_TOP_LEFT || corner == ENUM_DASHBOARD_CORNER.DASHBOARD_BOTTOM_LEFT;
            var next = new Border {
                Child = panel,
                Width = width,
                BackgroundColor = ToColor(background),
                CornerRadius = Px(9),
                Margin = new Thickness(Px(10), Px(top ? 24 : 10), Px(10), Px(10)),
                HorizontalAlignment = left ? HorizontalAlignment.Left : HorizontalAlignment.Right,
                VerticalAlignment = top ? VerticalAlignment.Top : VerticalAlignment.Bottom,
            };

            // Replace the panel in one step, so that it doesn't flicker
            robot.Chart.AddControl(next);
            if (root != null) robot.Chart.RemoveControl(root);
            root = next;
        }

        public void Destroy()
        {
            if (root != null) robot.Chart.RemoveControl(root);
            root = null;
        }
    }
}
