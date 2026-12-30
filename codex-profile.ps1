<#
.SYNOPSIS
  Run several ChatGPT / Codex desktop accounts side by side on Windows, each in its own
  window with its own colored icon (desktop, Start menu and taskbar).

.DESCRIPTION
  Unofficial community workaround - not affiliated with or supported by OpenAI.
  Each profile is a separate instance of the installed ChatGPT (Codex) app with its own folders:
    home = CODEX_HOME                      (Codex login, settings, conversations)
    data = CODEX_ELECTRON_USER_DATA_PATH   (window data, ChatGPT web session)
  Your normal ChatGPT / Codex app keeps working as before.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\codex-profile.ps1 -Install -Name Work -Color blue
.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\codex-profile.ps1 -List
.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\codex-profile.ps1 -Uninstall -Name Work              # keeps the login
  powershell -ExecutionPolicy Bypass -File .\codex-profile.ps1 -Uninstall -Name Work -RemoveData  # deletes it too
#>
[CmdletBinding(DefaultParameterSetName = 'Launch')]
param(
  [Parameter(Mandatory = $true, ParameterSetName = 'Launch')]
  [Parameter(Mandatory = $true, ParameterSetName = 'Install')]
  [Parameter(Mandatory = $true, ParameterSetName = 'Uninstall')]
  [ValidatePattern('^[A-Za-z0-9_-]+$')][string]$Name,

  [Parameter(Mandatory = $true, ParameterSetName = 'Install')][switch]$Install,
  [Parameter(ParameterSetName = 'Install')][string]$Color = 'blue',

  [Parameter(Mandatory = $true, ParameterSetName = 'Uninstall')][switch]$Uninstall,
  [Parameter(ParameterSetName = 'Uninstall')][switch]$RemoveData,

  [Parameter(Mandatory = $true, ParameterSetName = 'List')][switch]$List
)

$ErrorActionPreference = 'Stop'

# Everything lives here, outside AppData, because Windows redirects AppData for Store apps.
$Root       = Join-Path $env:USERPROFILE '.codex-profiles'
$ScriptCopy = Join-Path $Root 'codex-profile.ps1'
$Launcher   = Join-Path $Root 'codex-profile.exe'              # windowless starter for the shortcuts
$Colors     = [ordered]@{ red = 0; orange = 25; yellow = 45; green = 140; teal = 180; blue = 215; indigo = 240; purple = 270; pink = 330 }

if ($Name) {
  $ProfileDir = Join-Path $Root $Name
  $HomeDir    = Join-Path $ProfileDir 'home'
  $DataDir    = Join-Path $ProfileDir 'data'
  $IconPath   = Join-Path $ProfileDir 'icon.ico'
  $AppId      = "CodexProfiles.$Name.Profile"                  # taskbar identity of its windows and shortcuts
  $LinkName   = "ChatGPT ($Name).lnk"
  $DesktopLink = Join-Path ([Environment]::GetFolderPath('Desktop')) $LinkName
  $StartLink   = Join-Path ([Environment]::GetFolderPath('Programs')) $LinkName
  $LaunchArgs = "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$ScriptCopy`" -Name `"$Name`""
}

# A small windowed program that starts PowerShell with no console window, so nothing flashes on screen.
# Built here with the C# compiler included in Windows. It only runs codex-profile.ps1 from its own folder.
$LauncherSource = @'
using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;

static class CodexProfileLauncher {
  [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
  struct StartupInfo {
    public int cb; public string reserved, desktop, title;
    public int x, y, width, height, xChars, yChars, fill, flags; public short show, reserved2;
    public IntPtr reserved3, stdIn, stdOut, stdErr;
  }
  struct ProcessInfo { public IntPtr process, thread; public int processId, threadId; }

  [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
  static extern bool CreateProcess(string app, StringBuilder cmd, IntPtr pa, IntPtr ta, bool inherit, uint flags,
                                   IntPtr env, string dir, ref StartupInfo si, out ProcessInfo pi);
  [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int MessageBox(IntPtr w, string text, string title, uint type);

  [STAThread]
  static int Main() {
    // The arguments exactly as they were written (quotes included): everything after this program's own path.
    string line = Environment.CommandLine.TrimStart();
    int end = line.StartsWith("\"") ? line.IndexOf('"', 1) + 1 : line.IndexOf(' ');
    string args = (end <= 0 || end >= line.Length) ? "" : line.Substring(end).Trim();
    if (args == "/check") return 0;                              // the installer checks that Windows lets it run
    if (args == "") {
      MessageBox(IntPtr.Zero, "Open a ChatGPT profile from its shortcut, or run: codex-profile.exe -Name <profile>", "ChatGPT profile", 0x40);
      return 1;
    }
    string ps = Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe");
    string folder = AppDomain.CurrentDomain.BaseDirectory;
    string script = Path.Combine(folder, "codex-profile.ps1");
    var cmd = new StringBuilder("\"" + ps + "\" -NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File \"" + script + "\" " + args);
    var si = new StartupInfo(); si.cb = Marshal.SizeOf(si);
    ProcessInfo pi;
    // CREATE_NO_WINDOW: a console with no window, so nothing opens or flashes. No handles are passed on, so a
    // terminal (or WSL) that ran this program doesn't wait for the profile to close. It starts in its own folder,
    // not in the caller's (from WSL that would be a \\wsl.localhost share, kept by the app while it runs).
    if (!CreateProcess(ps, cmd, IntPtr.Zero, IntPtr.Zero, false, 0x08000000, IntPtr.Zero, folder, ref si, out pi)) {
      int error = Marshal.GetLastWin32Error();
      MessageBox(IntPtr.Zero, "Couldn't start PowerShell to open this ChatGPT profile: " + new System.ComponentModel.Win32Exception(error).Message,
                 "ChatGPT profile", 0x10);
      return error;
    }
    CloseHandle(pi.thread); CloseHandle(pi.process);
    return 0;
  }
}
'@

# Builds codex-profile.exe and checks that it runs. Returns $false if it can't be used.
function Install-Launcher {
  $tmp = Join-Path $Root 'codex-profile.new.exe'
  # Smart App Control blocks unsigned programs it doesn't know (and can switch itself on from evaluation mode).
  $sac = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\CI\Policy' -ErrorAction SilentlyContinue).VerifiedAndReputablePolicyState
  if ($sac -eq 1 -or $sac -eq 2) {
    Write-Warning 'Smart App Control is on, so the shortcuts start PowerShell directly, which can leave a terminal window open.'
    return $false
  }
  try {
    Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
    Add-Type -TypeDefinition $LauncherSource -OutputAssembly $tmp -OutputType WindowsApplication
    $p = Start-Process -FilePath $tmp -ArgumentList '/check' -PassThru -Wait
    if ($p.ExitCode -ne 0) { throw "it exited with code $($p.ExitCode)" }
    Move-Item -LiteralPath $tmp -Destination $Launcher -Force
    $true
  } catch {
    Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
    Write-Warning "Couldn't set up codex-profile.exe ($($_.Exception.Message)). The shortcuts will start PowerShell directly."
    $false
  }
}

# Inside a Store app (e.g. a terminal in Claude Desktop) AppData writes can be redirected to that app's private
# folder. Only the Start menu shortcut is in AppData, so it is the only thing affected.
function Test-AppDataRedirected {
  $probeName = "CodexProfiles-probe-$PID"
  $probe = Join-Path $env:APPDATA $probeName
  New-Item -ItemType Directory -Force -Path $probe | Out-Null
  try {
    [bool](Get-ChildItem (Join-Path $env:LOCALAPPDATA 'Packages') -Directory -ErrorAction SilentlyContinue |
      Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName "LocalCache\Roaming\$probeName") } | Select-Object -First 1)
  } finally { Remove-Item -LiteralPath $probe -Force -ErrorAction SilentlyContinue }
}

function Get-Codex {
  $pkg = Get-AppxPackage -Name 'OpenAI.Codex' -ErrorAction SilentlyContinue | Select-Object -First 1
  $exe = Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps\chatgpt-desktop.exe'
  if (-not $pkg -or -not (Test-Path -LiteralPath $exe)) { throw 'The ChatGPT (Codex) app was not found. Install it from the Microsoft Store first.' }
  [pscustomobject]@{ Exe = $exe; Version = [string]$pkg.Version
    Logo = Join-Path $pkg.InstallLocation 'assets\Square44x44Logo.targetsize-256_altform-unplated.png' }
}

function Get-CodexBuild { try { (Get-Codex).Version } catch { $null } }   # $null while Windows swaps the package

function Get-ProfileProcessIds([string]$dir) {
  $pattern = 'user-data-dir="?' + [regex]::Escape($dir) + '("|\s|$)'
  @(Get-CimInstance Win32_Process -Filter "Name='ChatGPT.exe'" |
    Where-Object { $_.CommandLine -match $pattern } | ForEach-Object { [uint32]$_.ProcessId })
}

# Waits while the profile runs (branding any window it opens later). Then reports whether the app's version changed
# within ~2 minutes of closing: then an update closed it, not the user.
function Test-ClosedByUpdate {
  $build = Get-CodexBuild
  $pids = Get-ProfileProcessIds $DataDir
  for ($tick = 1; $pids.Count; $tick++) {
    Start-Sleep -Seconds 3
    [void][CodexProfilesNative]::BrandWindows($pids, $AppId, $IconPath)
    if ($tick % 5) { continue }
    $pids = Get-ProfileProcessIds $DataDir
    $now = Get-CodexBuild
    if ($now) { $build = $now }
  }
  for ($i = 0; $i -lt 24; $i++) {
    $now = Get-CodexBuild
    if ($now -and $build -and $now -ne $build) { return $true }
    Start-Sleep -Seconds 5
  }
  $false
}

function Import-Native {
  if ('CodexProfilesNative' -as [type]) { return }
  Add-Type -ReferencedAssemblies System.Drawing -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.IO;
using System.Runtime.InteropServices;

public static class CodexProfilesNative {
  // ---------- icon: the app's white logo on a colored rounded tile ----------
  public static void MakeIcon(Bitmap logo, double hue, string icoPath) {
    var img = new Bitmap(256, 256, PixelFormat.Format32bppArgb);
    using (var g = Graphics.FromImage(img))
    using (var tile = new GraphicsPath())
    using (var brush = new SolidBrush(FromHsl(255, hue % 360, 0.75, 0.45))) {
      g.SmoothingMode = SmoothingMode.AntiAlias;
      g.InterpolationMode = InterpolationMode.HighQualityBicubic;
      int d = 104;
      tile.AddArc(4, 4, d, d, 180, 90); tile.AddArc(252 - d, 4, d, d, 270, 90);
      tile.AddArc(252 - d, 252 - d, d, d, 0, 90); tile.AddArc(4, 252 - d, d, d, 90, 90);
      tile.CloseFigure();
      g.FillPath(brush, tile);
      g.DrawImage(logo, 28, 28, 200, 200);
    }
    int[] sizes = { 256, 64, 48, 32, 16 };
    var pngs = new List<byte[]>();
    foreach (int sz in sizes) {
      using (var b = new Bitmap(sz, sz, PixelFormat.Format32bppArgb)) {
        using (var g = Graphics.FromImage(b)) { g.InterpolationMode = InterpolationMode.HighQualityBicubic; g.DrawImage(img, 0, 0, sz, sz); }
        using (var ms = new MemoryStream()) { b.Save(ms, ImageFormat.Png); pngs.Add(ms.ToArray()); }
      }
    }
    img.Dispose();
    using (var w = new BinaryWriter(File.Create(icoPath))) {
      w.Write((ushort)0); w.Write((ushort)1); w.Write((ushort)sizes.Length);
      int off = 6 + 16 * sizes.Length;
      for (int i = 0; i < sizes.Length; i++) {
        byte d = (byte)(sizes[i] >= 256 ? 0 : sizes[i]);
        w.Write(d); w.Write(d); w.Write((byte)0); w.Write((byte)0);
        w.Write((ushort)1); w.Write((ushort)32); w.Write((uint)pngs[i].Length); w.Write((uint)off);
        off += pngs[i].Length;
      }
      foreach (var p in pngs) w.Write(p);
    }
  }
  static Color FromHsl(int a, double h, double s, double l) {
    double c = (1 - Math.Abs(2 * l - 1)) * s, hp = h / 60.0, x = c * (1 - Math.Abs(hp % 2 - 1)), m = l - c / 2, r = 0, g = 0, b = 0;
    switch (((int)Math.Floor(hp)) % 6) {
      case 0: r = c; g = x; break; case 1: r = x; g = c; break; case 2: g = c; b = x; break;
      case 3: g = x; b = c; break; case 4: r = x; b = c; break; default: r = c; b = x; break;
    }
    return Color.FromArgb(a, Clamp(r + m), Clamp(g + m), Clamp(b + m));
  }
  static int Clamp(double v) { return Math.Max(0, Math.Min(255, (int)Math.Round(v * 255))); }

  // ---------- per-window taskbar identity + icon ----------
  [StructLayout(LayoutKind.Sequential)] public struct PROPERTYKEY { public Guid fmtid; public uint pid; }
  [StructLayout(LayoutKind.Explicit, Size = 24)] public struct PROPVARIANT { [FieldOffset(0)] public ushort vt; [FieldOffset(8)] public IntPtr p; }
  [ComImport, Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  interface IPropertyStore {
    [PreserveSig] int GetCount(out uint c);
    [PreserveSig] int GetAt(uint i, out PROPERTYKEY k);
    [PreserveSig] int GetValue(ref PROPERTYKEY k, out PROPVARIANT v);
    [PreserveSig] int SetValue(ref PROPERTYKEY k, ref PROPVARIANT v);
    [PreserveSig] int Commit();
  }
  delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("shell32.dll")] static extern int SHGetPropertyStoreForWindow(IntPtr h, ref Guid iid, [MarshalAs(UnmanagedType.Interface)] out IPropertyStore ps);
  [DllImport("ole32.dll")] static extern int PropVariantClear(ref PROPVARIANT pv);
  [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
  static extern int SHGetPropertyStoreFromParsingName(string path, IntPtr bc, int flags, ref Guid iid, [MarshalAs(UnmanagedType.Interface)] out IPropertyStore ps);
  [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc cb, IntPtr l);
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] static extern int GetWindowTextLength(IntPtr h);
  [DllImport("user32.dll")] static extern IntPtr GetWindow(IntPtr h, uint cmd);
  [DllImport("user32.dll")] static extern int GetSystemMetrics(int i);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr LoadImage(IntPtr hi, string name, uint type, int cx, int cy, uint flags);
  [DllImport("user32.dll")] static extern IntPtr SendMessage(IntPtr h, uint msg, IntPtr w, IntPtr l);
  static readonly Guid AUM = new Guid("9F4C2855-9F79-4B39-A8D0-E1D42DE1D5F3");

  static void SetStr(IPropertyStore ps, uint pid, string val) {
    var k = new PROPERTYKEY { fmtid = AUM, pid = pid };
    var v = new PROPVARIANT { vt = 31, p = Marshal.StringToCoTaskMemUni(val) };   // VT_LPWSTR
    ps.SetValue(ref k, ref v);
    PropVariantClear(ref v);
  }

  static string GetStr(IPropertyStore ps, uint pid) {
    var k = new PROPERTYKEY { fmtid = AUM, pid = pid };
    PROPVARIANT v;
    if (ps.GetValue(ref k, out v) != 0) return null;
    string s = v.vt == 31 ? Marshal.PtrToStringUni(v.p) : null;
    PropVariantClear(ref v);
    return s;
  }

  // The same AppUserModel.ID on a shortcut ties the profile's windows to it: pinning a window pins this shortcut
  // (its icon, and it opens the profile), and the windows show under that pin.
  public static int SetShortcutId(string lnk, string appId) {
    Guid iid = typeof(IPropertyStore).GUID;
    IPropertyStore ps;
    int hr = SHGetPropertyStoreFromParsingName(lnk, IntPtr.Zero, 2, ref iid, out ps);   // GPS_READWRITE
    if (hr != 0) return hr;
    SetStr(ps, 5, appId);
    hr = ps.Commit();
    Marshal.ReleaseComObject(ps);
    return hr;
  }

  static string iconPath; static IntPtr bigIcon, smallIcon;

  public static int BrandWindows(uint[] pids, string appId, string icon) {
    var set = new HashSet<uint>(pids);
    var wins = new List<IntPtr>();
    EnumWindows((h, l) => {
      uint pid; GetWindowThreadProcessId(h, out pid);
      if (set.Contains(pid) && IsWindowVisible(h) && GetWindowTextLength(h) > 0 && GetWindow(h, 4) == IntPtr.Zero) wins.Add(h);
      return true;
    }, IntPtr.Zero);
    if (iconPath != icon) {                                       // loaded once: this runs every few seconds
      iconPath = icon;
      bigIcon   = LoadImage(IntPtr.Zero, icon, 1, GetSystemMetrics(11), GetSystemMetrics(12), 0x10);
      smallIcon = LoadImage(IntPtr.Zero, icon, 1, GetSystemMetrics(49), GetSystemMetrics(50), 0x10);
    }
    IntPtr big = bigIcon, small = smallIcon;
    foreach (var h in wins) {
      Guid iid = typeof(IPropertyStore).GUID;
      IPropertyStore ps;
      if (SHGetPropertyStoreForWindow(h, ref iid, out ps) == 0) {
        bool done = GetStr(ps, 5) == appId;                       // already branded
        // Only the AppUserModel.ID is set; the profile's shortcuts carry the same ID (SetShortcutId), so the
        // taskbar takes the button icon and the pin from them. Relaunch properties on the window are not set:
        // they made Windows 11 resolve the icon through the Store (MSIX) package and show a blank page.
        // The taskbar picks the icon when the button appears: a window branded after that keeps the default icon.
        if (!done) { SetStr(ps, 5, appId); ps.Commit(); }           // AppUserModel.ID -> own taskbar button
        Marshal.ReleaseComObject(ps);
        if (done) continue;
      }
      SendMessage(h, 0x80, (IntPtr)1, big);     // WM_SETICON big
      SendMessage(h, 0x80, IntPtr.Zero, small); // WM_SETICON small
    }
    return wins.Count;
  }
}
'@
}

function New-Shortcut([string]$path, [bool]$windowless) {
  $s = (New-Object -ComObject WScript.Shell).CreateShortcut($path)
  if ($windowless) { $s.TargetPath = $Launcher; $s.Arguments = "-Name `"$Name`"" }
  else { $s.TargetPath = 'powershell.exe'; $s.Arguments = $LaunchArgs }
  $s.IconLocation = $IconPath
  $s.Description  = "ChatGPT / Codex - $Name profile"
  $s.Save()
  $hr = [CodexProfilesNative]::SetShortcutId($path, $AppId)
  if ($hr -ne 0) { Write-Warning "Couldn't tie $path to the profile's windows (0x$($hr.ToString('X8')))." }
}

switch ($PSCmdlet.ParameterSetName) {

  'Install' {
    $hue = 0.0
    if ($Colors.Contains($Color.ToLower())) { $hue = $Colors[$Color.ToLower()] }
    elseif (-not [double]::TryParse($Color, [ref]$hue) -or $hue -lt 0 -or $hue -gt 360) {
      throw "Unknown color '$Color'. Use one of: $($Colors.Keys -join ', '), or a hue number from 0 to 360."
    }
    $codex = Get-Codex
    New-Item -ItemType Directory -Force -Path $HomeDir, $DataDir | Out-Null
    if ($PSCommandPath -ne $ScriptCopy) { Copy-Item -LiteralPath $PSCommandPath -Destination $ScriptCopy -Force }

    Add-Type -AssemblyName System.Drawing
    Import-Native
    $logo = New-Object System.Drawing.Bitmap $codex.Logo
    [CodexProfilesNative]::MakeIcon($logo, $hue, $IconPath)
    $logo.Dispose()

    $windowless = Install-Launcher
    New-Shortcut $DesktopLink $windowless
    Write-Host "Profile '$Name' installed."
    Write-Host "  Shortcut : $DesktopLink"
    if (Test-AppDataRedirected) { Write-Warning 'No Start menu shortcut: this PowerShell runs inside a Store app. Run this again from PowerShell opened from the Start menu to get one.' }
    else { New-Shortcut $StartLink $windowless; Write-Host "             $StartLink" }
    Write-Host "  Data     : $ProfileDir"
    Write-Host 'Open it from the shortcut and sign in. Sign in to one account at a time.'
  }

  'Launch' {
    $codex = Get-Codex
    if (-not (Test-Path -LiteralPath $IconPath)) { throw "Profile '$Name' isn't installed. Run this with -Install first." }
    Import-Native

    # One profile starts at a time: the app crashed in testing when two instances started in the same second.
    $turn = New-Object System.Threading.Mutex($false, 'Local\CodexProfiles.Start')
    try { $hasTurn = $turn.WaitOne(60000) } catch [System.Threading.AbandonedMutexException] { $hasTurn = $true }

    $branded = $false
    for ($try = 1; $try -le 3 -and -not $branded; $try++) {
      $env:CODEX_HOME = $HomeDir
      $env:CODEX_ELECTRON_USER_DATA_PATH = $DataDir
      Start-Process -FilePath $codex.Exe -ArgumentList "--user-data-dir=`"$DataDir`""
      $missing = 0
      for ($i = 0; $i -lt 45; $i++) {                           # wait up to ~90 s for the window
        Start-Sleep -Seconds 2
        $pids = Get-ProfileProcessIds $DataDir
        if ($pids.Count) {
          $missing = 0
          if ([CodexProfilesNative]::BrandWindows($pids, $AppId, $IconPath) -gt 0) { $branded = $true; break }
        } elseif (++$missing -ge 4) { break }                   # it died before showing a window: start it again
      }
      if ($pids.Count) { break }
    }
    if ($hasTurn) { $turn.ReleaseMutex() }
    $turn.Dispose()

    # Stay in the background and reopen the profile if an app update closes it (one watcher per profile).
    $watch = New-Object System.Threading.Mutex($false, "Local\CodexProfiles.$Name.Watch")
    try { if (-not $watch.WaitOne(0)) { return } } catch [System.Threading.AbandonedMutexException] { }
    $reopen = Test-ClosedByUpdate
    $watch.ReleaseMutex(); $watch.Dispose()
    if ($reopen) {
      $started = $false
      if (Test-Path -LiteralPath $Launcher) {
        try { Start-Process -FilePath $Launcher -ArgumentList "-Name `"$Name`""; $started = $true } catch { }
      }
      if (-not $started) { Start-Process -FilePath 'powershell.exe' -ArgumentList $LaunchArgs -WindowStyle Hidden }
    }
  }

  'Uninstall' {
    if (-not (Test-Path -LiteralPath $ProfileDir)) { throw "There is no profile named '$Name'." }
    for ($i = 0; $i -lt 15 -and (Get-ProfileProcessIds $DataDir).Count; $i++) { Start-Sleep -Seconds 1 }   # it may still be closing
    if ((Get-ProfileProcessIds $DataDir).Count) { throw "Close the ChatGPT ($Name) window first (also quit it from the system tray)." }
    Remove-Item -LiteralPath $DesktopLink, $StartLink, $IconPath -Force -ErrorAction SilentlyContinue
    Write-Host "Removed shortcuts and icon for '$Name'."
    if ($RemoveData) { Remove-Item -LiteralPath $ProfileDir -Recurse -Force; Write-Host "Deleted $ProfileDir" }
    else { Write-Host "Login and conversations kept in $ProfileDir (install the same name to reuse them, or add -RemoveData to delete them)." }
  }

  'List' {
    $dirs = @(Get-ChildItem -LiteralPath $Root -Directory -ErrorAction SilentlyContinue | Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'home') })
    if (-not $dirs) { Write-Host 'No profiles installed.'; return }
    $dirs | ForEach-Object {
      [pscustomobject]@{
        Profile   = $_.Name
        Installed = Test-Path -LiteralPath (Join-Path $_.FullName 'icon.ico')
        SignedIn  = Test-Path -LiteralPath (Join-Path $_.FullName 'home\auth.json')
        Running   = [bool](Get-ProfileProcessIds (Join-Path $_.FullName 'data')).Count
      }
    } | Format-Table -AutoSize
  }
}
