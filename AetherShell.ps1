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

function Hide-Launcher {
    $menu.Hide()
    $script:menuOpen = $false
    $start.PowerOpen = $false
}

function Open-Pin([string]$key) {
    switch ($key) {
        "files" { Start-Process explorer.exe }
        "notes" { Start-Process notepad.exe }
        "photos" { Start-Process explorer.exe "shell:My Pictures" }
        "mail" { Start-Process "mailto:" }
        "calendar" { try { Start-Process "outlookcal:" } catch { Start-Process "ms-settings:privacy-calendar" } }
        "settings" { Start-Process "ms-settings:" }
        "rec:notes" { Start-Process notepad.exe }
        "rec:photos" { Start-Process explorer.exe "shell:My Pictures" }
        "rec:calendar" { try { Start-Process "outlookcal:" } catch { Start-Process "ms-settings:privacy-calendar" } }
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
        "quick" { Open-Pin "settings" }
        "widgets" { }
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
