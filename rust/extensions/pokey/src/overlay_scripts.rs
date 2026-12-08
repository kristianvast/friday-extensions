#[cfg(target_os = "windows")]
pub(crate) const WINDOWS_OVERLAY_PS1: &str = r##"param([string]$StatePath)
Add-Type -AssemblyName System.Windows.Forms,System.Drawing
Add-Type @"
using System;
using System.Runtime.InteropServices;
public static class PokeyWin32 {
  [DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr h, int idx);
  [DllImport("user32.dll")] public static extern int SetWindowLong(IntPtr h, int idx, int val);
  [DllImport("user32.dll")] public static extern short GetAsyncKeyState(int vKey);
}
"@
$f = New-Object System.Windows.Forms.Form
$f.FormBorderStyle = 'None'
$f.TopMost = $true
$f.ShowInTaskbar = $false
$f.BackColor = [System.Drawing.Color]::Magenta
$f.TransparencyKey = [System.Drawing.Color]::Magenta
$f.Size = New-Object System.Drawing.Size(140, 140)
$f.Add_Shown({
  $ex = [PokeyWin32]::GetWindowLong($f.Handle, -20)
  [void][PokeyWin32]::SetWindowLong($f.Handle, -20, $ex -bor 0x80000 -bor 0x20 -bor 0x80)
})
$t = New-Object System.Windows.Forms.Timer
$t.Interval = 16
$t.Add_Tick({
  if (-not (Test-Path $StatePath)) { $f.Close(); return }
  $p = [System.Windows.Forms.Cursor]::Position
  $f.Location = New-Object System.Drawing.Point(($p.X - 18), ($p.Y - 12))
  $f.Invalidate()
})
$f.Add_Paint({
  param($s, $e)
  $g = $e.Graphics
  $g.SmoothingMode = 'AntiAlias'
  $down = ([PokeyWin32]::GetAsyncKeyState(0x01) -band 0x8000) -ne 0
  $dy = if ($down) { 6 } else { 0 }
  $brush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(247, 198, 163))
  $pen = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(24, 24, 28), 3)
  $g.FillEllipse($brush, 10, 4 + $dy, 22, 46)
  $g.DrawEllipse($pen, 10, 4 + $dy, 22, 46)
  $g.FillEllipse($brush, 4, 34 + $dy, 48, 44)
  $g.DrawEllipse($pen, 4, 34 + $dy, 48, 44)
  $brush.Dispose(); $pen.Dispose()
})
$t.Start()
[void]$f.ShowDialog()
"##;

#[cfg(target_os = "linux")]
pub(crate) const LINUX_OVERLAY_PY: &str = r##"import json, os, sys
try:
    import tkinter as tk
except Exception:
    sys.exit(0)
state_path = sys.argv[1] if len(sys.argv) > 1 else ""
root = tk.Tk()
root.overrideredirect(True)
root.attributes("-topmost", True)
try:
    root.wm_attributes("-alpha", 0.92)
except Exception:
    pass
c = tk.Canvas(root, width=72, height=72, highlightthickness=0, bg="#111827")
c.pack()
def tick():
    if not state_path or not os.path.exists(state_path):
        root.destroy()
        return
    try:
        st = json.load(open(state_path))
        if not st.get("enabled"):
            root.destroy()
            return
        color = st.get("config", {}).get("color", "#F7C6A3")
    except Exception:
        color = "#F7C6A3"
    x, y = root.winfo_pointerxy()
    root.geometry(f"72x72+{x+6}+{y+6}")
    c.delete("all")
    c.create_oval(24, 4, 42, 42, fill=color, outline="#111", width=2)
    c.create_oval(14, 26, 56, 64, fill=color, outline="#111", width=2)
    root.after(16, tick)
tick()
root.mainloop()
"##;
