# Aether Shell — a Cairo-style desktop layer for Windows.
# It hides the Windows taskbar and shows its own bar and launcher.
# Exit to Windows puts the normal desktop back.
# It does not replace the login shell.
$ErrorActionPreference = "Stop"
$log = Join-Path $env:TEMP "AetherShell.log"
function Write-Log($msg) {
    Add-Content -Path $log -Value ("{0}  {1}" -f (Get-Date -Format "HH:mm:ss"), $msg)
}

try {
Add-Type -TypeDefinition @"
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;

public static class AetherShellNative {
    public delegate bool EnumProc(IntPtr hWnd, IntPtr lParam);

    [DllImport("user32.dll")] public static extern bool SetProcessDpiAwarenessContext(IntPtr v);
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr l);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassName(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] public static extern bool IsWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int c);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr h, int i);
    [DllImport("user32.dll")] public static extern bool SystemParametersInfo(uint a, uint p, ref RECT r, uint f);
    [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
    [DllImport("gdi32.dll")] public static extern IntPtr CreateRectRgn(int l, int t, int r, int b);
    [DllImport("gdi32.dll")] public static extern IntPtr CreateRoundRectRgn(int l, int t, int r, int b, int w, int h);
    [DllImport("user32.dll")] public static extern int SetWindowRgn(IntPtr h, IntPtr rgn, bool redraw);

    [StructLayout(LayoutKind.Sequential)]
    public struct RECT { public int Left, Top, Right, Bottom; }

    public class WinItem {
        public IntPtr Handle;
        public string Title;
    }

    static EnumProc _enum;

    public static void EnableDpi() {
        try { SetProcessDpiAwarenessContext(new IntPtr(-4)); } catch { }
    }

    public static void ForEachTaskbar(Action<IntPtr> act) {
        _enum = (h, l) => {
            var sb = new StringBuilder(256);
            GetClassName(h, sb, sb.Capacity);
            var name = sb.ToString();
            if (name == "Shell_TrayWnd" || name == "Shell_SecondaryTrayWnd") act(h);
            return true;
        };
        EnumWindows(_enum, IntPtr.Zero);
    }

    static readonly Dictionary<IntPtr, RECT> SavedBars = new Dictionary<IntPtr, RECT>();

    public static void HideTaskbars() {
        ForEachTaskbar(h => {
            RECT r;
            if (GetRect(h, out r)) {
                int barH = r.Bottom - r.Top;
                if (!SavedBars.ContainsKey(h) && barH > 10 && barH < 500 && r.Top > -200) SavedBars[h] = r;
            }
            IntPtr empty = CreateRectRgn(0, 0, 0, 0);
            SetWindowRgn(h, empty, true);
            ShowWindow(h, 0);
            if (SavedBars.ContainsKey(h)) {
                RECT s = SavedBars[h];
                SetWindowPos(h, IntPtr.Zero, s.Left, s.Top + 5000, s.Right - s.Left, s.Bottom - s.Top, 0x0010);
            }
        });
    }

    public static void ShowTaskbars() {
        ForEachTaskbar(h => {
            SetWindowRgn(h, IntPtr.Zero, true);
            if (SavedBars.ContainsKey(h)) {
                RECT s = SavedBars[h];
                SetWindowPos(h, IntPtr.Zero, s.Left, s.Top, s.Right - s.Left, s.Bottom - s.Top, 0x0040 | 0x0010);
            }
            ShowWindow(h, 5);
        });
        SavedBars.Clear();
    }

    public static RECT GetWorkArea() {
        RECT r = new RECT();
        SystemParametersInfo(0x0030, 0, ref r, 0);
        return r;
    }

    public static void SetWorkArea(RECT r) {
        SystemParametersInfo(0x002F, 0, ref r, 0x03);
    }

    public static List<WinItem> Windows(uint selfPid) {
        var list = new List<WinItem>();
        _enum = (h, l) => {
            if (!IsWindowVisible(h)) return true;
            var cls = new StringBuilder(256);
            GetClassName(h, cls, cls.Capacity);
            var cname = cls.ToString();
            if (cname == "Shell_TrayWnd" || cname == "Shell_SecondaryTrayWnd" || cname == "Progman" || cname == "WorkerW") return true;
            int ex = GetWindowLong(h, -20);
            if ((ex & 0x80) != 0 && (ex & 0x40000) == 0) return true;
            var title = new StringBuilder(512);
            GetWindowText(h, title, title.Capacity);
            var text = title.ToString().Trim();
            if (text.Length == 0 || text.IndexOf('\\') >= 0) return true;
            uint pid;
            GetWindowThreadProcessId(h, out pid);
            if (pid == selfPid) return true;
            list.Add(new WinItem { Handle = h, Title = text });
            return true;
        };
        EnumWindows(_enum, IntPtr.Zero);
        return list;
    }

    public static void Activate(IntPtr h) {
        if (!IsWindow(h)) return;
        ShowWindow(h, IsIconic(h) ? 9 : 5);
        SetForegroundWindow(h);
    }

    public class Spot {
        public int X, Y, W, H, ClockX, ExitX, DockX, DockY, DockW, DockH, AreaTop, AreaRight, AreaBottom;
    }

    public static Spot Layout(int left, int top, int width, int height) {
        var s = new Spot();
        s.X = left;
        s.Y = top;
        s.W = width;
        s.H = 42;
        s.ClockX = left + Math.Max(0, (width - 180) / 2);
        s.ExitX = left + Math.Max(8, width - 158);
        s.DockW = Math.Min(768, Math.Max(640, width - 80));
        s.DockH = 68;
        s.DockX = left + Math.Max(0, (width - s.DockW) / 2);
        s.DockY = top + height - s.DockH - 22;
        s.AreaTop = top;
        s.AreaRight = left + width;
        s.AreaBottom = s.DockY - 12;
        return s;
    }

    public static int Center(int dockX, int dockW, int menuW) {
        return dockX + Math.Max(12, (dockW - menuW) / 2);
    }

    public static int MenuTop(int dockTop, int menuHeight) {
        int y = dockTop - menuHeight - 12;
        return y < 50 ? 50 : y;
    }

    public static void RoundBox(IntPtr h, int w, int hgt, int radius) {
        if (!IsWindow(h) || w < 20 || hgt < 20) return;
        int rad = radius;
        if (rad > hgt) rad = hgt;
        IntPtr region = CreateRoundRectRgn(0, 0, w + 1, hgt + 1, rad, rad);
        if (region != IntPtr.Zero) SetWindowRgn(h, region, true);
    }

    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out RECT r);
    static bool GetRect(IntPtr h, out RECT r) { return GetWindowRect(h, out r); }
}
"@

[AetherShellNative]::EnableDpi()
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
try {
    [System.Windows.Forms.Application]::SetUnhandledExceptionMode([System.Windows.Forms.UnhandledExceptionMode]::CatchException)
} catch { }
[System.Windows.Forms.Application]::add_ThreadException({
    try { Write-Log $_.Exception.Message } catch { }
})

$script:selfPid = [uint32]$PID
$script:savedArea = [AetherShellNative]::GetWorkArea()
$script:restored = $false
$script:menuOpen = $false

function Restore-Windows {
    if ($script:restored) { return }
    $script:restored = $true
    try { [AetherShellNative]::ShowTaskbars() } catch { Write-Log $_.Exception.Message }
    try { [AetherShellNative]::SetWorkArea($script:savedArea) } catch { Write-Log $_.Exception.Message }
    Write-Log "restored Windows taskbar"
}

function Get-StartApps {
    $roots = @(
        "$env:ProgramData\Microsoft\Windows\Start Menu\Programs",
        "$env:AppData\Microsoft\Windows\Start Menu\Programs"
    )
    $apps = foreach ($root in $roots) {
        if (Test-Path $root) {
            Get-ChildItem -Path $root -Filter *.lnk -Recurse -ErrorAction SilentlyContinue | ForEach-Object {
                $name = $_.BaseName
                if ($name -match 'uninstall|readme|license|release note|what.s new|documentation') { return }
                [pscustomobject]@{ Name = $name; Path = $_.FullName }
            }
        }
    }
    $apps | Sort-Object Name -Unique | Select-Object -First 400
}

$glass = [System.Drawing.Color]::FromArgb(18, 26, 36)
$ink = [System.Drawing.Color]::FromArgb(244, 247, 251)
$muted = [System.Drawing.Color]::FromArgb(183, 195, 208)
$field = [System.Drawing.Color]::FromArgb(32, 44, 60)

Add-Type -ReferencedAssemblies System.Windows.Forms, System.Drawing -TypeDefinition @"
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Text;
using System.Windows.Forms;

public class AetherDockCanvas : Panel {
    public string Clock = "";
    public string DateLine = "";
    public int RunningCount = 0;
    public string RunningLetters = "";
    public int Hover = -1;
    readonly List<Rectangle> hits = new List<Rectangle>();
    readonly List<string> keys = new List<string>();
    static readonly Color Glass = Color.FromArgb(18, 26, 36);
    static readonly Color Ink = Color.FromArgb(244, 247, 251);
    static readonly Color Muted = Color.FromArgb(183, 195, 208);
    static readonly Color Accent = Color.FromArgb(43, 127, 255);

    public AetherDockCanvas() {
        SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.UserPaint | ControlStyles.OptimizedDoubleBuffer, true);
        BackColor = Glass;
        Font = new Font("Segoe MDL2 Assets", 16f, FontStyle.Regular, GraphicsUnit.Pixel);
    }

    public string HitKey(Point p) {
        for (int i = 0; i < hits.Count; i++) if (hits[i].Contains(p)) return keys[i];
        return null;
    }

    public int HitIndex(Point p) {
        for (int i = 0; i < hits.Count; i++) if (hits[i].Contains(p)) return i;
        return -1;
    }

    protected override void OnPaint(PaintEventArgs e) {
        Graphics g = e.Graphics;
        g.SmoothingMode = SmoothingMode.AntiAlias;
        g.TextRenderingHint = TextRenderingHint.AntiAliasGridFit;
        g.Clear(Glass);
        hits.Clear();
        keys.Clear();
        int y = Math.Max(8, (Height - 44) / 2);
        int x = 12;
        DrawStart(g, x, y);
        x += 48;
        DrawIcon(g, "search", x, y, "search");
        x += 50;
        using (Pen line = new Pen(Color.FromArgb(48, 255, 255, 255)))
            g.DrawLine(line, x, y + 10, x, y + 34);
        x += 14;
        DrawIcon(g, "files", x, y, "files");
        x += 46;
        DrawIcon(g, "notes", x, y, "notes");
        x += 46;
        DrawIcon(g, "photos", x, y, "photos");
        x += 46;
        DrawIcon(g, "mail", x, y, "mail");
        x += 46;
        DrawIcon(g, "calendar", x, y, "calendar");
        x += 46;
        DrawIcon(g, "settings", x, y, "settings");
        int clockW = 92;
        int clockX = Width - 16 - clockW;
        int trayX = clockX - 92;
        int widgetsX = trayX - 48;
        DrawIcon(g, "widgets", widgetsX, y, "widgets");
        SlotSize(g, trayX, y, 88, 44, "quick");
        DrawMini(g, "wifi", trayX + 6, y);
        DrawMini(g, "volume", trayX + 32, y);
        DrawMini(g, "battery", trayX + 58, y);
        using (Font clockFont = new Font("Segoe UI", 11f, FontStyle.Bold))
        using (Font dateFont = new Font("Segoe UI", 8f))
        using (SolidBrush ib = new SolidBrush(Ink))
        using (SolidBrush mb = new SolidBrush(Muted)) {
            SizeF cs = g.MeasureString(Clock, clockFont);
            float tx = clockX + clockW - cs.Width - 4;
            g.DrawString(Clock, clockFont, ib, tx, y + 6);
            SizeF ds = g.MeasureString(DateLine, dateFont);
            g.DrawString(DateLine, dateFont, mb, clockX + clockW - ds.Width - 4, y + 24);
        }
        keys.Add("clock");
        hits.Add(new Rectangle(clockX, y, clockW, 44));
        using (Pen edge = new Pen(Color.FromArgb(55, 255, 255, 255)))
        using (GraphicsPath rim = Round(1, 1, Width - 3, Height - 3, 22))
            g.DrawPath(edge, rim);
    }

    void DrawStart(Graphics g, int x, int y) {
        if (Hover == keys.Count) {
            using (SolidBrush hb = new SolidBrush(Color.FromArgb(36, 255, 255, 255)))
                FillRound(g, hb, x, y, 44, 44, 14);
        }
        int ox = x + 13;
        int oy = y + 13;
        using (SolidBrush accent = new SolidBrush(Accent))
        using (SolidBrush ink = new SolidBrush(Ink)) {
            FillRound(g, accent, ox, oy, 8, 8, 2);
            FillRound(g, ink, ox + 11, oy, 8, 8, 2);
            FillRound(g, ink, ox, oy + 11, 8, 8, 2);
            FillRound(g, ink, ox + 11, oy + 11, 8, 8, 2);
        }
        keys.Add("start");
        hits.Add(new Rectangle(x, y, 44, 44));
    }

    void Slot(Graphics g, int x, int y, string key) { SlotSize(g, x, y, 44, 44, key); }

    void SlotSize(Graphics g, int x, int y, int w, int h, string key) {
        if (Hover == keys.Count) {
            using (SolidBrush hb = new SolidBrush(Color.FromArgb(36, 255, 255, 255)))
                FillRound(g, hb, x, y, w, h, 14);
        }
        keys.Add(key);
        hits.Add(new Rectangle(x, y, w, h));
    }

    void DrawIcon(Graphics g, string kind, int x, int y, string key) {
        Slot(g, x, y, key);
        float cx = x + 22f;
        float cy = y + 22f;
        using (Pen pen = new Pen(Ink, 1.7f)) {
            pen.StartCap = LineCap.Round;
            pen.EndCap = LineCap.Round;
            pen.LineJoin = LineJoin.Round;
            if (kind == "search") {
                g.DrawEllipse(pen, cx - 8, cy - 8, 12, 12);
                g.DrawLine(pen, cx + 2, cy + 3, cx + 8, cy + 9);
            } else if (kind == "files") {
                g.DrawLines(pen, new PointF[] {
                    new PointF(cx - 8, cy - 1), new PointF(cx - 8, cy + 8),
                    new PointF(cx + 8, cy + 8), new PointF(cx + 8, cy - 4),
                    new PointF(cx + 3, cy - 4), new PointF(cx + 3, cy - 8),
                    new PointF(cx - 4, cy - 8), new PointF(cx - 8, cy - 1)
                });
            } else if (kind == "notes") {
                g.DrawRectangle(pen, cx - 7, cy - 8, 14, 16);
                g.DrawLine(pen, cx - 4, cy - 3, cx + 4, cy - 3);
                g.DrawLine(pen, cx - 4, cy + 1, cx + 2, cy + 1);
            } else if (kind == "photos") {
                g.DrawRectangle(pen, cx - 8, cy - 7, 16, 14);
                g.DrawEllipse(pen, cx - 5, cy - 4, 4, 4);
                g.DrawLines(pen, new PointF[] {
                    new PointF(cx - 6, cy + 5), new PointF(cx - 1, cy), new PointF(cx + 2, cy + 3), new PointF(cx + 7, cy - 2)
                });
            } else if (kind == "mail") {
                g.DrawRectangle(pen, cx - 8, cy - 6, 16, 12);
                g.DrawLines(pen, new PointF[] {
                    new PointF(cx - 8, cy - 6), new PointF(cx, cy + 1), new PointF(cx + 8, cy - 6)
                });
            } else if (kind == "calendar") {
                g.DrawRectangle(pen, cx - 7, cy - 6, 14, 14);
                g.DrawLine(pen, cx - 7, cy - 1, cx + 7, cy - 1);
                g.DrawLine(pen, cx - 3, cy - 9, cx - 3, cy - 5);
                g.DrawLine(pen, cx + 3, cy - 9, cx + 3, cy - 5);
            } else if (kind == "settings") {
                g.DrawEllipse(pen, cx - 5, cy - 5, 10, 10);
                g.DrawEllipse(pen, cx - 2, cy - 2, 4, 4);
                for (int a = 0; a < 6; a++) {
                    double rad = a * Math.PI / 3.0;
                    g.DrawLine(pen, cx + (float)Math.Cos(rad) * 5.2f, cy + (float)Math.Sin(rad) * 5.2f, cx + (float)Math.Cos(rad) * 9f, cy + (float)Math.Sin(rad) * 9f);
                }
            } else if (kind == "widgets") {
                g.DrawRectangle(pen, cx - 7, cy - 7, 6, 6);
                g.DrawRectangle(pen, cx + 1, cy - 7, 6, 6);
                g.DrawRectangle(pen, cx - 7, cy + 1, 6, 6);
                g.DrawRectangle(pen, cx + 1, cy + 1, 6, 6);
            }
        }
    }

    void DrawMini(Graphics g, string kind, int x, int y) {
        float cx = x + 10f;
        float cy = y + 22f;
        using (Pen pen = new Pen(Ink, 1.5f)) {
            pen.StartCap = LineCap.Round;
            pen.EndCap = LineCap.Round;
            if (kind == "wifi") {
                g.DrawArc(pen, cx - 8, cy - 8, 16, 16, 200, 140);
                g.DrawArc(pen, cx - 5, cy - 4, 10, 10, 200, 140);
                g.FillEllipse(new SolidBrush(Ink), cx - 1.2f, cy + 3, 2.4f, 2.4f);
            } else if (kind == "volume") {
                g.DrawLines(pen, new PointF[] {
                    new PointF(cx - 5, cy - 2), new PointF(cx - 2, cy - 2), new PointF(cx + 3, cy - 6),
                    new PointF(cx + 3, cy + 6), new PointF(cx - 2, cy + 2), new PointF(cx - 5, cy + 2)
                });
                g.DrawArc(pen, cx + 2, cy - 4, 6, 8, -40, 80);
            } else if (kind == "battery") {
                g.DrawRectangle(pen, cx - 7, cy - 4, 12, 8);
                g.DrawLine(pen, cx + 6, cy - 1, cx + 6, cy + 1);
                using (SolidBrush fill = new SolidBrush(Ink))
                    g.FillRectangle(fill, cx - 5, cy - 2, 7, 4);
            }
        }
    }

    void DrawRun(Graphics g, string letter, int x, int y, string key) {
        Slot(g, x, y, key);
        if (string.IsNullOrEmpty(letter)) letter = "?";
        if (letter.Length > 1) letter = letter.Substring(0, 1);
        using (Font f = new Font("Segoe UI", 12f, FontStyle.Bold))
        using (SolidBrush b = new SolidBrush(Ink)) {
            SizeF s = g.MeasureString(letter, f);
            g.DrawString(letter, f, b, x + (44f - s.Width) / 2f, y + 9);
        }
        using (SolidBrush dot = new SolidBrush(Accent))
            FillRound(g, dot, x + 16, y + 34, 12, 4, 2);
    }

    static void FillRound(Graphics g, Brush b, int x, int y, int w, int h, int r) {
        using (GraphicsPath path = Round(x, y, w, h, r)) g.FillPath(b, path);
    }

    static GraphicsPath Round(int x, int y, int w, int h, int r) {
        int d = Math.Max(2, r * 2);
        GraphicsPath p = new GraphicsPath();
        p.AddArc(x, y, d, d, 180, 90);
        p.AddArc(x + w - d, y, d, d, 270, 90);
        p.AddArc(x + w - d, y + h - d, d, d, 0, 90);
        p.AddArc(x, y + h - d, d, d, 90, 90);
        p.CloseFigure();
        return p;
    }
}
"@


Add-Type -ReferencedAssemblies System.Windows.Forms, System.Drawing -TypeDefinition @"
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Runtime.InteropServices;
using System.Windows.Forms;

public class AetherStartCanvas : Panel {
    public string Query = "";
    public int Hover = -1;
    public bool PowerOpen = false;
    readonly List<Rectangle> hits = new List<Rectangle>();
    readonly List<string> keys = new List<string>();
    static readonly string[] Pins = { "files", "notes", "photos", "mail", "calendar", "settings" };
    static readonly string[] PinNames = { "Files", "Notes", "Photos", "Mail", "Calendar", "Settings" };
    static readonly string[] RecKey = { "rec:notes", "rec:photos", "rec:calendar" };
    static readonly string[] RecKind = { "notes", "photos", "calendar" };
    static readonly string[] RecTitle = { "Q3 notes.md", "Harbor morning", "Design review" };
    static readonly string[] RecMeta = { "Documents - edited today", "Pictures - yesterday", "Calendar - 3:30 PM" };
    static readonly Color Glass = Color.FromArgb(18, 26, 36);
    static readonly Color Ink = Color.FromArgb(244, 247, 251);
    static readonly Color Muted = Color.FromArgb(183, 195, 208);
    static readonly Color Tile = Color.FromArgb(236, 241, 246);
    static readonly Color Dark = Color.FromArgb(28, 36, 48);
    static readonly Color Field = Color.FromArgb(38, 50, 66);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern IntPtr SendMessage(IntPtr hWnd, int msg, IntPtr wParam, string lParam);
    public static void Cue(IntPtr box) { SendMessage(box, 0x1501, new IntPtr(1), "Search apps and files"); }

    public AetherStartCanvas() {
        SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.UserPaint | ControlStyles.OptimizedDoubleBuffer, true);
        BackColor = Glass;
    }

    public string HitKey(Point p) {
        for (int i = hits.Count - 1; i >= 0; i--) if (hits[i].Contains(p)) return keys[i];
        return null;
    }
    public int HitIndex(Point p) {
        for (int i = hits.Count - 1; i >= 0; i--) if (hits[i].Contains(p)) return i;
        return -1;
    }

    protected override void OnPaint(PaintEventArgs e) {
        Graphics g = e.Graphics;
        g.SmoothingMode = SmoothingMode.AntiAlias;
        g.TextRenderingHint = System.Drawing.Text.TextRenderingHint.ClearTypeGridFit;
        g.Clear(Glass);
        hits.Clear();
        keys.Clear();
        using (SolidBrush field = new SolidBrush(Field))
            FillRound(g, field, 16, 16, Width - 32, 44, 16);
        using (Pen pen = new Pen(Muted, 1.6f)) {
            pen.StartCap = LineCap.Round;
            pen.EndCap = LineCap.Round;
            g.DrawEllipse(pen, 30, 30, 14, 14);
            g.DrawLine(pen, 42, 42, 48, 48);
        }
        string q = (Query ?? "").Trim().ToLowerInvariant();
        bool filtering = q.Length > 0;
        using (Font label = new Font("Segoe UI", 8f, FontStyle.Bold))
        using (SolidBrush muted = new SolidBrush(Muted))
            g.DrawString("PINNED", label, muted, 20, 74);

        int colW = (Width - 32) / 3;
        int shown = 0;
        for (int i = 0; i < Pins.Length; i++) {
            if (filtering && PinNames[i].ToLowerInvariant().IndexOf(q) < 0) continue;
            int col = shown % 3;
            int row = shown / 3;
            DrawPin(g, Pins[i], PinNames[i], 16 + col * colW, 98 + row * 96, colW - 8, 90);
            shown++;
        }
        if (!filtering) {
            using (Font label = new Font("Segoe UI", 8f, FontStyle.Bold))
            using (SolidBrush muted = new SolidBrush(Muted))
                g.DrawString("RECOMMENDED", label, muted, 20, 300);
            for (int i = 0; i < RecKey.Length; i++)
                DrawRec(g, RecKey[i], RecKind[i], RecTitle[i], RecMeta[i], 16, 324 + i * 46, Width - 32, 42);
        }
        using (Pen line = new Pen(Color.FromArgb(40, 255, 255, 255)))
            g.DrawLine(line, 16, Height - 58, Width - 16, Height - 58);
        using (Font you = new Font("Segoe UI", 10f))
        using (SolidBrush muted = new SolidBrush(Muted))
            g.DrawString("You", you, muted, 22, Height - 40);
        int px = Width - 62;
        int py = Height - 52;
        if (Hover == keys.Count) {
            using (SolidBrush hb = new SolidBrush(Color.FromArgb(28, 255, 255, 255)))
                FillRound(g, hb, px, py, 44, 44, 14);
        }
        using (Pen pen = new Pen(Ink, 1.7f)) {
            pen.StartCap = LineCap.Round;
            pen.EndCap = LineCap.Round;
            g.DrawArc(pen, px + 14, py + 16, 16, 16, 40, 280);
            g.DrawLine(pen, px + 22, py + 10, px + 22, py + 20);
        }
        keys.Add("power");
        hits.Add(new Rectangle(px, py, 44, 44));
        if (PowerOpen) {
            int mx = Width - 188;
            int my = Height - 104;
            using (SolidBrush card = new SolidBrush(Color.FromArgb(32, 42, 56)))
                FillRound(g, card, mx, my, 168, 40, 12);
            using (Font f = new Font("Segoe UI", 9f))
            using (SolidBrush ib = new SolidBrush(Ink))
                g.DrawString("Exit to Windows", f, ib, mx + 16, my + 11);
            keys.Add("exit");
            hits.Add(new Rectangle(mx, my, 168, 40));
        }
    }

    void DrawPin(Graphics g, string kind, string name, int x, int y, int w, int h) {
        if (Hover == keys.Count) {
            using (SolidBrush hb = new SolidBrush(Color.FromArgb(28, 255, 255, 255)))
                FillRound(g, hb, x, y, w, h, 16);
        }
        int tx = x + (w - 48) / 2;
        int ty = y + 6;
        using (SolidBrush tile = new SolidBrush(Tile))
            FillRound(g, tile, tx, ty, 48, 48, 14);
        using (Pen pen = new Pen(Dark, 1.6f)) {
            pen.StartCap = LineCap.Round;
            pen.EndCap = LineCap.Round;
            pen.LineJoin = LineJoin.Round;
            Glyph(g, pen, kind, tx + 24f, ty + 24f);
        }
        using (Font f = new Font("Segoe UI", 9f))
        using (SolidBrush ib = new SolidBrush(Ink)) {
            SizeF s = g.MeasureString(name, f);
            g.DrawString(name, f, ib, x + (w - s.Width) / 2f, ty + 52);
        }
        keys.Add(kind);
        hits.Add(new Rectangle(x, y, w, h));
    }

    void DrawRec(Graphics g, string key, string kind, string title, string meta, int x, int y, int w, int h) {
        if (Hover == keys.Count) {
            using (SolidBrush hb = new SolidBrush(Color.FromArgb(28, 255, 255, 255)))
                FillRound(g, hb, x, y, w, h, 14);
        }
        using (Font titleFont = new Font("Segoe UI", 9f))
        using (Font metaFont = new Font("Segoe UI", 8f))
        using (SolidBrush ib = new SolidBrush(Ink))
        using (SolidBrush mb = new SolidBrush(Muted)) {
            g.DrawString(title, titleFont, ib, x + 8, y + 4);
            g.DrawString(meta, metaFont, mb, x + 8, y + 22);
        }
        using (Pen pen = new Pen(Muted, 1.5f)) {
            pen.StartCap = LineCap.Round;
            pen.EndCap = LineCap.Round;
            pen.LineJoin = LineJoin.Round;
            Glyph(g, pen, kind, x + w - 22f, y + 21f);
        }
        keys.Add(key);
        hits.Add(new Rectangle(x, y, w, h));
    }

    static void Glyph(Graphics g, Pen pen, string kind, float cx, float cy) {
        if (kind == "files") {
            g.DrawLines(pen, new PointF[] {
                new PointF(cx - 8, cy - 1), new PointF(cx - 8, cy + 7), new PointF(cx + 8, cy + 7),
                new PointF(cx + 8, cy - 3), new PointF(cx + 3, cy - 3), new PointF(cx + 3, cy - 7),
                new PointF(cx - 3, cy - 7), new PointF(cx - 8, cy - 1)
            });
        } else if (kind == "notes") {
            g.DrawRectangle(pen, cx - 6, cy - 8, 12, 16);
            g.DrawLine(pen, cx - 3, cy - 3, cx + 3, cy - 3);
            g.DrawLine(pen, cx - 3, cy + 1, cx + 2, cy + 1);
        } else if (kind == "photos") {
            g.DrawRectangle(pen, cx - 8, cy - 6, 16, 13);
            g.DrawEllipse(pen, cx - 5, cy - 3, 4, 4);
            g.DrawLine(pen, cx - 6, cy + 5, cx - 1, cy);
            g.DrawLine(pen, cx - 1, cy, cx + 6, cy + 5);
        } else if (kind == "mail") {
            g.DrawRectangle(pen, cx - 8, cy - 5, 16, 11);
            g.DrawLine(pen, cx - 8, cy - 5, cx, cy + 1);
            g.DrawLine(pen, cx, cy + 1, cx + 8, cy - 5);
        } else if (kind == "calendar") {
            g.DrawRectangle(pen, cx - 7, cy - 5, 14, 13);
            g.DrawLine(pen, cx - 7, cy - 1, cx + 7, cy - 1);
            g.DrawLine(pen, cx - 3, cy - 8, cx - 3, cy - 4);
            g.DrawLine(pen, cx + 3, cy - 8, cx + 3, cy - 4);
        } else if (kind == "settings") {
            g.DrawEllipse(pen, cx - 6, cy - 6, 12, 12);
            g.DrawEllipse(pen, cx - 2, cy - 2, 4, 4);
        }
    }

    static void FillRound(Graphics g, Brush b, int x, int y, int w, int h, int r) {
        using (GraphicsPath path = Round(x, y, w, h, r)) g.FillPath(b, path);
    }
    static GraphicsPath Round(int x, int y, int w, int h, int r) {
        int d = Math.Max(2, r * 2);
        GraphicsPath p = new GraphicsPath();
        p.AddArc(x, y, d, d, 180, 90);
        p.AddArc(x + w - d, y, d, d, 270, 90);
        p.AddArc(x + w - d, y + h - d, d, d, 0, 90);
        p.AddArc(x, y + h - d, d, d, 90, 90);
        p.CloseFigure();
        return p;
    }
}
"@

$dock = New-Object System.Windows.Forms.Form
$dock.FormBorderStyle = "None"
$dock.ShowInTaskbar = $false
$dock.TopMost = $true
$dock.BackColor = $glass
$dock.StartPosition = "Manual"
$dock.Size = New-Object System.Drawing.Size(680, 68)

$canvas = New-Object AetherDockCanvas
$canvas.Dock = "Fill"
$dock.Controls.Add($canvas)

$menu = New-Object System.Windows.Forms.Form
$menu.FormBorderStyle = "None"
$menu.ShowInTaskbar = $false
$menu.TopMost = $true
$menu.BackColor = $glass
$menu.StartPosition = "Manual"
$menu.Size = New-Object System.Drawing.Size(520, 560)

$start = New-Object AetherStartCanvas
$start.Dock = "Fill"
$menu.Controls.Add($start)

$search = New-Object System.Windows.Forms.TextBox
$search.Font = New-Object System.Drawing.Font("Segoe UI", 11)
$search.BackColor = [System.Drawing.Color]::FromArgb(38, 50, 66)
$search.ForeColor = $ink
$search.BorderStyle = "None"
$search.SetBounds(56, 26, 430, 24)
$menu.Controls.Add($search)
$search.BringToFront()

$script:runHandles = @()

$paper = [System.Drawing.Color]::FromArgb(247, 248, 250)
$white = [System.Drawing.Color]::FromArgb(255, 255, 255)
$inkC = [System.Drawing.Color]::FromArgb(23, 32, 42)
$mutedC = [System.Drawing.Color]::FromArgb(110, 122, 138)
$lineC = [System.Drawing.Color]::FromArgb(226, 230, 236)
$soft = [System.Drawing.Color]::FromArgb(231, 241, 255)
$accentC = [System.Drawing.Color]::FromArgb(43, 127, 255)
$chipC = [System.Drawing.Color]::FromArgb(44, 56, 72)

$script:openApps = @{}
$script:wifiOn = $true
$script:btOn = $false
$script:volume = 40
$script:bright = 80
$script:focusLeft = 1500
$script:focusRun = $false
$script:quickForm = $null
$script:widgetForm = $null
$script:calForm = $null

try {
    $adapter = Get-NetAdapter -ErrorAction Stop | Where-Object { $_.Name -match "Wi-Fi|WLAN|Wireless" } | Select-Object -First 1
    if ($adapter) { $script:wifiOn = ($adapter.Status -eq "Up") }
} catch { }

if (-not ("AetherOs" -as [type])) {
Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class AetherOs {
    [DllImport("user32.dll")]
    public static extern void keybd_event(byte bVk, byte bScan, uint dwFlags, UIntPtr dwExtraInfo);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    public static extern int SystemParametersInfo(int action, int param, string value, int winIni);
    public static void VolumeSteps(int steps) {
        byte key = steps >= 0 ? (byte)0xAF : (byte)0xAE;
        int n = Math.Abs(steps);
        if (n > 25) n = 25;
        for (int i = 0; i < n; i++) {
            keybd_event(key, 0, 0, UIntPtr.Zero);
            keybd_event(key, 0, 2, UIntPtr.Zero);
        }
    }
    public static void Wallpaper(string path) { SystemParametersInfo(20, 0, path, 3); }
}
"@
}

function Set-VolumeTo([int]$target) {
    $steps = [int](($target - $script:volume) / 2)
    if ($steps -ne 0) { [AetherOs]::VolumeSteps($steps) }
    $script:volume = $target
}

function Set-WifiOn([bool]$on) {
    $script:wifiOn = $on
    $name = "Wi-Fi"
    try {
        $adapter = Get-NetAdapter -ErrorAction Stop | Where-Object { $_.Name -match "Wi-Fi|WLAN|Wireless" } | Select-Object -First 1
        if ($adapter) { $name = $adapter.Name }
    } catch { }
    $flag = "enabled"
    if (-not $on) { $flag = "disabled" }
    try {
        Start-Process -FilePath "netsh.exe" -ArgumentList @("interface","set","interface","name=$name","admin=$flag") -WindowStyle Hidden | Out-Null
    } catch { }
}

function Set-Brightness([int]$value) {
    $script:bright = $value
    try {
        $monitor = Get-CimInstance -Namespace root/WMI -ClassName WmiMonitorBrightnessMethods -ErrorAction Stop
        foreach ($item in @($monitor)) { $item.WmiSetBrightness(1, [byte]$value) | Out-Null }
    } catch { }
}

function Save-Gradient([string]$name, $c1, $c2) {
    $dir = Join-Path $env:APPDATA "Aether"
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    $path = Join-Path $dir "$name.bmp"
    $bmp = New-Object System.Drawing.Bitmap 1600, 900
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $rect = New-Object System.Drawing.Rectangle 0, 0, 1600, 900
    $brush = New-Object System.Drawing.Drawing2D.LinearGradientBrush($rect, $c1, $c2, 40)
    $g.FillRectangle($brush, $rect)
    $brush.Dispose()
    $g.Dispose()
    $bmp.Save($path, [System.Drawing.Imaging.ImageFormat]::Bmp)
    $bmp.Dispose()
    return $path
}

function New-FlatButton([string]$text) {
    $b = New-Object System.Windows.Forms.Button
    $b.Text = $text
    $b.FlatStyle = "Flat"
    $b.UseVisualStyleBackColor = $false
    $b.FlatAppearance.BorderSize = 0
    $b.Font = New-Object System.Drawing.Font("Segoe UI", 9)
    $b.Cursor = "Hand"
    return $b
}

function Add-TitleBar($form, [string]$title) {
    $bar = New-Object System.Windows.Forms.Panel
    $bar.Dock = "Top"
    $bar.Height = 42
    $bar.BackColor = $white
    $cap = New-Object System.Windows.Forms.Label
    $cap.Text = "   $title"
    $cap.Dock = "Fill"
    $cap.TextAlign = "MiddleLeft"
    $cap.Font = New-Object System.Drawing.Font("Segoe UI", 10)
    $cap.ForeColor = $inkC
    $cap.BackColor = $white
    $close = New-FlatButton "x"
    $close.Dock = "Right"
    $close.Width = 42
    $close.BackColor = $white
    $close.ForeColor = $mutedC
    $close.Font = New-Object System.Drawing.Font("Segoe UI", 11)
    $close.Add_Click({ $this.FindForm().Close() })
    $bar.Controls.Add($cap)
    $bar.Controls.Add($close)
    $script:titleDown = $null
    $bar.Add_MouseDown({ $script:titleDown = $_.Location })
    $cap.Add_MouseDown({ $script:titleDown = $_.Location })
    $bar.Add_MouseMove({
        if ($_.Button -eq "Left" -and $script:titleDown) {
            $form = $this.FindForm()
            $form.Left += $_.X - $script:titleDown.X
            $form.Top += $_.Y - $script:titleDown.Y
        }
    })
    $cap.Add_MouseMove({
        if ($_.Button -eq "Left" -and $script:titleDown) {
            $form = $this.FindForm()
            $form.Left += $_.X - $script:titleDown.X
            $form.Top += $_.Y - $script:titleDown.Y
        }
    })
    $form.Controls.Add($bar)
}

function New-LightForm([string]$title, [int]$w, [int]$h) {
    $f = New-Object System.Windows.Forms.Form
    $f.FormBorderStyle = "None"
    $f.ShowInTaskbar = $false
    $f.TopMost = $true
    $f.BackColor = $paper
    $f.StartPosition = "Manual"
    $f.ClientSize = New-Object System.Drawing.Size($w, $h)
    $f.Text = $title
    return $f
}

function Place-Form($form, [int]$index) {
    $b = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
    $form.Left = $b.Left + 72 + ($index * 32)
    $form.Top = $b.Top + 48 + ($index * 24)
}

function Show-FormRounded($form) {
    $form.Show()
    [AetherShellNative]::RoundBox($form.Handle, $form.Width, $form.Height, 18)
    $form.BringToFront()
}

function Close-Flyouts {
    foreach ($item in @($script:quickForm, $script:widgetForm, $script:calForm)) {
        if ($item -and -not $item.IsDisposed) { $item.Close() }
    }
}

$script:fileNodes = @(
    @{ Name = "Aether brief.pdf"; Parent = "Documents"; Detail = "One-page concept for a quieter desktop: floating dock, light windows, one accent." },
    @{ Name = "Q3 notes.md"; Parent = "Documents"; Detail = "Ship the dock first. Keep windows light. Resist a second accent." },
    @{ Name = "Budget.xlsx"; Parent = "Documents"; Detail = "Studio costs, type license, and a line for coastal film." },
    @{ Name = "Harbor morning.jpg"; Parent = "Pictures"; Detail = "Warm light on cold water. Shot at 6:12." },
    @{ Name = "Studio light.jpg"; Parent = "Pictures"; Detail = "North window, paper backdrop, no flash." },
    @{ Name = "Ridge path.jpg"; Parent = "Pictures"; Detail = "Mist sitting in the valley below the trail." },
    @{ Name = "Aether-notes.txt"; Parent = "Downloads"; Detail = "Downloaded earlier today. Nothing to install." },
    @{ Name = "Files"; Parent = "Desktop"; Detail = "A shortcut back to your folders." }
)

function Get-PlacePath([string]$place) {
    switch ($place) {
        "Documents" { return [Environment]::GetFolderPath("MyDocuments") }
        "Pictures" { return [Environment]::GetFolderPath("MyPictures") }
        "Desktop" { return [Environment]::GetFolderPath("Desktop") }
        "Downloads" { return (Join-Path $env:USERPROFILE "Downloads") }
        default { return $env:USERPROFILE }
    }
}

function Update-RealFiles {
    if (-not $script:filesList) { return }
    $script:filesList.Items.Clear()
    $root = Get-PlacePath ([string]$script:filesPlaces.SelectedItem)
    $script:filesRoot = $root
    if (-not (Test-Path $root)) {
        $script:filesPreview.Text = "That folder is not on this PC."
        return
    }
    $script:filesPreview.Text = "Double-click a file to open it.`r`n`r`n" + $root
    Get-ChildItem -LiteralPath $root -Force -ErrorAction SilentlyContinue | Select-Object -First 300 | ForEach-Object {
        $prefix = "    "
        if ($_.PSIsContainer) { $prefix = "[]  " }
        [void]$script:filesList.Items.Add($prefix + $_.Name)
    }
}

function New-FilesWindow {
    $f = New-LightForm "Files" 760 480
    $places = New-Object System.Windows.Forms.ListBox
    $places.Dock = "Left"
    $places.Width = 160
    $places.BorderStyle = "None"
    $places.Font = New-Object System.Drawing.Font("Segoe UI", 10)
    $places.BackColor = $paper
    $places.ForeColor = $inkC
    $places.IntegralHeight = $false
    foreach ($name in @("Documents","Pictures","Desktop","Downloads","Home")) { [void]$places.Items.Add($name) }
    $preview = New-Object System.Windows.Forms.Label
    $preview.Dock = "Right"
    $preview.Width = 240
    $preview.BackColor = $white
    $preview.ForeColor = $inkC
    $preview.Font = New-Object System.Drawing.Font("Segoe UI", 9)
    $preview.Padding = New-Object System.Windows.Forms.Padding(16)
    $preview.Text = "Double-click a file to open it."
    $files = New-Object System.Windows.Forms.ListBox
    $files.Dock = "Fill"
    $files.BorderStyle = "None"
    $files.Font = New-Object System.Drawing.Font("Segoe UI", 10)
    $files.BackColor = $white
    $files.ForeColor = $inkC
    $files.IntegralHeight = $false
    $script:filesList = $files
    $script:filesPlaces = $places
    $script:filesPreview = $preview
    $places.Add_SelectedIndexChanged({ try { Update-RealFiles } catch { Write-Log $_ } })
    $files.Add_SelectedIndexChanged({
        try {
            $raw = [string]$script:filesList.SelectedItem
            if (-not $raw) { return }
            $name = $raw.Substring(4)
            $path = Join-Path $script:filesRoot $name
            $item = Get-Item -LiteralPath $path -ErrorAction SilentlyContinue
            if ($item) { $script:filesPreview.Text = $item.Name + "`r`n`r`n" + $item.FullName }
        } catch { Write-Log $_ }
    })
    $files.Add_DoubleClick({
        try {
            $raw = [string]$script:filesList.SelectedItem
            if (-not $raw) { return }
            $name = $raw.Substring(4)
            Start-Process -FilePath (Join-Path $script:filesRoot $name)
        } catch { Write-Log $_ }
    })
    $places.SelectedIndex = 0
    $f.Controls.Add($files)
    $f.Controls.Add($places)
    $f.Controls.Add($preview)
    Add-TitleBar $f "Files"
    return $f
}

function New-NotesWindow {
    $f = New-LightForm "Notes" 380 460
    $dir = Join-Path $env:APPDATA "Aether"
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    $path = Join-Path $dir "notes.txt"
    if (-not (Test-Path $path)) {
        Set-Content -Path $path -Value "Aether - a quieter desktop`r`n`r`nThe dock floats. Windows stay light. Resist a second accent."
    }
    $meta = New-Object System.Windows.Forms.Label
    $meta.Dock = "Top"
    $meta.Height = 28
    $meta.TextAlign = "MiddleLeft"
    $meta.Padding = New-Object System.Windows.Forms.Padding(16, 0, 0, 0)
    $meta.ForeColor = $mutedC
    $meta.BackColor = $paper
    $meta.Font = New-Object System.Drawing.Font("Segoe UI", 8)
    $box = New-Object System.Windows.Forms.TextBox
    $box.Multiline = $true
    $box.Dock = "Fill"
    $box.BorderStyle = "None"
    $box.Font = New-Object System.Drawing.Font("Segoe UI", 11)
    $box.BackColor = $white
    $box.ForeColor = $inkC
    $box.ScrollBars = "Vertical"
    $box.Text = [string](Get-Content -Raw -Path $path)
    $meta.Text = "  Saved on this device    " + $box.Text.Trim().Length + " characters"
    $box.Add_TextChanged({
        Set-Content -Path $path -Value $box.Text
        $meta.Text = "  Saved on this device    " + $box.Text.Trim().Length + " characters"
    }.GetNewClosure())
    $f.Controls.Add($box)
    $f.Controls.Add($meta)
    Add-TitleBar $f "Notes"
    return $f
}

function New-PhotosWindow {
    $f = New-LightForm "Photos" 520 460
    $flow = New-Object System.Windows.Forms.FlowLayoutPanel
    $flow.Dock = "Fill"
    $flow.AutoScroll = $true
    $flow.Padding = New-Object System.Windows.Forms.Padding(12)
    $flow.BackColor = $paper
    $caption = New-Object System.Windows.Forms.Label
    $caption.Dock = "Bottom"
    $caption.Height = 48
    $caption.TextAlign = "MiddleLeft"
    $caption.Padding = New-Object System.Windows.Forms.Padding(16, 0, 0, 0)
    $caption.BackColor = $white
    $caption.ForeColor = $inkC
    $caption.Text = "  Click a study"
    $script:photoCaption = $caption
    $studies = @(
        @{ Title = "Harbor, 6:12"; Caption = "Warm light on cold water"; Color = $soft },
        @{ Title = "North window"; Caption = "Studio, no flash"; Color = $white },
        @{ Title = "Ridge path"; Caption = "Mist in the valley"; Color = $lineC },
        @{ Title = "Paper wall"; Caption = "Empty set, morning"; Color = $paper },
        @{ Title = "Dock glass"; Caption = "Reflection study"; Color = $soft },
        @{ Title = "Last light"; Caption = "Dusk over the slate"; Color = $lineC }
    )
    foreach ($study in $studies) {
        $card = New-FlatButton ($study.Title)
        $card.Width = 220
        $card.Height = 92
        $card.BackColor = $study.Color
        $card.ForeColor = $inkC
        $card.TextAlign = "BottomLeft"
        $card.Tag = $study.Caption
        $card.Add_Click({
            try { $script:photoCaption.Text = "  " + $this.Text + "  -  " + [string]$this.Tag } catch { Write-Log $_ }
        })
        $flow.Controls.Add($card)
    }
    $f.Controls.Add($flow)
    $f.Controls.Add($caption)
    Add-TitleBar $f "Photos"
    return $f
}

function New-MailWindow {
    $f = New-LightForm "Mail" 640 420
    $messages = @(
        @{ From = "Studio"; Time = "9:14 AM"; Subject = "Dock spacing looks right"; Body = "The floating dock finally has room to breathe. Leave the Start panel as a sheet, not a full-screen takeover." },
        @{ From = "Noah"; Time = "Yesterday"; Subject = "Film from the harbor"; Body = "Dropped the morning frames in Pictures. The warm one at 6:12 is the keeper." },
        @{ From = "Calendar"; Time = "Mon"; Subject = "Design review moved to 3:30"; Body = "Same room, later hour. Bring the light-window comp and the dusk wallpaper." }
    )
    $list = New-Object System.Windows.Forms.ListBox
    $list.Dock = "Left"
    $list.Width = 230
    $list.BorderStyle = "None"
    $list.Font = New-Object System.Drawing.Font("Segoe UI", 9)
    $list.BackColor = $paper
    $list.ForeColor = $inkC
    $list.IntegralHeight = $false
    foreach ($msg in $messages) { [void]$list.Items.Add($msg.Subject) }
    $body = New-Object System.Windows.Forms.Label
    $body.Dock = "Fill"
    $body.BackColor = $white
    $body.ForeColor = $inkC
    $body.Font = New-Object System.Drawing.Font("Segoe UI", 10)
    $body.Padding = New-Object System.Windows.Forms.Padding(18)
    $list.Add_SelectedIndexChanged({
        $msg = $messages[$list.SelectedIndex]
        if ($msg) { $body.Text = $msg.From + "   " + $msg.Time + "`r`n`r`n" + $msg.Subject + "`r`n`r`n" + $msg.Body }
    }.GetNewClosure())
    $list.SelectedIndex = 0
    $f.Controls.Add($body)
    $f.Controls.Add($list)
    Add-TitleBar $f "Mail"
    return $f
}

function New-CalendarWindow {
    $f = New-LightForm "Calendar" 420 360
    $label = New-Object System.Windows.Forms.Label
    $label.Dock = "Top"
    $label.Height = 48
    $label.Font = New-Object System.Drawing.Font("Segoe UI", 14, [System.Drawing.FontStyle]::Bold)
    $label.ForeColor = $inkC
    $label.BackColor = $paper
    $label.Padding = New-Object System.Windows.Forms.Padding(16, 12, 0, 0)
    $label.Text = Get-Date -Format "MMMM yyyy"
    $list = New-Object System.Windows.Forms.ListBox
    $list.Dock = "Fill"
    $list.BorderStyle = "None"
    $list.Font = New-Object System.Drawing.Font("Segoe UI", 11)
    $list.BackColor = $white
    $list.ForeColor = $inkC
    $list.IntegralHeight = $false
    [void]$list.Items.Add("Today  -  " + (Get-Date -Format "dddd, MMMM d"))
    [void]$list.Items.Add("Design review  -  3:30 PM")
    [void]$list.Items.Add("Harbor frames  -  morning")
    [void]$list.Items.Add("Film drop  -  the 12th")
    $f.Controls.Add($list)
    $f.Controls.Add($label)
    Add-TitleBar $f "Calendar"
    return $f
}

function New-SettingsWindow {
    $f = New-LightForm "Settings" 460 420
    $panel = New-Object System.Windows.Forms.FlowLayoutPanel
    $panel.Dock = "Fill"
    $panel.FlowDirection = "TopDown"
    $panel.WrapContents = $false
    $panel.AutoScroll = $true
    $panel.Padding = New-Object System.Windows.Forms.Padding(16)
    $panel.BackColor = $paper
    $head = New-Object System.Windows.Forms.Label
    $head.Text = "Personalization"
    $head.Font = New-Object System.Drawing.Font("Segoe UI", 12, [System.Drawing.FontStyle]::Bold)
    $head.ForeColor = $inkC
    $head.AutoSize = $true
    $hint = New-Object System.Windows.Forms.Label
    $hint.Text = "Wallpaper updates the desktop. Wi-Fi and volume live in the dock tray."
    $hint.Width = 400
    $hint.Height = 36
    $hint.ForeColor = $mutedC
    $panel.Controls.Add($head)
    $panel.Controls.Add($hint)
    $walls = @(
        @{ Name = "Dawn"; C1 = [System.Drawing.Color]::FromArgb(186, 214, 236); C2 = [System.Drawing.Color]::FromArgb(244, 247, 251) },
        @{ Name = "Dusk"; C1 = [System.Drawing.Color]::FromArgb(92, 74, 92); C2 = [System.Drawing.Color]::FromArgb(232, 196, 168) },
        @{ Name = "Mist"; C1 = [System.Drawing.Color]::FromArgb(176, 186, 196); C2 = [System.Drawing.Color]::FromArgb(236, 240, 244) }
    )
    foreach ($wall in $walls) {
        $btn = New-FlatButton $wall.Name
        $btn.Width = 390
        $btn.Height = 36
        $btn.BackColor = $white
        $btn.ForeColor = $inkC
        $btn.TextAlign = "MiddleLeft"
        $btn.Tag = $wall
        $btn.Add_Click({
            $item = $this.Tag
            $path = Save-Gradient $item.Name $item.C1 $item.C2
            [AetherOs]::Wallpaper($path)
        })
        $panel.Controls.Add($btn)
    }
    $about = New-Object System.Windows.Forms.Label
    $about.Text = "About Aether`r`nA quieter desktop. The dock floats, windows stay light, and these apps are the Aether ones."
    $about.Width = 400
    $about.Height = 64
    $about.ForeColor = $mutedC
    $panel.Controls.Add($about)
    $f.Controls.Add($panel)
    Add-TitleBar $f "Settings"
    return $f
}

function Show-AetherApp([string]$id) {
    Close-Flyouts
    if ($script:openApps.ContainsKey($id)) {
        $existing = $script:openApps[$id]
        if ($existing -and -not $existing.IsDisposed) {
            $existing.Close()
            return
        }
    }
    $form = $null
    switch ($id) {
        "files" { $form = New-FilesWindow }
        "notes" { $form = New-NotesWindow }
        "photos" { $form = New-PhotosWindow }
        "mail" { $form = New-MailWindow }
        "calendar" { $form = New-CalendarWindow }
        "settings" { $form = New-SettingsWindow }
        default { return }
    }
    $form.Tag = $id
    $script:openApps[$id] = $form
    $form.Add_FormClosed({ param($sender, $e) $script:openApps.Remove([string]$sender.Tag) })
    Place-Form $form @($script:openApps.Keys).Count
    Show-FormRounded $form
}

function New-DarkForm([int]$w, [int]$h) {
    $f = New-Object System.Windows.Forms.Form
    $f.FormBorderStyle = "None"
    $f.ShowInTaskbar = $false
    $f.TopMost = $true
    $f.BackColor = $glass
    $f.StartPosition = "Manual"
    $f.ClientSize = New-Object System.Drawing.Size($w, $h)
    return $f
}

function Show-Quick {
    if ($script:quickForm -and -not $script:quickForm.IsDisposed -and $script:quickForm.Visible) {
        $script:quickForm.Close()
        return
    }
    Hide-Launcher
    $f = New-DarkForm 320 300
    $wifi = New-FlatButton "Wi-Fi"
    $wifi.SetBounds(16, 16, 136, 48)
    $bt = New-FlatButton "Bluetooth"
    $bt.SetBounds(164, 16, 136, 48)
    $paintToggle = {
        param($button, $on)
        if ($on) {
            $button.BackColor = $accentC
            $button.ForeColor = [System.Drawing.Color]::White
        } else {
            $button.BackColor = $chipC
            $button.ForeColor = $ink
        }
    }
    & $paintToggle $wifi $script:wifiOn
    & $paintToggle $bt $script:btOn
    $wifi.Add_Click({
        Set-WifiOn (-not $script:wifiOn)
        if ($script:wifiOn) { $this.BackColor = $accentC; $this.ForeColor = [System.Drawing.Color]::White }
        else { $this.BackColor = $chipC; $this.ForeColor = $ink }
    })
    $bt.Add_Click({
        $script:btOn = -not $script:btOn
        if ($script:btOn) { $this.BackColor = $accentC; $this.ForeColor = [System.Drawing.Color]::White }
        else { $this.BackColor = $chipC; $this.ForeColor = $ink }
    })
    $volLabel = New-Object System.Windows.Forms.Label
    $volLabel.SetBounds(16, 80, 280, 18)
    $volLabel.ForeColor = $muted
    $volLabel.Text = "Volume  $script:volume"
    $vol = New-Object System.Windows.Forms.TrackBar
    $vol.SetBounds(12, 100, 290, 36)
    $vol.Minimum = 0
    $vol.Maximum = 100
    $vol.Value = [Math]::Max(0, [Math]::Min(100, $script:volume))
    $vol.TickFrequency = 10
    $vol.Add_MouseUp({
        Set-VolumeTo ([int]$vol.Value)
        $volLabel.Text = "Volume  $script:volume"
    }.GetNewClosure())
    $brightLabel = New-Object System.Windows.Forms.Label
    $brightLabel.SetBounds(16, 150, 280, 18)
    $brightLabel.ForeColor = $muted
    $brightLabel.Text = "Brightness  $script:bright"
    $bright = New-Object System.Windows.Forms.TrackBar
    $bright.SetBounds(12, 170, 290, 36)
    $bright.Minimum = 40
    $bright.Maximum = 100
    $bright.Value = [Math]::Max(40, [Math]::Min(100, $script:bright))
    $bright.TickFrequency = 10
    $bright.Add_MouseUp({
        Set-Brightness ([int]$bright.Value)
        $brightLabel.Text = "Brightness  $script:bright"
    }.GetNewClosure())
    $open = New-FlatButton "Open Settings"
    $open.SetBounds(16, 230, 284, 44)
    $open.BackColor = $chipC
    $open.ForeColor = $ink
    $open.Add_Click({
        $this.FindForm().Close()
        Show-AetherApp "settings"
    })
    $f.Controls.AddRange(@($wifi, $bt, $volLabel, $vol, $brightLabel, $bright, $open))
    $f.Left = $dock.Right - $f.Width - 8
    $f.Top = $dock.Top - $f.Height - 12
    $script:quickForm = $f
    $f.Add_FormClosed({ $script:quickForm = $null })
    Show-FormRounded $f
}

function Update-FocusLabel {
    if (-not $script:focusLabel) { return }
    $m = [int][Math]::Floor($script:focusLeft / 60)
    $s = $script:focusLeft % 60
    $script:focusLabel.Text = ("{0:00}:{1:00}" -f $m, $s)
}

function Show-Widgets {
    if ($script:widgetForm -and -not $script:widgetForm.IsDisposed -and $script:widgetForm.Visible) {
        $script:widgetForm.Close()
        return
    }
    $f = New-DarkForm 260 320
    $weather = New-Object System.Windows.Forms.Label
    $weather.SetBounds(16, 16, 220, 72)
    $weather.ForeColor = $ink
    $weather.Font = New-Object System.Drawing.Font("Segoe UI", 11)
    $weather.Text = "Sample weather`r`n18`r`nClear, coast"
    $next = New-Object System.Windows.Forms.Label
    $next.SetBounds(16, 100, 220, 56)
    $next.ForeColor = $ink
    $next.Text = "Up next`r`nDesign review`r`n3:30 PM, same room"
    $focus = New-Object System.Windows.Forms.Label
    $focus.SetBounds(16, 168, 220, 48)
    $focus.ForeColor = $ink
    $focus.Font = New-Object System.Drawing.Font("Segoe UI", 16, [System.Drawing.FontStyle]::Bold)
    $paintFocus = {
        $m = [int][Math]::Floor($script:focusLeft / 60)
        $s = $script:focusLeft % 60
        $focus.Text = ("{0:00}:{1:00}" -f $m, $s)
    }
    & $paintFocus
    $startBtn = New-FlatButton "Start"
    $startBtn.SetBounds(16, 230, 100, 36)
    $startBtn.BackColor = $accentC
    $startBtn.ForeColor = [System.Drawing.Color]::White
    $resetBtn = New-FlatButton "Reset"
    $resetBtn.SetBounds(128, 230, 100, 36)
    $resetBtn.BackColor = $chipC
    $resetBtn.ForeColor = $ink
    $script:focusLabel = $focus
    $script:focusButton = $startBtn
    $ticker = New-Object System.Windows.Forms.Timer
    $ticker.Interval = 1000
    $ticker.Add_Tick({
        try {
            if (-not $script:focusRun) { return }
            if ($script:focusLeft -le 1) {
                $script:focusRun = $false
                $script:focusLeft = 0
                if ($script:focusButton) { $script:focusButton.Text = "Start" }
            } else {
                $script:focusLeft = $script:focusLeft - 1
            }
            Update-FocusLabel
        } catch { Write-Log $_ }
    })
    $startBtn.Add_Click({
        try {
            $script:focusRun = -not $script:focusRun
            if ($script:focusRun) { $this.Text = "Pause" } else { $this.Text = "Start" }
        } catch { Write-Log $_ }
    })
    $resetBtn.Add_Click({
        try {
            $script:focusRun = $false
            $script:focusLeft = 1500
            if ($script:focusButton) { $script:focusButton.Text = "Start" }
            Update-FocusLabel
        } catch { Write-Log $_ }
    })
    $f.Controls.AddRange(@($weather, $next, $focus, $startBtn, $resetBtn))
    $b = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
    $f.Left = $b.Right - $f.Width - 24
    $f.Top = $b.Top + 24
    $script:widgetForm = $f
    $script:widgetTimer = $ticker
    $f.Add_FormClosed({
        if ($script:widgetTimer) { $script:widgetTimer.Stop() }
        $script:widgetForm = $null
        $script:focusRun = $false
    })
    $ticker.Start()
    Show-FormRounded $f
}

function Show-CalendarFlyout {
    if ($script:calForm -and -not $script:calForm.IsDisposed -and $script:calForm.Visible) {
        $script:calForm.Close()
        return
    }
    $f = New-DarkForm 280 220
    $today = New-Object System.Windows.Forms.Label
    $today.SetBounds(16, 16, 248, 56)
    $today.ForeColor = $ink
    $today.Font = New-Object System.Drawing.Font("Segoe UI", 11)
    $today.Text = "Today`r`n" + (Get-Date -Format "dddd, MMMM d")
    $one = New-Object System.Windows.Forms.Label
    $one.SetBounds(16, 84, 248, 28)
    $one.ForeColor = $ink
    $one.BackColor = $chipC
    $one.Text = "  Design review  -  3:30 PM"
    $two = New-Object System.Windows.Forms.Label
    $two.SetBounds(16, 120, 248, 28)
    $two.ForeColor = $ink
    $two.BackColor = $chipC
    $two.Text = "  Harbor frames  -  morning"
    $open = New-FlatButton "Open Calendar"
    $open.SetBounds(16, 164, 248, 36)
    $open.BackColor = $chipC
    $open.ForeColor = $ink
    $open.Add_Click({ $this.FindForm().Close(); Show-AetherApp "calendar" })
    $f.Controls.AddRange(@($today, $one, $two, $open))
    $f.Left = $dock.Right - $f.Width - 8
    $f.Top = $dock.Top - $f.Height - 12
    $script:calForm = $f
    $f.Add_FormClosed({ $script:calForm = $null })
    Show-FormRounded $f
}

function Hide-Launcher {
    $menu.Hide()
    $script:menuOpen = $false
    $start.PowerOpen = $false
}

function Open-Pin([string]$key) {
    switch ($key) {
        "files" { Show-AetherApp "files" }
        "notes" { Show-AetherApp "notes" }
        "photos" { Show-AetherApp "photos" }
        "mail" { Show-AetherApp "mail" }
        "calendar" { Show-AetherApp "calendar" }
        "settings" { Show-AetherApp "settings" }
        "rec:notes" { Show-AetherApp "notes" }
        "rec:photos" { Show-AetherApp "photos" }
        "rec:calendar" { Show-AetherApp "calendar" }
        "exit" { $dock.Close(); return }
        "power" {
            $start.PowerOpen = -not $start.PowerOpen
            $start.Invalidate()
            return
        }
        default { return }
    }
    Hide-Launcher
}

function Show-Launcher {
    if ($script:menuOpen) { Hide-Launcher; return }
    $menu.Left = [AetherShellNative]::Center([int]$dock.Left, [int]$dock.Width, [int]$menu.Width)
    $menu.Top = [AetherShellNative]::MenuTop([int]$dock.Top, [int]$menu.Height)
    [AetherShellNative]::RoundBox($menu.Handle, $menu.Width, $menu.Height, 28)
    [AetherStartCanvas]::Cue($search.Handle)
    $menu.Show()
    $search.Focus()
    $script:menuOpen = $true
}

$search.Add_TextChanged({ $start.Query = $search.Text; $start.Invalidate() })
$search.Add_KeyDown({
    if ($_.KeyCode -eq "Escape") { Hide-Launcher }
    if ($_.KeyCode -eq "Enter") {
        $q = $search.Text.Trim()
        foreach ($pair in @(@("files","Files"), @("notes","Notes"), @("photos","Photos"), @("mail","Mail"), @("calendar","Calendar"), @("settings","Settings"))) {
            if (-not $q -or $pair[1] -like "*$q*") { Open-Pin $pair[0]; break }
        }
    }
})
$start.Add_MouseMove({
    $i = $start.HitIndex($_.Location)
    if ($i -ne $start.Hover) { $start.Hover = $i; $start.Invalidate() }
})
$start.Add_MouseLeave({ if ($start.Hover -ne -1) { $start.Hover = -1; $start.Invalidate() } })
$start.Add_MouseClick({
    if ($_.Button -ne "Left") { return }
    $key = $start.HitKey($_.Location)
    if ($key) { Open-Pin $key } elseif ($start.PowerOpen) { $start.PowerOpen = $false; $start.Invalidate() }
})

$canvas.Add_MouseMove({
    $i = $canvas.HitIndex($_.Location)
    if ($i -ne $canvas.Hover) { $canvas.Hover = $i; $canvas.Invalidate() }
})
$canvas.Add_MouseLeave({ if ($canvas.Hover -ne -1) { $canvas.Hover = -1; $canvas.Invalidate() } })
$canvas.Add_MouseClick({
    if ($_.Button -ne "Left") { return }
    $key = $canvas.HitKey($_.Location)
    if (-not $key) { return }
    switch ($key) {
        "start" { Show-Launcher }
        "search" { Show-Launcher }
        "files" { Open-Pin "files" }
        "notes" { Open-Pin "notes" }
        "photos" { Open-Pin "photos" }
        "mail" { Open-Pin "mail" }
        "calendar" { Open-Pin "calendar" }
        "settings" { Open-Pin "settings" }
        "quick" { Show-Quick }
        "widgets" { Show-Widgets }
        "clock" { Show-CalendarFlyout }
    }
})

function Update-Windows {
    $wins = [AetherShellNative]::Windows($script:selfPid)
    $handles = New-Object System.Collections.Generic.List[IntPtr]
    $n = 0
    foreach ($w in $wins) {
        if ($n -ge 4) { break }
        [void]$handles.Add($w.Handle)
        $n++
    }
    $script:runHandles = $handles
    $letters = foreach ($w in @($wins | Select-Object -First 4)) {
        $title = [string]$w.Title
        if ($title.Length -gt 0) { $title.Substring(0, 1).ToUpper() } else { "?" }
    }
    $canvas.RunningLetters = (@($letters) -join "|")
    $canvas.RunningCount = $n
}

function Place-Shell {
    $b = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
    $s = [AetherShellNative]::Layout([int]$b.Left, [int]$b.Top, [int]$b.Width, [int]$b.Height)
    $dock.SetBounds($s.DockX, $s.DockY, $s.DockW, $s.DockH)
    $dock.BackColor = $glass
    [AetherShellNative]::RoundBox($dock.Handle, $s.DockW, $s.DockH, 28)
    $area = New-Object AetherShellNative+RECT
    $area.Left = $s.X
    $area.Top = $s.AreaTop
    $area.Right = $s.AreaRight
    $area.Bottom = $s.AreaBottom
    [AetherShellNative]::SetWorkArea($area)
    [AetherShellNative]::HideTaskbars()
}

function Update-Clock {
    $canvas.Clock = Get-Date -Format "h:mm tt"
    $canvas.DateLine = Get-Date -Format "MMM d"
    $canvas.Invalidate()
}

$dock.Add_Shown({
    try {
        Place-Shell
        Update-Clock
        Update-Windows
    } catch {
        Write-Log $_
        try { Restore-Windows } catch { }
        [System.Windows.Forms.MessageBox]::Show("Aether Shell could not place the desktop.`n$($_.Exception.Message)`n`nRun Restore Windows.bat if the taskbar is missing.", "Aether Shell") | Out-Null
        $dock.Close()
    }
})

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 1000
$timer.Add_Tick({
    Update-Clock
    [AetherShellNative]::HideTaskbars()
    Update-Windows
})

$dock.Add_FormClosing({
    $timer.Stop()
    foreach ($item in @($script:openApps.Values)) { try { $item.Close() } catch { } }
    Close-Flyouts
    Restore-Windows
})

$tray = New-Object System.Windows.Forms.NotifyIcon
$tray.Icon = [System.Drawing.SystemIcons]::Application
$tray.Text = "Aether Shell"
$tray.Visible = $true
$trayMenu = New-Object System.Windows.Forms.ContextMenuStrip
$exitItem = $trayMenu.Items.Add("Exit to Windows")
$exitItem.Add_Click({ $dock.Close() })
$tray.ContextMenuStrip = $trayMenu

Write-Log "starting"
$timer.Start()
[void]$dock.ShowDialog()
$tray.Visible = $false
$tray.Dispose()

} catch {
    Write-Log $_
    try { Restore-Windows } catch { }
    [System.Windows.Forms.MessageBox]::Show(
        "Aether Shell stopped.`n$($_.Exception.Message)`n`nIf the taskbar is missing, run Restore Windows.bat",
        "Aether Shell"
    ) | Out-Null
}
