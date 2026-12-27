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
        s.DockW = Math.Min(720, Math.Max(560, width - 120));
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
                [pscustomobject]@{ Name = $_.BaseName; Path = $_.FullName }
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
        DrawGlyph(g, "\uE721", x, y, "search");
        x += 52;
        using (Pen line = new Pen(Color.FromArgb(48, 255, 255, 255)))
            g.DrawLine(line, x, y + 8, x, y + 36);
        x += 12;
        DrawGlyph(g, "\uE8B7", x, y, "files");
        x += 46;
        DrawGlyph(g, "\uE774", x, y, "edge");
        x += 46;
        DrawGlyph(g, "\uE713", x, y, "settings");
        x += 46;
        DrawGlyph(g, "\uE70F", x, y, "note");
        x += 46;
        DrawGlyph(g, "\uE756", x, y, "term");
        x += 46;
        int shown = RunningCount;
        if (shown > 4) shown = 4;
        for (int i = 0; i < shown; i++) {
            DrawGlyph(g, "\uE737", x, y, "run:" + i);
            using (SolidBrush dot = new SolidBrush(Accent))
                FillRound(g, dot, x + 16, y + 36, 12, 4, 2);
            x += 46;
        }
        using (Font clockFont = new Font("Segoe UI", 12f, FontStyle.Bold))
        using (Font dateFont = new Font("Segoe UI", 8f))
        using (SolidBrush ib = new SolidBrush(Ink))
        using (SolidBrush mb = new SolidBrush(Muted)) {
            SizeF cs = g.MeasureString(Clock, clockFont);
            int cx = Width - 16 - (int)Math.Max(cs.Width, 54);
            g.DrawString(Clock, clockFont, ib, cx, 14);
            g.DrawString(DateLine, dateFont, mb, cx, 36);
        }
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

    void DrawGlyph(Graphics g, string glyph, int x, int y, string key) {
        if (Hover == keys.Count) {
            using (SolidBrush hb = new SolidBrush(Color.FromArgb(36, 255, 255, 255)))
                FillRound(g, hb, x, y, 44, 44, 14);
        }
        using (SolidBrush ib = new SolidBrush(Ink))
            g.DrawString(glyph, Font, ib, x + 12, y + 12);
        keys.Add(key);
        hits.Add(new Rectangle(x, y, 44, 44));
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
$menu.Size = New-Object System.Drawing.Size(420, 520)

$search = New-Object System.Windows.Forms.TextBox
$search.Dock = "Top"
$search.Font = New-Object System.Drawing.Font("Segoe UI", 12)
$search.BackColor = $field
$search.ForeColor = $ink
$search.BorderStyle = "FixedSingle"
$search.Height = 36

$list = New-Object System.Windows.Forms.ListBox
$list.Dock = "Fill"
$list.BorderStyle = "None"
$list.Font = New-Object System.Drawing.Font("Segoe UI", 11)
$list.BackColor = $glass
$list.ForeColor = $ink
$list.IntegralHeight = $false

$power = New-Object System.Windows.Forms.Button
$power.Text = "Exit to Windows"
$power.Dock = "Bottom"
$power.Height = 42
$power.FlatStyle = "Flat"
$power.UseVisualStyleBackColor = $false
$power.BackColor = $glass
$power.ForeColor = $muted
$power.FlatAppearance.BorderSize = 0
$power.Font = New-Object System.Drawing.Font("Segoe UI", 10)

$menu.Controls.Add($list)
$menu.Controls.Add($search)
$menu.Controls.Add($power)

$script:apps = @(Get-StartApps)
$script:runHandles = @()

function Update-AppList {
    $q = $search.Text.Trim()
    $list.BeginUpdate()
    $list.Items.Clear()
    foreach ($app in $script:apps) {
        if (-not $q -or $app.Name -like "*$q*") { [void]$list.Items.Add($app.Name) }
    }
    $list.EndUpdate()
}

function Open-SelectedApp {
    if ($list.SelectedIndex -lt 0) { return }
    $name = [string]$list.SelectedItem
    $app = $script:apps | Where-Object { $_.Name -eq $name } | Select-Object -First 1
    if ($app) {
        Start-Process -FilePath $app.Path
        $menu.Hide()
        $script:menuOpen = $false
    }
}

function Show-Launcher {
    if ($script:menuOpen) {
        $menu.Hide()
        $script:menuOpen = $false
        return
    }
    Update-AppList
    $menu.Left = [AetherShellNative]::Center([int]$dock.Left, [int]$dock.Width, [int]$menu.Width)
    $menu.Top = [AetherShellNative]::MenuTop([int]$dock.Top, [int]$menu.Height)
    [AetherShellNative]::RoundBox($menu.Handle, $menu.Width, $menu.Height, 28)
    $menu.Show()
    $search.Focus()
    $script:menuOpen = $true
}

$search.Add_TextChanged({ Update-AppList })
$list.Add_DoubleClick({ Open-SelectedApp })
$search.Add_KeyDown({
    if ($_.KeyCode -eq "Enter") { if ($list.Items.Count -gt 0) { $list.SelectedIndex = 0; Open-SelectedApp } }
    if ($_.KeyCode -eq "Escape") { $menu.Hide(); $script:menuOpen = $false }
})
$power.Add_Click({ $dock.Close() })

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
        "files" { Start-Process explorer.exe }
        "edge" { Start-Process "microsoft-edge:" }
        "settings" { Start-Process "ms-settings:" }
        "note" { Start-Process notepad.exe }
        "term" { try { Start-Process wt.exe } catch { Start-Process cmd.exe } }
        default {
            if ($key.StartsWith("run:")) {
                $n = [int]$key.Substring(4)
                if ($n -lt @($script:runHandles).Count) {
                    [AetherShellNative]::Activate($script:runHandles[$n])
                }
            }
        }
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
    if ($canvas.RunningCount -ne $n) { $canvas.RunningCount = $n }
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
    $canvas.Clock = Get-Date -Format "h:mm"
    $canvas.DateLine = Get-Date -Format "ddd MMM d"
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

} catch { }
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
        s.DockW = Math.Min(720, Math.Max(560, width - 120));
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
                [pscustomobject]@{ Name = $_.BaseName; Path = $_.FullName }
            }
        }
    }
    $apps | Sort-Object Name -Unique | Select-Object -First 400
}

$ink = [System.Drawing.Color]::FromArgb(245, 247, 252)
$muted = [System.Drawing.Color]::FromArgb(168, 176, 194)
$panel = [System.Drawing.Color]::FromArgb(28, 32, 44)
$chip = [System.Drawing.Color]::FromArgb(44, 50, 68)
$accent = [System.Drawing.Color]::FromArgb(88, 140, 255)

$top = New-Object System.Windows.Forms.Form
$top.FormBorderStyle = "None"
$top.ShowInTaskbar = $false
$top.TopMost = $true
$top.BackColor = $panel
$top.Height = 42
$top.StartPosition = "Manual"

$brand = New-Object System.Windows.Forms.Label
$brand.Text = "Aether"
$brand.ForeColor = $ink
$brand.Font = New-Object System.Drawing.Font("Segoe UI Semibold", 12)
$brand.AutoSize = $true
$brand.Location = New-Object System.Drawing.Point(18, 9)

$clock = New-Object System.Windows.Forms.Label
$clock.ForeColor = $ink
$clock.Font = New-Object System.Drawing.Font("Segoe UI", 10)
$clock.AutoSize = $true
$clock.Text = (Get-Date -Format "ddd  h:mm tt")

$exitBtn = New-Object System.Windows.Forms.Button
$exitBtn.Text = "Exit to Windows"
$exitBtn.FlatStyle = "Flat"
$exitBtn.FlatAppearance.BorderSize = 0
$exitBtn.BackColor = $accent
$exitBtn.ForeColor = [System.Drawing.Color]::White
$exitBtn.Size = New-Object System.Drawing.Size(140, 28)
$exitBtn.Font = New-Object System.Drawing.Font("Segoe UI Semibold", 9)

$top.Controls.AddRange(@($brand, $clock, $exitBtn))

$dock = New-Object System.Windows.Forms.Form
$dock.FormBorderStyle = "None"
$dock.ShowInTaskbar = $false
$dock.TopMost = $true
$dock.BackColor = $panel
$dock.StartPosition = "Manual"
$dock.Size = New-Object System.Drawing.Size(820, 74)
$dock.Padding = New-Object System.Windows.Forms.Padding(10, 12, 10, 12)

$row = New-Object System.Windows.Forms.FlowLayoutPanel
$row.Dock = "Fill"
$row.WrapContents = $false
$row.AutoScroll = $true
$row.BackColor = $panel
$row.FlowDirection = "LeftToRight"
$dock.Controls.Add($row)

function New-Chip($text, $onClick) {
    $b = New-Object System.Windows.Forms.Button
    $b.Text = $text
    $b.AutoSize = $true
    $b.Height = 42
    $b.MinimumSize = New-Object System.Drawing.Size(64, 42)
    $b.Margin = New-Object System.Windows.Forms.Padding(4, 2, 4, 2)
    $b.FlatStyle = "Flat"
    $b.UseVisualStyleBackColor = $false
    $b.FlatAppearance.BorderSize = 0
    $b.FlatAppearance.MouseOverBackColor = [System.Drawing.Color]::FromArgb(70, 96, 150)
    $b.FlatAppearance.MouseDownBackColor = [System.Drawing.Color]::FromArgb(48, 70, 120)
    $b.BackColor = $chip
    $b.ForeColor = $ink
    $b.Padding = New-Object System.Windows.Forms.Padding(10, 2, 10, 2)
    $b.Font = New-Object System.Drawing.Font("Segoe UI", 9)
    $b.Add_Click($onClick)
    return $b
}

$menu = New-Object System.Windows.Forms.Form
$menu.FormBorderStyle = "None"
$menu.ShowInTaskbar = $false
$menu.TopMost = $true
$menu.BackColor = $panel
$menu.StartPosition = "Manual"
$menu.Size = New-Object System.Drawing.Size(380, 520)
$menu.Padding = New-Object System.Windows.Forms.Padding(14)

$search = New-Object System.Windows.Forms.TextBox
$search.Dock = "Top"
$search.Font = New-Object System.Drawing.Font("Segoe UI", 12)
$search.Height = 36

$list = New-Object System.Windows.Forms.ListBox
$list.Dock = "Fill"
$list.BorderStyle = "None"
$list.Font = New-Object System.Drawing.Font("Segoe UI", 11)
$list.BackColor = $panel
$list.ForeColor = $ink
$list.IntegralHeight = $false

$menuTitle = New-Object System.Windows.Forms.Label
$menuTitle.Text = "Apps"
$menuTitle.Dock = "Top"
$menuTitle.Height = 28
$menuTitle.ForeColor = $muted
$menuTitle.Font = New-Object System.Drawing.Font("Segoe UI", 9)

$menu.Controls.Add($list)
$menu.Controls.Add($menuTitle)
$menu.Controls.Add($search)

$script:apps = @(Get-StartApps)

function Update-AppList {
    $q = $search.Text.Trim()
    $list.BeginUpdate()
    $list.Items.Clear()
    foreach ($app in $script:apps) {
        if (-not $q -or $app.Name -like "*$q*") { [void]$list.Items.Add($app.Name) }
    }
    $list.EndUpdate()
}

function Open-SelectedApp {
    if ($list.SelectedIndex -lt 0) { return }
    $name = [string]$list.SelectedItem
    $app = $script:apps | Where-Object { $_.Name -eq $name } | Select-Object -First 1
    if ($app) {
        Start-Process -FilePath $app.Path
        $menu.Hide()
        $script:menuOpen = $false
    }
}

$search.Add_TextChanged({ Update-AppList })
$list.Add_DoubleClick({ Open-SelectedApp })
$search.Add_KeyDown({
    if ($_.KeyCode -eq "Enter") { if ($list.Items.Count -gt 0) { $list.SelectedIndex = 0; Open-SelectedApp } }
    if ($_.KeyCode -eq "Escape") { $menu.Hide(); $script:menuOpen = $false }
})

function Show-Launcher {
    Update-AppList
    $menu.Left = $dock.Left
    $menu.Top = [AetherShellNative]::MenuTop([int]$dock.Top, [int]$menu.Height)
    [AetherShellNative]::RoundBox($menu.Handle, $menu.Width, $menu.Height, 28)
    $menu.Show()
    $search.Focus()
    $script:menuOpen = $true
}

function Start-Target($target) {
    Start-Process -FilePath $target
}

$row.Controls.Add((New-Chip "Start" { if ($script:menuOpen) { $menu.Hide(); $script:menuOpen = $false } else { Show-Launcher } }))
$row.Controls.Add((New-Chip "Files" { Start-Target "explorer.exe" }))
$row.Controls.Add((New-Chip "Edge" { Start-Target "microsoft-edge:" }))
$row.Controls.Add((New-Chip "Settings" { Start-Target "ms-settings:" }))
$row.Controls.Add((New-Chip "Notepad" { Start-Target "notepad.exe" }))
$row.Controls.Add((New-Chip "Terminal" { try { Start-Target "wt.exe" } catch { Start-Target "cmd.exe" } }))

$script:windowButtons = @()

function Update-Windows {
    $wins = [AetherShellNative]::Windows($script:selfPid)
    $sig = (@($wins | ForEach-Object { "$($_.Handle)|$($_.Title)" })) -join "`n"
    if ($sig -eq $script:lastSig) { return }
    $script:lastSig = $sig
    foreach ($b in $script:windowButtons) { $row.Controls.Remove($b); $b.Dispose() }
    $script:windowButtons = @()
    $i = 0
    foreach ($w in $wins) {
        if ($i -ge 8) { break }
        $title = $w.Title
        if ($title.Length -gt 22) { $title = $title.Substring(0, 22) + "…" }
        $btn = New-Chip $title { [AetherShellNative]::Activate([IntPtr]$this.Tag) }
        $btn.Tag = $w.Handle
        $row.Controls.Add($btn)
        $script:windowButtons += $btn
        $i++
    }
}

function Place-Shell {
    $b = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
    $s = [AetherShellNative]::Layout([int]$b.Left, [int]$b.Top, [int]$b.Width, [int]$b.Height)
    $top.SetBounds($s.X, $s.Y, $s.W, $s.H)
    $clock.Location = New-Object System.Drawing.Point($s.ClockX, 10)
    $exitBtn.Location = New-Object System.Drawing.Point($s.ExitX, 7)
    $dock.SetBounds($s.DockX, $s.DockY, $s.DockW, $s.DockH)
    $dock.BackColor = $panel
    $row.BackColor = $panel
    [AetherShellNative]::RoundBox($dock.Handle, $s.DockW, $s.DockH, $s.DockH)
    $area = New-Object AetherShellNative+RECT
    $area.Left = $s.X
    $area.Top = $s.AreaTop
    $area.Right = $s.AreaRight
    $area.Bottom = $s.AreaBottom
    [AetherShellNative]::SetWorkArea($area)
    [AetherShellNative]::HideTaskbars()
}

$exitBtn.Add_Click({
    $menu.Hide()
    $dock.Close()
})

$dock.Add_Shown({
    try {
        Place-Shell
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
    $clock.Text = Get-Date -Format "ddd  h:mm tt"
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
$top.Show()
$timer.Start()
[void]$dock.ShowDialog()
$tray.Visible = $false
$tray.Dispose()
$top.Close()

} catch {
    Write-Log $_
    try { Restore-Windows } catch { }
    [System.Windows.Forms.MessageBox]::Show(
        "Aether Shell stopped.`n$($_.Exception.Message)`n`nIf the taskbar is missing, run Restore Windows.bat",
        "Aether Shell"
    ) | Out-Null
}
