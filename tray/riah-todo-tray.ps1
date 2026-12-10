# Riah To-Do tray -- today's list by the clock. Windows only, zero installs.
#
# CLICK, never hover -- hover-to-pop-up was rejected out of hand. Hovering the
# icon does nothing at all.
#
# Left-click icon : opens the note in the TOP-RIGHT corner of the screen.
# Click anywhere out: it goes away, and stays away until the icon is clicked again.
# Click a row     : ticks it off (or un-ticks it). Writes straight to the file.
# Right-click row : menu -- Edit, or move it to Today / Tomorrow / Later.
# Hover a row, click z : sleeps it (off the list, not done).
# WAKE on a sleeping row puts it back. BACK TO LIST returns to the list.
# Hover a row, click + : starts a subtask.
# Type + Enter    : adds a priority.
# Esc, or the x   : closes it too.
# Right-click icon: menu, incl. "Open the board" (the full page).
#
# There is NO server in the middle. The list is a JSON file and this script reads
# and writes it directly, so the note keeps working when nothing else is running.
# Riah Code and the board write the same file; a poll picks their changes up.
#
# NOTE: keep this file ASCII-only (Windows PowerShell 5.1).

$ErrorActionPreference = 'SilentlyContinue'
$script:HasNative = $false
$script:DpiAware = $false

$script:Root    = Split-Path -Parent (Split-Path -Parent $PSCommandPath)
$script:LogPath = Join-Path $script:Root 'scratch\tray.log'

# The note is a script, not an installed program, so updating it means editing
# this file. A copy already running would keep the old behaviour for as long as
# it stays up -- which makes a real fix look like it did not work. Remember what
# we loaded, and pick up a newer one while nothing is open.
$script:ScriptStamp  = $null
$script:PendingStamp = $null
try { $script:ScriptStamp = (Get-Item $PSCommandPath).LastWriteTimeUtc.Ticks } catch {}

function Write-TrayLog([string]$msg) {
  try {
    $dir = Split-Path -Parent $script:LogPath
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $line = '{0} {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $msg
    Add-Content -Path $script:LogPath -Value $line -Encoding ASCII
  } catch {}
}

if ([System.Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') {
  Start-Process -FilePath 'powershell.exe' -WindowStyle Hidden -ArgumentList @(
    '-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-STA',
    '-File', ('"{0}"' -f $PSCommandPath)
  ) | Out-Null
  exit 0
}

# A note started from inside a Claude session (an agent restarting it) lives in
# that session's process tree. Claude ends the tree when the session closes, so
# the note vanished with no log line (2026-12-08, ~19:00), and Claude's app can
# hand it a private copy of AppData, so its saves never reached the real list.
# Hand the start to Windows instead (WMI), like a launch from the desktop.
# Test runs point the note at their own file and stay where they are.
function Test-InsideClaude {
  try {
    $procId = $PID
    $child = $null
    for ($i = 0; $i -lt 16; $i++) {
      $p = Get-CimInstance Win32_Process -Filter ('ProcessId=' + $procId) -ErrorAction Stop
      if (-not $p) { return $false }
      # A recycled PID is not our parent: a parent starts before its child.
      if ($child -and $p.CreationDate -gt $child.CreationDate) { return $false }
      if ($i -gt 0 -and [string]$p.Name -match '^claude') { return $true }
      if (-not $p.ParentProcessId -or $p.ParentProcessId -eq $procId) { return $false }
      $child = $p
      $procId = $p.ParentProcessId
    }
  } catch {}
  return $false
}
if (-not $env:RIAH_TODO_FILE -and -not $env:RIAH_TODO_DIR -and -not $env:RIAH_TODO_TRAY_SHOT -and
    -not $env:RIAH_TODO_STAY) {
  if (Test-InsideClaude) {
    try {
      $vbs = Join-Path (Split-Path -Parent $PSCommandPath) 'tray-hidden.vbs'
      $r = Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{
        CommandLine = ('wscript.exe //B //Nologo "' + $vbs + '"')
        CurrentDirectory = (Split-Path -Parent $PSCommandPath)
      }
      if ($r.ReturnValue -eq 0) { Write-TrayLog 'detached_from_claude'; exit 0 }
      Write-TrayLog ('detach_failed rc=' + $r.ReturnValue)
    } catch { Write-TrayLog ('detach_failed ' + $_.Exception.Message) }
  }
}

# --- native helpers, compiled once and kept ---
# Add-Type -TypeDefinition runs the C# compiler on every start: about a second
# per block and a burst of CPU, which made the note take ~6s to appear. All of
# it is one source now, compiled once into scratch\ and loaded from there after
# that. The file name carries a hash of the source, so an edit here gets a fresh
# build and an old one is never loaded by mistake.
$script:NativeSrc = @'
using System;
using System.Drawing;
using System.Runtime.InteropServices;
using System.Windows.Forms;
namespace RiahTodo {
  public static class Native {
    [StructLayout(LayoutKind.Sequential)]
    public struct RECT { public int Left; public int Top; public int Right; public int Bottom; }
    [StructLayout(LayoutKind.Sequential)]
    public struct NOTIFYICONIDENTIFIER {
      public uint cbSize;
      public IntPtr hWnd;
      public uint uID;
      public Guid guidItem;
    }
    [StructLayout(LayoutKind.Sequential)]
    public struct POINT { public int X; public int Y; }
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
    [DllImport("user32.dll")] public static extern bool SetProcessDpiAwarenessContext(IntPtr value);
    [DllImport("user32.dll")] public static extern bool AllowSetForegroundWindow(int pid);
    [DllImport("user32.dll")] public static extern bool DestroyIcon(IntPtr handle);
    [DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int value, int size);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr hWnd, IntPtr hdcBlt, uint nFlags);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern IntPtr WindowFromPoint(POINT p);
    [DllImport("user32.dll")] public static extern IntPtr GetAncestor(IntPtr hwnd, uint flags);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)]
    public static extern int GetClassName(IntPtr hWnd, System.Text.StringBuilder lpClassName, int nMaxCount);
    [DllImport("user32.dll", SetLastError=true)]
    public static extern bool SetWindowPos(IntPtr hWnd, IntPtr hWndInsertAfter,
      int X, int Y, int cx, int cy, uint uFlags);
    [DllImport("shell32.dll", SetLastError=true)]
    public static extern int Shell_NotifyIconGetRect(ref NOTIFYICONIDENTIFIER identifier, out RECT iconLocation);
  }

  // Its own app identity on the taskbar. Without it Windows files the window
  // under powershell.exe, shows the PowerShell icon, and a pin pins PowerShell.
  public static class AppIdentity {
    [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
    static extern int SetCurrentProcessExplicitAppUserModelID(string appId);
    [DllImport("shell32.dll")]
    static extern int SHGetPropertyStoreForWindow(IntPtr hwnd, ref Guid riid, out IPropertyStore store);
    [DllImport("ole32.dll")]
    static extern int PropVariantClear(ref PropVariant pv);

    [StructLayout(LayoutKind.Sequential, Pack = 4)]
    struct PropertyKey { public Guid fmtid; public uint pid; public PropertyKey(Guid g, uint p) { fmtid = g; pid = p; } }

    [StructLayout(LayoutKind.Explicit)]
    struct PropVariant {
      [FieldOffset(0)] public ushort vt;
      [FieldOffset(8)] public IntPtr p;
      [FieldOffset(16)] public IntPtr p2;
    }

    [ComImport, Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IPropertyStore {
      [PreserveSig] int GetCount(out uint count);
      [PreserveSig] int GetAt(uint index, out PropertyKey key);
      [PreserveSig] int GetValue(ref PropertyKey key, out PropVariant value);
      [PreserveSig] int SetValue(ref PropertyKey key, ref PropVariant value);
      [PreserveSig] int Commit();
    }

    static readonly Guid AppModel = new Guid("9F4C2855-9F79-4B39-A8D0-E1D42DE1D5F3");

    public static int SetProcess(string appId) { return SetCurrentProcessExplicitAppUserModelID(appId); }

    static int SetString(IPropertyStore store, uint pid, string value) {
      PropertyKey key = new PropertyKey(AppModel, pid);
      PropVariant pv = new PropVariant();
      pv.vt = 31; // VT_LPWSTR
      pv.p = Marshal.StringToCoTaskMemUni(value);
      try { return store.SetValue(ref key, ref pv); }
      finally { PropVariantClear(ref pv); }
    }

    // Relaunch command, icon and name first, then the id: the taskbar reads the
    // relaunch details when the id is set.
    public static int SetWindow(IntPtr hwnd, string appId, string command, string icon, string name) {
      Guid iid = new Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99");
      IPropertyStore store;
      int hr = SHGetPropertyStoreForWindow(hwnd, ref iid, out store);
      if (hr != 0 || store == null) return hr;
      try {
        SetString(store, 2, command);
        SetString(store, 3, icon);
        SetString(store, 4, name);
        hr = SetString(store, 5, appId);
        store.Commit();
        return hr;
      } finally { Marshal.ReleaseComObject(store); }
    }
  }

  // A borderless window ignores the taskbar button unless it carries the
  // minimize style, and WinForms only lets a subclass set that before the
  // window exists.
  public class NoteForm : Form {
    protected override CreateParams CreateParams {
      get {
        CreateParams cp = base.CreateParams;
        cp.Style |= 0x00020000; // WS_MINIMIZEBOX: the taskbar button minimizes and restores it
        cp.Style |= 0x00080000; // WS_SYSMENU: the taskbar button's right-click can close it
        return cp;
      }
    }
  }

  // The dark colours for the ... menu.
  public class DarkMenuColors : ProfessionalColorTable {
    static readonly Color Bg = Color.FromArgb(24, 24, 28);
    static readonly Color Hover = Color.FromArgb(38, 38, 44);
    static readonly Color Line = Color.FromArgb(50, 50, 54);
    public override Color ToolStripDropDownBackground { get { return Bg; } }
    public override Color ImageMarginGradientBegin { get { return Bg; } }
    public override Color ImageMarginGradientMiddle { get { return Bg; } }
    public override Color ImageMarginGradientEnd { get { return Bg; } }
    public override Color MenuBorder { get { return Line; } }
    public override Color MenuItemBorder { get { return Hover; } }
    public override Color MenuItemSelected { get { return Hover; } }
    public override Color MenuItemSelectedGradientBegin { get { return Hover; } }
    public override Color MenuItemSelectedGradientEnd { get { return Hover; } }
    public override Color SeparatorDark { get { return Line; } }
    public override Color SeparatorLight { get { return Bg; } }
  }
}
'@

function Import-NativeTypes([bool]$compile = $true) {
  if ('RiahTodo.Native' -as [type]) { return $true }
  $dir = Join-Path $script:Root 'scratch'
  $hash = ''
  try {
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $bytes = $sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($script:NativeSrc))
    $hash = ([System.BitConverter]::ToString($bytes, 0, 6)).Replace('-', '').ToLowerInvariant()
  } catch {}
  $name = 'riah-todo-native-' + $hash + '.dll'
  $dll = Join-Path $dir $name
  if ($hash -and (Test-Path -LiteralPath $dll)) {
    try {
      Add-Type -Path $dll -ErrorAction Stop
      if ('RiahTodo.Native' -as [type]) { return $true }
    } catch { Write-TrayLog ('native_load_fail ' + $_.Exception.Message) }
  }
  if (-not $compile) { return $false }
  $refs = @('System.Windows.Forms', 'System.Drawing')
  if ($hash) {
    try {
      if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
      # Build beside it under a name of its own, then rename into place, so two
      # copies starting together never load a half-written file.
      $tmp = Join-Path $dir ('riah-todo-native-' + $hash + '.' + $PID + '.build.dll')
      Add-Type -TypeDefinition $script:NativeSrc -Language CSharp -ReferencedAssemblies $refs `
        -OutputAssembly $tmp -OutputType Library -ErrorAction Stop
      try { Move-Item -LiteralPath $tmp -Destination $dll -ErrorAction Stop }
      catch { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
      Add-Type -Path $dll -ErrorAction Stop
      Write-TrayLog ('native_built ' + $name)
      # Builds of older source. One still loaded by a running copy is locked and
      # simply stays until next time.
      Get-ChildItem -LiteralPath $dir -Filter 'riah-todo-native-*.dll' -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -ne $name } |
        ForEach-Object { Remove-Item -LiteralPath $_.FullName -Force -ErrorAction SilentlyContinue }
    } catch { Write-TrayLog ('native_cache_fail ' + $_.Exception.Message) }
  }
  # Last resort: compile in memory, the old way. Slower, never missing.
  if (-not ('RiahTodo.Native' -as [type])) {
    try {
      Add-Type -TypeDefinition $script:NativeSrc -Language CSharp -ReferencedAssemblies $refs -ErrorAction Stop
    } catch { Write-TrayLog ('native_type_fail ' + $_.Exception.Message) }
  }
  return [bool]('RiahTodo.Native' -as [type])
}

# Shot mode is the visual smoke test: draw the note, save it as a PNG, quit.
# It must not fight the real tray for the single-instance mutex.
$script:ShotPath = $env:RIAH_TODO_TRAY_SHOT
if (-not $script:ShotPath) {
  $created = $false
  # Script-scoped: a reload has to let go of this before its replacement starts,
  # or the replacement sees the name taken and exits immediately.
  $script:Mutex = New-Object System.Threading.Mutex($true, 'RiahTodoTray', [ref]$created)
  if (-not $created) {
    # Already running. Double-clicking the desktop icon must still end with the
    # list on screen, so ask the running copy to come forward, then leave.
    try {
      # This copy was just started by a click, so it may hand its right to take
      # the foreground to the running copy; without this Windows only flashes it.
      # Load the kept build only: compiling here would hold up the click.
      try {
        if (Import-NativeTypes $false) { [void][RiahTodo.Native]::AllowSetForegroundWindow(-1) }
      } catch {}
      $wake = [System.Threading.EventWaitHandle]::OpenExisting('RiahTodoShow')
      [void]$wake.Set()
      $wake.Dispose()
    } catch {}
    Write-TrayLog 'exit_duplicate_instance'
    exit 0
  }
  $script:ShowSignal = New-Object System.Threading.EventWaitHandle($false,
    [System.Threading.EventResetMode]::AutoReset, 'RiahTodoShow')
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

# --- native helpers and the taskbar identity ---
# One kept build (see Import-NativeTypes). The app id has to be set before any
# window exists, so the taskbar button shows the To-Do icon, not PowerShell's.
$script:AppId = 'RiahStudio.RiahToDo'
$script:HasNative = [bool](Import-NativeTypes)
if (-not $script:ShotPath -and ('RiahTodo.AppIdentity' -as [type])) {
  try { [void][RiahTodo.AppIdentity]::SetProcess($script:AppId) } catch { Write-TrayLog ('appid_process_fail ' + $_.Exception.Message) }
}

# --- native bits: DPI, true icon rect, and putting the window where we asked ---
function Ensure-NativeType {
  $script:HasNative = [bool](Import-NativeTypes)
  return $script:HasNative
}

try {
  [System.Windows.Forms.Application]::SetUnhandledExceptionMode(
    [System.Windows.Forms.UnhandledExceptionMode]::CatchException)
  [System.Windows.Forms.Application]::add_ThreadException({
    param($sender, $e)
    try {
      $script:PaintError = $e.Exception.Message
      Write-TrayLog ('thread_exception: ' + $e.Exception.Message)
    } catch {}
  })
} catch {}

Write-TrayLog 'starting'
Ensure-NativeType | Out-Null
# Per-Monitor V2 (-4) keeps the note sharp at 150% on Win11. Usage's older
# SetProcessDPIAware-only call is what made that tray look soft and wrongly sized.
if ($script:HasNative) {
  try { $script:DpiAware = [RiahTodo.Native]::SetProcessDpiAwarenessContext([IntPtr](-4)) } catch {}
}
if (-not $script:DpiAware -and $script:HasNative) {
  try { $script:DpiAware = [RiahTodo.Native]::SetProcessDPIAware() } catch {}
}
[System.Windows.Forms.Application]::EnableVisualStyles()

# --- the list on disk (same file Riah Code and the board use) ---
# Backstops against a runaway paste, not a rule about how many things a person
# may have on today -- a small daily cap was rejected outright. Matches
# lib/store.mjs.
$script:MaxItems = 100
$script:MaxSubtasks = 100
# 0 is a top-level task, so six levels. Matches MAX_DEPTH in lib/store.mjs.
$script:MaxDepth = 5
$script:MaxLabel = 120
$script:Port = 8779
if ($env:RIAH_TODO_PORT) { try { $script:Port = [int]$env:RIAH_TODO_PORT } catch {} }
$script:BaseUrl = 'http://127.0.0.1:{0}' -f $script:Port

function Get-StorePath {
  if ($env:RIAH_TODO_FILE) { return $env:RIAH_TODO_FILE }
  $dir = $env:RIAH_TODO_DIR
  if (-not $dir) { $dir = Join-Path $env:APPDATA 'Riah To-Do' }
  return (Join-Path $dir 'today.json')
}
$script:StorePath = Get-StorePath
$script:FiledPath = Join-Path (Split-Path -Parent $script:StorePath) 'today-filed.json'
$script:SettingsPath = Join-Path (Split-Path -Parent $script:StorePath) 'settings.json'
# Defaults match what the note did before settings existed, so a machine with no
# settings file behaves exactly as it used to.
$script:FileAfterMinutes = 120
$script:VaultPath = ''
$script:VaultSubfolder = ''
$script:SettingsStamp = $null
$script:PosPath   = Join-Path $script:Root 'scratch\note-geometry.json'
# His day ends at 5 am, not midnight: he works late and is never up past five
# (owner, 2026-12-08). Until then it is still "today", and at five Tomorrow
# becomes Today. Mirrors DAY_ENDS_AT_HOUR in lib/store.mjs.
$script:DayEndsAtHour = 5
if ($env:RIAH_TODO_DAY_ENDS_AT) { try { $script:DayEndsAtHour = [int]$env:RIAH_TODO_DAY_ENDS_AT } catch {} }
function Get-ListDay {
  return (Get-Date).AddHours(-1 * $script:DayEndsAtHour).ToString('yyyy-MM-dd')
}
# Ticks of every-day (pinned) tasks taken back when the day turned over, to be
# filed by Sync-List; and the day they belonged to.
$script:RolledTicks = @()
$script:RolledDay = $null
$script:PinnedReset = 0
$script:List      = @{ date = (Get-ListDay); items = @() }
$script:LastStamp = $null
$script:LongAgo   = (Get-Date).AddDays(-1)

function New-Id { return [guid]::NewGuid().ToString() }

# --- cross-process lock (same protocol as lib/store.mjs) ---
# An atomic rename stops a torn READ. It does nothing about two writers who both
# read "3 items", both add one, and both write "4" -- one task is simply gone.
# Every read-modify-write here takes this lock, and so does the Node side. Keep
# the two in step: same lock file, same stale window.
$script:LockStaleMs = 10000
$script:LockHandle = $null

# Fifteen seconds, matching lib/store.mjs. The lock is held for milliseconds, so
# nobody ever waits; this only stretches genuine contention, and a dead owner is
# reclaimed at once via its PID.
function Enter-StoreLock([int]$timeoutMs = 15000) {
  $lock = $script:StorePath + '.lock'
  $started = Get-Date
  $script:LockHandle = $null
  while ($true) {
    try {
      $script:LockHandle = [System.IO.File]::Open($lock, 'CreateNew', 'Write', 'None')
      # Stamp the owner, in the same shape lib/store.mjs writes and reads. Age
      # alone is not evidence of abandonment -- a busy holder can outlive any
      # window you pick, and stealing its lock puts two writers on one file.
      try {
        $stamp = '{"pid":' + $PID + ',"at":' + [int64]([DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()) + '}'
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($stamp)
        $script:LockHandle.Write($bytes, 0, $bytes.Length)
        $script:LockHandle.Flush()
      } catch {}
      return $true
    } catch {
      # Only reclaim a lock whose owner is genuinely gone.
      try {
        $held = [System.IO.File]::ReadAllText($lock) | ConvertFrom-Json
        $alive = $false
        if ($held.pid) { $alive = [bool](Get-Process -Id ([int]$held.pid) -ErrorAction SilentlyContinue) }
        if (-not $alive) {
          Remove-Item -LiteralPath $lock -Force -ErrorAction SilentlyContinue
          continue
        }
      } catch {
        # Unstamped or mid-write: fall back to age, generously.
        try {
          $age = ((Get-Date).ToUniversalTime() - (Get-Item -LiteralPath $lock -Force).LastWriteTimeUtc).TotalMilliseconds
          if ($age -gt $script:LockStaleMs) {
            Remove-Item -LiteralPath $lock -Force -ErrorAction SilentlyContinue
            continue
          }
        } catch {}
      }
      if (((Get-Date) - $started).TotalMilliseconds -gt $timeoutMs) {
        # Writing unlocked here would cancel the guarantee at the exact moment it
        # matters. Refuse instead: nothing written, nothing lost, and the caller
        # aborts rather than racing the other writer.
        Write-TrayLog 'lock_timeout: refusing to write'
        $script:LockHandle = $null
        return $false
      }
      Start-Sleep -Milliseconds 15
    }
  }
}

function Exit-StoreLock {
  # ONLY remove the lock file if this process is the one holding it. Deleting it
  # unconditionally after a failed acquire would free somebody else's live lock
  # and hand two writers the same list.
  if (-not $script:LockHandle) { return }
  try { $script:LockHandle.Dispose() } catch {}
  $script:LockHandle = $null
  try { Remove-Item -LiteralPath ($script:StorePath + '.lock') -Force -ErrorAction SilentlyContinue } catch {}
}

# Claude's Windows app (like any MSIX app) can keep a private copy of AppData
# for the programs it starts. Once a "Riah To-Do" folder exists in that private
# copy, a note started from a Claude session reads and saves the private list,
# while a note started from the desktop reads the real one: two lists that never
# meet. Seen 2026-12-08: the desktop note showed the owner's list from August
# because every save since then had gone into Claude's copy. At start, set any
# such private folder aside and take its list into the real folder when it is
# the newer one, so every launch sees one file again. Once the private folder is
# gone, saves from inside Claude land in the real folder (checked 2026-12-08).
function Merge-BubbleCopies {
  if ($env:RIAH_TODO_FILE -or $env:RIAH_TODO_DIR -or $script:ShotPath) { return }
  $found = @()
  try {
    $found = @(Get-ChildItem -Path (Join-Path $env:LOCALAPPDATA 'Packages\*\LocalCache\Roaming\Riah To-Do') -Directory -Force -ErrorAction SilentlyContinue)
  } catch {}
  $realDir = Split-Path -Parent $script:StorePath
  foreach ($dir in $found) {
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $asideName = $dir.Name + '.set-aside-' + $stamp
    $aside = Join-Path (Split-Path -Parent $dir.FullName) $asideName
    try { Rename-Item -LiteralPath $dir.FullName -NewName $asideName -ErrorAction Stop }
    catch { Write-TrayLog ('bubble_copy_stuck ' + $dir.FullName + ' ' + $_.Exception.Message); continue }
    Write-TrayLog ('bubble_copy_found ' + $dir.FullName)
    if (-not (Test-Path -LiteralPath $realDir)) { New-Item -ItemType Directory -Path $realDir -Force | Out-Null }
    foreach ($name in @('today.json', 'settings.json')) {
      $from = Join-Path $aside $name
      $to = Join-Path $realDir $name
      if (-not (Test-Path -LiteralPath $from)) { continue }
      $fromAt = (Get-Item -LiteralPath $from -Force).LastWriteTimeUtc
      $toAt = $null
      if (Test-Path -LiteralPath $to) { $toAt = (Get-Item -LiteralPath $to -Force).LastWriteTimeUtc }
      if ($null -ne $toAt -and $toAt -ge $fromAt) { continue }
      if ($name -eq 'today.json') {
        # Only a list that parses replaces anything, and the old one is kept.
        try {
          $j = [System.IO.File]::ReadAllText($from) | ConvertFrom-Json
          if ($null -eq $j -or $null -eq $j.items) { continue }
        } catch { continue }
        if (-not (Enter-StoreLock)) { continue }
        try {
          if ($null -ne $toAt) {
            [System.IO.File]::Copy($to, (Join-Path $realDir ('today.before-bubble-' + $stamp + '.json')), $true)
          }
          $tmp = $to + '.tmp'
          [System.IO.File]::Copy($from, $tmp, $true)
          if ($null -ne $toAt) { [System.IO.File]::Replace($tmp, $to, [NullString]::Value) }
          else { [System.IO.File]::Move($tmp, $to) }
          (Get-Item -LiteralPath $to -Force).LastWriteTimeUtc = [DateTime]::UtcNow
        } catch {
          Write-TrayLog ('bubble_copy_fail ' + $_.Exception.Message)
          continue
        } finally { Exit-StoreLock }
      } else {
        try { [System.IO.File]::Copy($from, $to, $true) } catch { continue }
      }
      Write-TrayLog ('bubble_copy_taken ' + $name)
    }
    # Tasks finished while saves went to the private copy were filed there.
    # Add any the real archive lacks, unchanged, so nothing finished goes missing.
    try {
      $fromFiled = Join-Path $aside 'today-filed.json'
      if (Test-Path -LiteralPath $fromFiled) {
        $theirsRaw = [System.IO.File]::ReadAllText($fromFiled)
        $theirs = @()
        if ($theirsRaw -and $theirsRaw.Trim()) { $theirs = @(($theirsRaw | ConvertFrom-Json -ErrorAction Stop)) }
        $ours = @()
        if (Test-Path -LiteralPath $script:FiledPath) {
          $oursRaw = [System.IO.File]::ReadAllText($script:FiledPath)
          if ($oursRaw -and $oursRaw.Trim()) { $ours = @(($oursRaw | ConvertFrom-Json -ErrorAction Stop)) }
        }
        $seen = @{}
        $out = New-Object System.Collections.ArrayList
        foreach ($e in $ours) { if ($null -eq $e) { continue }; [void]$out.Add($e); $seen[([string]$e.id + '@' + [string]$e.completedAt)] = $true }
        $added = 0
        foreach ($e in $theirs) {
          if ($null -eq $e) { continue }
          $k = [string]$e.id + '@' + [string]$e.completedAt
          if ($seen.ContainsKey($k)) { continue }
          $seen[$k] = $true; [void]$out.Add($e); $added++
        }
        if ($added -gt 0) {
          $json = ConvertTo-Json -InputObject @($out.ToArray()) -Depth 5
          $tmp = $script:FiledPath + '.' + $PID + '.tmp'
          [System.IO.File]::WriteAllText($tmp, $json, (New-Object System.Text.UTF8Encoding($false)))
          if (Test-Path -LiteralPath $script:FiledPath) { [System.IO.File]::Replace($tmp, $script:FiledPath, [NullString]::Value) }
          else { [System.IO.File]::Move($tmp, $script:FiledPath) }
          Write-TrayLog ('bubble_filed_taken +' + $added)
        }
      }
    } catch { Write-TrayLog ('bubble_filed_fail ' + $_.Exception.Message) }
  }
}

function Read-Store {
  # A missing, empty, or half-written file is an empty list -- never a crash and
  # never a dialog. The next good write repairs it.
  $today = Get-ListDay
  $script:RolledTicks = @()
  $script:RolledDay = $null
  $items = New-Object System.Collections.ArrayList
  # Once the day turns over, what was planned for tomorrow IS today. Mirrors
  # normalize() in lib/store.mjs; the stamp is the date the file was last written.
  $rollTomorrow = $false
  # "Not there yet" and "there but unreadable" are different. A first run may
  # start empty; a torn file must never be shown as an empty list and then
  # written over. Mirrors ListUnreadableError in lib/store.mjs.
  $script:ListUnreadable = $false
  try {
    if (Test-Path -LiteralPath $script:StorePath) {
      $raw = [System.IO.File]::ReadAllText($script:StorePath)
      # An emptied file (a cut-off save, a sync tool) is not "no tasks". If the
      # last good copy has tasks, show those; the next save puts them back.
      if (-not ($raw -and $raw.Trim())) {
        try {
          $prevPath = $script:StorePath + '.prev'
          if (Test-Path -LiteralPath $prevPath) {
            $prevRaw = [System.IO.File]::ReadAllText($prevPath)
            $pj = $prevRaw | ConvertFrom-Json
            if ($null -ne $pj -and @($pj.items).Count -gt 0) {
              $raw = $prevRaw
              Write-TrayLog ('read_empty_used_prev items=' + @($pj.items).Count)
            }
          }
        } catch {}
      }
      if ($raw -and $raw.Trim()) {
        $j = $null
        try {
          $j = $raw | ConvertFrom-Json
        } catch {
          $script:ListUnreadable = $true
          Write-TrayLog ('read_corrupt: ' + $_.Exception.Message)
          return @{ date = $today; items = @() }
        }
        if ($null -eq $j -or $null -eq $j.items) {
          $script:ListUnreadable = $true
          Write-TrayLog 'read_corrupt: not a Riah To-Do list'
          return @{ date = $today; items = @() }
        }
        try { if ($j.date -and [string]$j.date -lt $today) { $rollTomorrow = $true; $script:RolledDay = [string]$j.date } } catch {}
        $rolled = New-Object System.Collections.ArrayList
        foreach ($it in @($j.items)) {
          if ($null -eq $it) { continue }
          $label = ''
          try { $label = ([string]$it.label).Trim() } catch {}
          if (-not $label) { continue }
          if ($label.Length -gt $script:MaxLabel) { $label = $label.Substring(0, $script:MaxLabel) }
          $id = ''
          try { $id = [string]$it.id } catch {}
          if (-not $id) { $id = New-Id }
          $done = $false
          try { $done = [bool]$it.completed } catch {}
          $at = $null
          try { if ($it.completedAt) { $at = [string]$it.completedAt } } catch {}
          $parent = $null
          try { if ($it.parentId) { $parent = [string]$it.parentId } } catch {}
          # Read the section back too. Leaving it out here meant a task parked
          # for later silently became "today" on the very next read.
          $sec = 'today'
          try { if ($it.section -and @('today','tomorrow','future') -contains [string]$it.section) { $sec = [string]$it.section } } catch {}
          if ($rollTomorrow -and $sec -eq 'tomorrow') { $sec = 'today' }
          $slept = $false
          try { $slept = [bool]$it.slept } catch {}
          $sleptAt = $null
          try { if ($it.sleptAt) { $sleptAt = [string]$it.sleptAt } } catch {}
          $pinned = $false
          try { $pinned = [bool]$it.pinned } catch {}
          # A new day: an every-day (pinned) task starts it unticked. Its tick is
          # kept for the archive and Obsidian, filed by Sync-List.
          if ($rollTomorrow -and $pinned -and -not $parent -and $done) {
            [void]$rolled.Add(@{ id = $id; label = $label; completed = $true; completedAt = $at; parentId = $null })
            $done = $false
            $at = $null
          }
          [void]$items.Add(@{ id = $id; label = $label; completed = $done; completedAt = $at; parentId = $parent; section = $sec; slept = $slept; sleptAt = $sleptAt; pinned = $pinned })
        }
        $script:RolledTicks = @($rolled.ToArray())
        # A read that returns FEWER tasks than the file holds is the dangerous
        # one: the note shows a short list, the next tick writes it back, and the
        # rest are gone for real. The empty-write guard never saw this because
        # three of twelve is not empty. Treat any shortfall as unreadable, which
        # blocks every write until a clean read replaces it.
        # (Seen live: twelve tasks on disk, three on the note.)
        $rawCount = @($j.items).Count
        if ($items.Count -lt $rawCount) {
          $script:ListUnreadable = $true
          Write-TrayLog ('read_partial: parsed ' + $items.Count + ' of ' + $rawCount +
            ' tasks - writes blocked until a clean read')
        }
      }
    }
  } catch {
    Write-TrayLog ('read_fail ' + $_.Exception.Message)
  }
  $threaded = @(Invoke-Thread @($items.ToArray()))
  if ($threaded.Count -lt $items.Count) {
    $script:ListUnreadable = $true
    Write-TrayLog ('thread_lost: ' + $items.Count + ' tasks in, ' + $threaded.Count +
      ' out - writes blocked until a clean read')
  }
  # A file that plainly contains work but parsed to nothing is the shape of the
  # 2026-07-29 00:21 incident: three open priorities on disk, "items=0" in the
  # log, no exception. Never accept that quietly -- say so, and try once more.
  if ($threaded.Count -eq 0 -and $raw -and $raw -match '"label"') {
    Write-TrayLog 'read_suspect: file contains labels but nothing parsed - retrying'
    Start-Sleep -Milliseconds 150
    try {
      $retry = [System.IO.File]::ReadAllText($script:StorePath)
      $again = New-Object System.Collections.ArrayList
      foreach ($it in @(($retry | ConvertFrom-Json).items)) {
        if ($null -eq $it) { continue }
        $label = ''
        try { $label = ([string]$it.label).Trim() } catch {}
        if (-not $label) { continue }
        [void]$again.Add(@{
          id = $(if ($it.id) { [string]$it.id } else { New-Id })
          label = $label
          completed = [bool]$it.completed
          completedAt = $(if ($it.completedAt) { [string]$it.completedAt } else { $null })
          parentId = $(if ($it.parentId) { [string]$it.parentId } else { $null })
          section = $(if ($it.section -and @('today','future') -contains [string]$it.section) { [string]$it.section }
            elseif ([string]$it.section -eq 'tomorrow' -and -not $rollTomorrow) { 'tomorrow' } else { 'today' })
          slept = $(if ($it.slept) { [bool]$it.slept } else { $false })
          sleptAt = $(if ($it.sleptAt) { [string]$it.sleptAt } else { $null })
          pinned = $(if ($it.pinned) { [bool]$it.pinned } else { $false })
        })
      }
      $threaded = @(Invoke-Thread @($again.ToArray()))
      Write-TrayLog ('read_retry recovered=' + $threaded.Count)
    } catch {
      Write-TrayLog ('read_retry_fail ' + $_.Exception.Message)
    }
  }
  # Yesterday's unfinished work is still today's work: carry it and restamp.
  return @{ date = $today; items = $threaded }
}

function Invoke-Thread($items) {
  # Mirror of lib/store.mjs: a depth-first walk, so each item sits directly under
  # its parent with its whole thread beneath it and carries a derived depth.
  # Orphans and loops are promoted rather than dropped; the cap counts TASKS,
  # not rows.
  #
  # It builds fresh rows rather than editing what it was handed, so it works on
  # anything list-shaped -- including the PSCustomObjects ConvertFrom-Json hands
  # back, which reject a property that was not in the JSON.
  $rows = New-Object System.Collections.ArrayList
  foreach ($i in @($items)) {
    if ($null -eq $i) { continue }
    $parent = $null
    try { if ($i.parentId) { $parent = [string]$i.parentId } } catch {}
    [void]$rows.Add(@{
      id = [string]$i.id
      label = [string]$i.label
      completed = [bool]$i.completed
      completedAt = $i.completedAt
      parentId = $parent
      section = $(if ($i.section -and @('today','tomorrow','future') -contains [string]$i.section) { [string]$i.section } else { 'today' })
      slept = [bool]$i.slept
      sleptAt = $i.sleptAt
      pinned = [bool]$i.pinned
      depth = 0
    })
  }
  $byId = @{}
  foreach ($i in $rows) { $byId[[string]$i.id] = $i }
  $roots = New-Object System.Collections.ArrayList
  $kids = @{}
  foreach ($i in $rows) {
    # Following parentId upward must terminate; a loop is cut at the top.
    $loop = $false
    $seen = @{}
    $seen[[string]$i.id] = $true
    $cursor = $null
    if ($i.parentId) { $cursor = $byId[[string]$i.parentId] }
    while ($null -ne $cursor) {
      if ($seen.ContainsKey([string]$cursor.id)) { $loop = $true; break }
      $seen[[string]$cursor.id] = $true
      if ($cursor.parentId) { $cursor = $byId[[string]$cursor.parentId] } else { $cursor = $null }
    }
    $p = $null
    if ($i.parentId) { $p = $byId[[string]$i.parentId] }
    if ($null -eq $p -or $p.id -eq $i.id -or $loop) {
      $i.parentId = $null
      [void]$roots.Add($i)
      continue
    }
    $key = [string]$p.id
    if (-not $kids.ContainsKey($key)) { $kids[$key] = New-Object System.Collections.ArrayList }
    [void]$kids[$key].Add($i)
  }

  $out = New-Object System.Collections.ArrayList
  # An explicit stack rather than recursion: PowerShell functions cannot see
  # their own name reliably inside a scriptblock, and this keeps it obvious.
  # Today first, then tomorrow, then later; order within a group is kept.
  # Pinned tasks lead their group. Mirrors threadItems() in lib/store.mjs.
  $ordered = New-Object System.Collections.ArrayList
  # A pinned task is an every-day task: it lives on Today, and Tomorrow shows it
  # too (see Measure-Rows). Mirrors threadItems() in lib/store.mjs.
  foreach ($r in $roots) { if ($r.pinned -and [string]$r.section -eq 'tomorrow') { $r.section = 'today' } }
  foreach ($sec in @('today','tomorrow','future')) {
    foreach ($r in $roots) { if ([string]$r.section -eq $sec -and $r.pinned) { [void]$ordered.Add($r) } }
    foreach ($r in $roots) { if ([string]$r.section -eq $sec -and -not $r.pinned) { [void]$ordered.Add($r) } }
  }
  $n = 0
  foreach ($r in $ordered) {
    if ($n -ge $script:MaxItems) { break }
    $n++
    $stack = New-Object System.Collections.Stack
    $stack.Push(@{ item = $r; depth = 0 })
    while ($stack.Count -gt 0) {
      $frame = $stack.Pop()
      $node = $frame.item
      $node.depth = $frame.depth
      # A thread belongs to one section -- the task's. Sleeping is the same:
      # the whole thread is asleep, or none of it is.
      $node.section = [string]$r.section
      $node.slept = [bool]$r.slept
      [void]$out.Add($node)
      $key = [string]$node.id
      if (-not $kids.ContainsKey($key)) { continue }
      $childDepth = $frame.depth + 1
      $flatten = ($frame.depth -ge $script:MaxDepth)
      if ($flatten) { $childDepth = $frame.depth }
      # Pushed in reverse so they come off the stack in their written order.
      $list = @($kids[$key])
      if (-not $flatten -and $list.Count -gt $script:MaxSubtasks) {
        $list = $list[0..($script:MaxSubtasks - 1)]
      }
      for ($k = $list.Count - 1; $k -ge 0; $k--) {
        if ($flatten) { $list[$k].parentId = $node.parentId }
        $stack.Push(@{ item = $list[$k]; depth = $childDepth })
      }
    }
  }
  # NOT ", @(...)": every caller wraps this in @(), and the unary comma would
  # hand them a single element that happens to be the whole list.
  return $out.ToArray()
}

function Get-Descendants([string]$id) {
  # Everything beneath an item, however deep.
  $out = New-Object System.Collections.ArrayList
  $stack = New-Object System.Collections.Stack
  $stack.Push($id)
  while ($stack.Count -gt 0) {
    $current = $stack.Pop()
    foreach ($i in @($script:List.items)) {
      if ($i.parentId -eq $current) {
        [void]$out.Add($i)
        $stack.Push($i.id)
      }
    }
  }
  return $out.ToArray()
}

function Get-Ancestors($item) {
  $out = New-Object System.Collections.ArrayList
  $byId = @{}
  foreach ($i in @($script:List.items)) { $byId[[string]$i.id] = $i }
  $cursor = $null
  if ($item.parentId) { $cursor = $byId[[string]$item.parentId] }
  while ($null -ne $cursor -and -not ($out -contains $cursor)) {
    [void]$out.Add($cursor)
    if ($cursor.parentId) { $cursor = $byId[[string]$cursor.parentId] } else { $cursor = $null }
  }
  return $out.ToArray()
}

function Get-Children([string]$id) {
  $out = New-Object System.Collections.ArrayList
  foreach ($i in @($script:List.items)) { if ($i.parentId -eq $id) { [void]$out.Add($i) } }
  return $out.ToArray()
}

function Get-TopLevel {
  $out = New-Object System.Collections.ArrayList
  foreach ($i in @($script:List.items)) { if (-not $i.parentId) { [void]$out.Add($i) } }
  return $out.ToArray()
}

function Write-Store($list) {
  $ok = Write-StoreFile $list
  if (-not $ok) {
    # A change that did not reach the file must not look saved. Say so, and
    # re-read on the next tick so the note shows what the file really holds.
    Set-Flash "Couldn't save that. Try again."
    $script:LastStamp = $null
  }
  return $ok
}

function Write-StoreFile($list) {
  try {
    # A list we could not read is a list we must not replace.
    if ($script:ListUnreadable) {
      Write-TrayLog 'write_blocked: the list file is unreadable - leaving it untouched'
      return $false
    }
    # THE GUARD. Losing a day's priorities is the one unacceptable failure here,
    # and the only way it can happen is a bad read turning into a good write. So:
    # never let an empty in-memory list flatten a file that still has work in it.
    # Deliberate emptying (removing the last item, clearing finished) sets
    # $script:AllowEmptyWrite for exactly one write.
    if (@($list.items).Count -eq 0 -and -not $script:AllowEmptyWrite) {
      if (Test-Path -LiteralPath $script:StorePath) {
        $onDisk = ''
        try { $onDisk = [System.IO.File]::ReadAllText($script:StorePath) } catch {}
        if ($onDisk -and $onDisk -match '"label"') {
          Write-TrayLog 'write_blocked: refusing to overwrite a non-empty list with an empty one'
          return $false
        }
      }
    }
    $script:AllowEmptyWrite = $false
    $dir = Split-Path -Parent $script:StorePath
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $rows = @()
    foreach ($i in @($list.items)) {
      $rows += [ordered]@{
        id = [string]$i.id
        label = [string]$i.label
        completed = [bool]$i.completed
        completedAt = $i.completedAt
        parentId = $i.parentId
        section = $i.section
        slept = [bool]$i.slept
        sleptAt = $i.sleptAt
        pinned = [bool]$i.pinned
      }
    }
    $obj = [ordered]@{ date = [string]$list.date; items = @($rows) }
    $json = ($obj | ConvertTo-Json -Depth 5)
    # Rolling backup of the last good list - so a flat rewrite after reboot
    # (or any other bad write) can be undone without digging through Temp.
    # An empty file is never a backup: copying it would wipe the good one.
    if ((Test-Path -LiteralPath $script:StorePath) -and (Get-Item -LiteralPath $script:StorePath -Force).Length -gt 2) {
      try {
        [System.IO.File]::Copy($script:StorePath, ($script:StorePath + '.prev'), $true)
      } catch {
        Write-TrayLog ('backup_prev_fail ' + $_.Exception.Message)
      }
    }
    $tmp = $script:StorePath + '.' + $PID + '.tmp'
    $enc = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($tmp, $json, $enc)
    # Replace is the atomic step -- a reader sees the whole old file or the whole
    # new one, never a torn list. The backup argument MUST be [NullString]::Value:
    # a plain $null arrives as "" and Replace rejects it as an illegal path.
    if (Test-Path -LiteralPath $script:StorePath) {
      try {
        [System.IO.File]::Replace($tmp, $script:StorePath, [NullString]::Value)
      } catch {
        # Some volumes refuse Replace. A delete-then-move is a hair less atomic
        # but still leaves a whole file, and readers treat a missing one as empty.
        Write-TrayLog ('replace_fell_back ' + $_.Exception.Message)
        Remove-Item -LiteralPath $script:StorePath -Force
        [System.IO.File]::Move($tmp, $script:StorePath)
      }
    } else {
      [System.IO.File]::Move($tmp, $script:StorePath)
    }
    $script:LastStamp = (Get-Item -LiteralPath $script:StorePath).LastWriteTimeUtc
    return $true
  } catch {
    Write-TrayLog ('write_fail ' + $_.Exception.Message)
    return $false
  }
}

function Read-Settings {
  # Missing or unreadable settings mean the defaults, never a stall.
  try {
    if (-not (Test-Path -LiteralPath $script:SettingsPath)) { return }
    # This runs on every poll; parse only when the file actually changed.
    $stamp = [System.IO.File]::GetLastWriteTimeUtc($script:SettingsPath).Ticks
    if ($stamp -eq $script:SettingsStamp) { return }
    $script:SettingsStamp = $stamp
    $raw = [System.IO.File]::ReadAllText($script:SettingsPath)
    if (-not $raw -or -not $raw.Trim()) { return }
    $j = $raw | ConvertFrom-Json
    if ($null -eq $j) { return }
    if ($null -eq $j.fileAfterMinutes -or "$($j.fileAfterMinutes)" -eq 'never') {
      $script:FileAfterMinutes = $null
    } else {
      try { $script:FileAfterMinutes = [Math]::Max(0, [int]$j.fileAfterMinutes) } catch {}
    }
    if ($null -ne $j.vaultPath) { $script:VaultPath = ([string]$j.vaultPath).Trim() }
    if ($null -ne $j.vaultSubfolder) { $script:VaultSubfolder = ([string]$j.vaultSubfolder).Trim() }
  } catch {
    Write-TrayLog ('settings_read_fail ' + $_.Exception.Message)
  }
}

function Add-VaultTrail($removed, [string]$day = '') {
  # One markdown file per day in the configured vault, appended to, so a second
  # brain ends up holding what actually got done. Off unless a path is set.
  # The day is his day (it ends at 5 am), or the one given.
  if (-not $script:VaultPath) { return }
  if (-not $removed -or @($removed).Count -eq 0) { return }
  try {
    $folder = $script:VaultPath
    if ($script:VaultSubfolder) { $folder = Join-Path $folder $script:VaultSubfolder }
    if (-not (Test-Path -LiteralPath $folder)) { New-Item -ItemType Directory -Path $folder -Force | Out-Null }
    if (-not $day) { $day = Get-ListDay }
    $file = Join-Path $folder ($day + '.md')
    if (-not (Test-Path -LiteralPath $file)) {
      [System.IO.File]::WriteAllText($file, ("# Done - " + $day + "`r`n`r`n"), (New-Object System.Text.UTF8Encoding($false)))
    }
    $ids = @{}
    foreach ($r in @($removed)) { $ids[[string]$r.id] = $r }
    $lines = ''
    foreach ($r in @($removed)) {
      $stamp = ''
      if ($r.completedAt) {
        try { $stamp = ([datetime]$r.completedAt).ToLocalTime().ToString('HH:mm') + ' ' } catch {}
      }
      # Indent by real depth among what is being filed, like appendVaultTrail.
      $indent = ''
      $up = $r
      $guard = 0
      while ($up.parentId -and $ids.ContainsKey([string]$up.parentId) -and $guard -lt 20) {
        $indent += '  '
        $up = $ids[[string]$up.parentId]
        $guard++
      }
      $lines += ($indent + '- [x] ' + $stamp + [string]$r.label + "`r`n")
    }
    # Append, never rewrite: the file may be open in Obsidian right now.
    [System.IO.File]::AppendAllText($file, $lines, (New-Object System.Text.UTF8Encoding($false)))
    Write-TrayLog ('vault_trail ' + $file + ' +' + @($removed).Count)
  } catch {
    # A vault that moved or is offline must never cost the owner a tick.
    Write-TrayLog ('vault_trail_fail ' + $_.Exception.Message)
  }
}

function Add-Filed($removed, [string]$day = '') {
  # Returns $true only once every task is in the archive (or already was), so a
  # caller takes tasks off the list only when they are safely filed.
  if (-not $removed -or @($removed).Count -eq 0) { return $true }
  try {
    $existing = @()
    if (Test-Path -LiteralPath $script:FiledPath) {
      $raw = [System.IO.File]::ReadAllText($script:FiledPath)
      # An archive that will not parse is never rewritten: that would throw
      # away every finished task in it. Refuse, and the tasks stay listed.
      if ($raw -and $raw.Trim()) { $existing = @(($raw | ConvertFrom-Json -ErrorAction Stop)) }
    }
    $stamp = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
    $out = New-Object System.Collections.ArrayList
    # Filing is idempotent on (id, completedAt), like fileCompleted() in
    # lib/store.mjs: a retry after a failed save never files the same tick twice.
    $seen = @{}
    foreach ($e in $existing) {
      if ($null -eq $e) { continue }
      [void]$out.Add($e)
      $seen[([string]$e.id + '@' + [string]$e.completedAt)] = $true
    }
    $removed = @(@($removed) | Where-Object { -not $seen.ContainsKey(([string]$_.id + '@' + [string]$_.completedAt)) })
    if ($removed.Count -eq 0) { return $true }
    foreach ($r in @($removed)) {
      [void]$out.Add([ordered]@{
        id = [string]$r.id; label = [string]$r.label
        completed = $true; completedAt = $r.completedAt
        parentId = $r.parentId; filedAt = $stamp
      })
    }
    # -InputObject, NOT the pipeline. Piping an array into ConvertTo-Json in
    # PowerShell 5.1 serialises the COLLECTION -- {"value":[...],"Count":n} --
    # and everything else here expects a plain JSON array, so the archive would
    # be silently thrown away on the next read.
    $json = ConvertTo-Json -InputObject @($out.ToArray()) -Depth 5
    $enc = New-Object System.Text.UTF8Encoding($false)
    # Whole file or nothing, like the list: a write cut off half way would
    # leave an archive that never parses again.
    $tmp = $script:FiledPath + '.' + $PID + '.tmp'
    [System.IO.File]::WriteAllText($tmp, $json, $enc)
    if (Test-Path -LiteralPath $script:FiledPath) {
      [System.IO.File]::Replace($tmp, $script:FiledPath, [NullString]::Value)
    } else {
      [System.IO.File]::Move($tmp, $script:FiledPath)
    }
    # Obsidian only after the archive has them, so a retry never writes a
    # second line for the same tick.
    Add-VaultTrail $removed $day
    return $true
  } catch {
    Write-TrayLog ('file_archive_fail ' + $_.Exception.Message)
    return $false
  }
}

function Test-OpenBelow($list, [string]$id) {
  # Is anything under this item still open, at any depth? Mirrors the
  # descendantsOf() check in sweepCompleted (lib/store.mjs).
  $stack = New-Object System.Collections.Stack
  $stack.Push($id)
  $guard = 0
  while ($stack.Count -gt 0 -and $guard -lt 5000) {
    $guard++
    $cur = [string]$stack.Pop()
    foreach ($k in @($list.items)) {
      if ([string]$k.parentId -eq $cur) {
        if (-not $k.completed) { return $true }
        $stack.Push([string]$k.id)
      }
    }
  }
  return $false
}

function Invoke-Sweep($list, [bool]$all = $false) {
  # Ticked items file themselves after the configured window, so the note shows
  # what is LEFT instead of becoming a monument to what is done. Null = never,
  # which leaves them until "Clear completed tasks" ($all) files them by hand.
  $script:PinnedReset = 0
  $script:LastCleared = 0
  $script:FileFailed = $false
  if (-not $all -and $null -eq $script:FileAfterMinutes) { return $false }
  $keep = New-Object System.Collections.ArrayList
  $gone = New-Object System.Collections.ArrayList
  $resets = New-Object System.Collections.ArrayList
  $filed = @{}
  if ($all) { $cut = [datetime]::MaxValue }
  else { $cut = (Get-Date).ToUniversalTime().AddMinutes(-1 * $script:FileAfterMinutes) }
  foreach ($i in @($list.items)) {
    # Anything under something already filed goes with it, at any depth. The
    # list is in depth-first order, so a parent is always decided first.
    if ($i.parentId -and $filed.ContainsKey([string]$i.parentId)) {
      [void]$gone.Add($i)
      $filed[[string]$i.id] = $true
      continue
    }
    if (-not $i.completed) { [void]$keep.Add($i); continue }
    # A pinned task never leaves the list. Clearing by hand files a record of
    # its tick and unticks it, ready for next time; the timed filing leaves it
    # alone (owner, 2026-12-08). Its finished steps clear like any others.
    if ($i.pinned) {
      if ($all) {
        [void]$gone.Add(@{ id = [string]$i.id; label = [string]$i.label; completed = $true;
          completedAt = $i.completedAt; parentId = $null })
        # Unticked only once the tick is filed (below).
        [void]$resets.Add($i)
      }
      [void]$keep.Add($i); continue
    }
    $when = $null
    if ($i.completedAt) { try { $when = ([datetime]$i.completedAt).ToUniversalTime() } catch {} }
    # No stamp means it predates the stamp, so it is already past the window.
    if ($null -eq $when -or $when -le $cut) {
      # Never file a task out from under work that is still open, however deep.
      if (Test-OpenBelow $list ([string]$i.id)) { [void]$keep.Add($i); continue }
      [void]$gone.Add($i)
      $filed[[string]$i.id] = $true
    } else {
      [void]$keep.Add($i)
    }
  }
  if ($gone.Count -eq 0) { return $false }
  # File first. If the archive cannot take them, nothing leaves the list:
  # a task must always be in one file or the other.
  if (-not (Add-Filed @($gone.ToArray()))) {
    $script:FileFailed = $true
    Set-Flash "Couldn't file finished tasks. Nothing was removed."
    return $false
  }
  foreach ($p in $resets) {
    $p.completed = $false
    $p.completedAt = $null
    $script:PinnedReset++
  }
  # Filing everything is a real, deliberate empty list -- the work is archived,
  # not lost.
  if ($keep.Count -eq 0) { $script:AllowEmptyWrite = $true }
  $list.items = @($keep.ToArray())
  # Tasks that actually left the list; an unticked pinned task stayed.
  $script:LastCleared = $gone.Count - $script:PinnedReset
  return $true
}

function Read-Filed {
  # Everything already cleared off the list, newest first, for the Finished view.
  try {
    if (-not (Test-Path -LiteralPath $script:FiledPath)) { return @() }
    $raw = [System.IO.File]::ReadAllText($script:FiledPath)
    if (-not $raw -or -not $raw.Trim()) { return @() }
    $all = @(($raw | ConvertFrom-Json) | Where-Object { $null -ne $_ -and $_.label })
    # Newest clear first, but each clear keeps its own order, so a step still
    # sits under the task it belonged to.
    $batches = New-Object System.Collections.ArrayList
    $current = $null; $stamp = $null
    foreach ($e in $all) {
      if ($null -eq $current -or [string]$e.filedAt -ne $stamp) {
        $current = New-Object System.Collections.ArrayList
        [void]$batches.Add($current)
        $stamp = [string]$e.filedAt
      }
      [void]$current.Add($e)
    }
    $out = New-Object System.Collections.ArrayList
    for ($k = $batches.Count - 1; $k -ge 0 -and $out.Count -lt 300; $k--) {
      foreach ($e in $batches[$k]) { [void]$out.Add($e) }
    }
    return $out.ToArray()
  } catch {
    Write-TrayLog ('filed_read_fail ' + $_.Exception.Message)
    return @()
  }
}

function Sync-List([bool]$force = $false) {
  # Settings are cheap to re-read and can be changed on the board while the note
  # is open, so pick them up on every pass.
  Read-Settings
  # Cheap: only re-read when the file actually changed under us.
  try {
    $stamp = $null
    if (Test-Path -LiteralPath $script:StorePath) {
      $stamp = (Get-Item -LiteralPath $script:StorePath).LastWriteTimeUtc
    }
    if (-not $force -and $null -ne $stamp -and $null -ne $script:LastStamp -and $stamp -eq $script:LastStamp) {
      return $false
    }
    $script:LastStamp = $stamp
  } catch {}
  # A read can turn into a write (the 5 am roll, timed filing). Hold the lock
  # through read and write, so that write never saves over a change the board
  # or an AI tool made a moment earlier. Inside a locked action it is ours already.
  $mine = $false
  if (-not $script:LockHandle) { $mine = [bool](Enter-StoreLock 2000) }
  try {
    $list = Read-Store
    $changed = $false
    # The day turned over: file yesterday's ticks of every-day tasks under
    # yesterday, then save them unticked.
    if (@($script:RolledTicks).Count -gt 0 -and -not $script:ListUnreadable) {
      if (-not (Add-Filed @($script:RolledTicks) $script:RolledDay)) { Write-TrayLog 'day_roll_file_fail' }
      Write-TrayLog ('day_rolled pinned_unticked=' + @($script:RolledTicks).Count)
      $script:RolledTicks = @()
      $changed = $true
    }
    if (Invoke-Sweep $list) { $changed = $true }
    if ($changed) {
      if ($script:LockHandle) { [void](Write-Store $list) }
      else {
        # Someone else holds the list right now: show it, save on a later pass.
        Write-TrayLog 'sync_write_deferred: list busy'
        $script:LastStamp = $null
      }
    }
    $script:List = $list
  } finally {
    if ($mine) { Exit-StoreLock }
  }
  return $true
}

# Duplicate labels are ALLOWED. The same job under two different tasks is two
# different jobs -- "post on socials" under two launches at once is legitimate,
# and refusing it was obnoxious.

function Set-Flash([string]$msg) {
  $script:Flash = $msg
  $script:FlashUntil = (Get-Date).AddSeconds(4)
}

function Add-PriorityUnlocked([string]$label, [string]$parentId = $null) {
  $value = ([string]$label).Trim()
  if (-not $value) { return }
  if ($value.Length -gt $script:MaxLabel) { $value = $value.Substring(0, $script:MaxLabel) }
  [void](Sync-List $true)
  if ($parentId) {
    $parent = $null
    foreach ($i in @($script:List.items)) { if ($i.id -eq $parentId) { $parent = $i; break } }
    if ($null -eq $parent) {
      # The task this step was for is gone (cleared, removed, or changed on the
      # board). Never drop what was typed: it goes on the list as its own task.
      $parentId = $null
      $script:SubtaskParentId = $null
      Set-Flash 'That task is gone, so this went on the list.'
    }
  }
  if ($parentId) {
    $parentDepth = 0
    if ($null -ne $parent.depth) { $parentDepth = [int]$parent.depth }
    if ($parentDepth -ge $script:MaxDepth) {
      Set-Flash ('That thread is as deep as it goes (' + ($script:MaxDepth + 1) + ' levels).')
      Refresh-Note
      return
    }
    if (@(Get-Children $parentId).Count -ge $script:MaxSubtasks) {
      Set-Flash ('That task is full at ' + $script:MaxSubtasks + ' subtasks.')
      Refresh-Note
      return
    }
  } elseif (@(Get-TopLevel).Count -ge $script:MaxItems) {
    Set-Flash ('Today is full at ' + $script:MaxItems + '.')
    Refresh-Note
    return
  }
  $items = New-Object System.Collections.ArrayList
  foreach ($i in @($script:List.items)) { [void]$items.Add($i) }
  $newSec = if ($parentId) { 'today' } else { [string]$script:Day }
  if (@('today', 'tomorrow', 'future') -notcontains $newSec) { $newSec = 'today' }
  [void]$items.Add(@{ id = New-Id; label = $value; completed = $false; completedAt = $null; parentId = $parentId; section = $newSec; slept = $false; sleptAt = $null; pinned = $false; depth = 0 })
  $script:List.items = @(Invoke-Thread @($items.ToArray()))
  # The add box is emptied only once this is really on disk.
  $script:LastAddOk = [bool](Write-Store $script:List)
  Refresh-Note
}

function Rename-PriorityUnlocked([string]$id, [string]$label) {
  $value = ([string]$label).Trim()
  if (-not $value) { return }
  if ($value.Length -gt $script:MaxLabel) { $value = $value.Substring(0, $script:MaxLabel) }
  [void](Sync-List $true)
  foreach ($i in @($script:List.items)) { if ($i.id -eq $id) { $i.label = $value } }
  [void](Write-Store $script:List)
  Refresh-Note
}

function Toggle-PriorityUnlocked([string]$id) {
  # A tick is for the row you clicked. Ticking a task leaves its steps alone
  # (owner, 2026-12-08: "clicking a parent shouldn't automatically click the
  # children"). Ticking the last open step still finishes the task; un-ticking
  # that step takes back only the finish it caused (same stamp), never a tick
  # he gave the task himself. Mirrors setDone() in lib/store.mjs.
  [void](Sync-List $true)
  $item = $null
  foreach ($i in @($script:List.items)) { if ($i.id -eq $id) { $item = $i; break } }
  if ($null -eq $item) { return }
  $done = -not $item.completed
  $prevStamp = [string]$item.completedAt
  $stamp = $null
  if ($done) { $stamp = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ss.fffZ') }
  $item.completed = $done
  $item.completedAt = $stamp
  foreach ($parent in @(Get-Ancestors $item)) {
    if ($done) {
      $allDone = $true
      foreach ($kid in @(Get-Children $parent.id)) { if (-not $kid.completed) { $allDone = $false; break } }
      if (-not $allDone -or $parent.completed) { break }
      $parent.completed = $true
      $parent.completedAt = $stamp
    } else {
      if (-not $parent.completed -or -not $prevStamp -or [string]$parent.completedAt -ne $prevStamp) { break }
      $parent.completed = $false
      $parent.completedAt = $null
    }
  }
  [void](Write-Store $script:List)
  Refresh-Note
}

function Move-BeforeUnlocked([string]$id, [string]$beforeId) {
  # Drag a task above another one. Its subtasks travel with it.
  [void](Sync-List $true)
  $item = $null
  foreach ($i in @($script:List.items)) { if ($i.id -eq $id) { $item = $i; break } }
  if ($null -eq $item -or $id -eq $beforeId) { return }
  $moving = New-Object System.Collections.ArrayList
  [void]$moving.Add($item)
  # The whole thread travels, however deep.
  foreach ($kid in @(Get-Descendants $item.id)) { [void]$moving.Add($kid) }
  $movingIds = @{}
  foreach ($m in $moving) { $movingIds[[string]$m.id] = $true }
  # A task cannot be dropped inside its own thread.
  if ($beforeId -and $movingIds.ContainsKey([string]$beforeId)) { return }
  $rest = New-Object System.Collections.ArrayList
  foreach ($i in @($script:List.items)) { if (-not $movingIds.ContainsKey([string]$i.id)) { [void]$rest.Add($i) } }
  $at = -1
  for ($k = 0; $k -lt $rest.Count; $k++) { if ($rest[$k].id -eq $beforeId) { $at = $k; break } }
  if ($at -lt 0) { foreach ($m in $moving) { [void]$rest.Add($m) } }
  else { $rest.InsertRange($at, $moving) }
  $script:List.items = @(Invoke-Thread @($rest.ToArray()))
  [void](Write-Store $script:List)
  Refresh-Note
}

function Set-SectionUnlocked([string]$id, [string]$section) {
  [void](Sync-List $true)
  $item = $null
  foreach ($i in @($script:List.items)) { if ($i.id -eq $id) { $item = $i; break } }
  if ($null -eq $item) { return }
  # Always section the TASK, never a step -- a thread stays whole.
  $root = $item
  $guard = 0
  while ($root.parentId -and $guard -lt 50) {
    $guard++
    $next = $null
    foreach ($p in @($script:List.items)) { if ($p.id -eq $root.parentId) { $next = $p; break } }
    if ($null -eq $next) { break }
    $root = $next
  }
  $root.section = $section
  foreach ($kid in @(Get-Descendants $root.id)) { $kid.section = $section }
  $script:List.items = @(Invoke-Thread @($script:List.items))
  [void](Write-Store $script:List)
  Refresh-Note
}

function Set-ParentUnlocked([string]$id, [string]$parentId) {
  [void](Sync-List $true)
  $item = $null
  foreach ($i in @($script:List.items)) { if ($i.id -eq $id) { $item = $i; break } }
  if ($null -eq $item) { return }
  if ($parentId) {
    if ($parentId -eq $id) { return }
    # Dropping something into its own thread would orphan the lot.
    foreach ($kid in @(Get-Descendants $id)) {
      if ($kid.id -eq $parentId) { Set-Flash 'A task cannot go inside its own thread.'; Refresh-Note; return }
    }
    $parent = $null
    foreach ($p in @($script:List.items)) { if ($p.id -eq $parentId) { $parent = $p; break } }
    if ($null -eq $parent) { return }
    $parentDepth = 0
    if ($null -ne $parent.depth) { $parentDepth = [int]$parent.depth }
    $ownDepth = 0
    $mine = 0
    if ($null -ne $item.depth) { $mine = [int]$item.depth }
    foreach ($kid in @(Get-Descendants $id)) {
      $kd = 0
      if ($null -ne $kid.depth) { $kd = [int]$kid.depth }
      if (($kd - $mine) -gt $ownDepth) { $ownDepth = $kd - $mine }
    }
    if (($parentDepth + 1 + $ownDepth) -gt $script:MaxDepth) {
      Set-Flash ('That would nest deeper than ' + ($script:MaxDepth + 1) + ' levels.')
      Refresh-Note
      return
    }
    if (@(Get-Children $parentId).Count -ge $script:MaxSubtasks) {
      Set-Flash ('That task is full at ' + $script:MaxSubtasks + ' subtasks.')
      Refresh-Note
      return
    }
  } elseif (@(Get-TopLevel).Count -ge $script:MaxItems) {
    Set-Flash ('Today is full at ' + $script:MaxItems + '.')
    Refresh-Note
    return
  }
  $item.parentId = $parentId
  $script:List.items = @(Invoke-Thread @($script:List.items))
  [void](Write-Store $script:List)
  Refresh-Note
}

function Remove-PriorityUnlocked([string]$id) {
  [void](Sync-List $true)
  # Removing the last item is a real, deliberate empty list.
  $script:AllowEmptyWrite = $true
  $keep = New-Object System.Collections.ArrayList
  # A task takes its WHOLE thread with it, however deep -- leaving descendants
  # behind would silently promote work you thought you had just deleted.
  $doomed = @{}
  $doomed[[string]$id] = $true
  foreach ($kid in @(Get-Descendants $id)) { $doomed[[string]$kid.id] = $true }
  foreach ($i in @($script:List.items)) {
    if (-not $doomed.ContainsKey([string]$i.id)) { [void]$keep.Add($i) }
  }
  $script:List.items = @($keep.ToArray())
  [void](Write-Store $script:List)
  Refresh-Note
}

# Every change is read-modify-write, so each one holds the lock across BOTH
# halves. The bodies above are deliberately lock-free: one place takes the lock,
# one place releases it, and an early return still releases because of finally.
#
# If the lock cannot be had, the change does NOT happen. Saying so is better than
# racing another window and losing whichever edit finishes second.
function Invoke-Locked([scriptblock]$work) {
  if (-not (Enter-StoreLock)) {
    Set-Flash 'Busy saving. Try that again.'
    Refresh-Note
    return
  }
  try { & $work } finally { Exit-StoreLock }
}

function Add-Priority([string]$label, [string]$parentId = $null) {
  Invoke-Locked { Add-PriorityUnlocked $label $parentId }
}
function Rename-Priority([string]$id, [string]$label) {
  Invoke-Locked { Rename-PriorityUnlocked $id $label }
}
function Toggle-Priority([string]$id) {
  Invoke-Locked { Toggle-PriorityUnlocked $id }
}
function Move-Before([string]$id, [string]$beforeId) {
  Invoke-Locked { Move-BeforeUnlocked $id $beforeId }
}
function Set-Parent([string]$id, [string]$parentId) {
  Invoke-Locked { Set-ParentUnlocked $id $parentId }
}
function Set-Section([string]$id, [string]$section) {
  Invoke-Locked { Set-SectionUnlocked $id $section }
}
function Set-SleptUnlocked([string]$id, [bool]$slept) {
  [void](Sync-List $true)
  $item = $null
  foreach ($i in @($script:List.items)) { if ($i.id -eq $id) { $item = $i; break } }
  if ($null -eq $item) { return }
  # Always sleep the TASK, never a step -- a thread stays whole.
  $root = $item
  $guard = 0
  while ($root.parentId -and $guard -lt 50) {
    $guard++
    $next = $null
    foreach ($p in @($script:List.items)) { if ($p.id -eq $root.parentId) { $next = $p; break } }
    if ($null -eq $next) { break }
    $root = $next
  }
  $stamp = $null
  if ($slept) { $stamp = [datetime]::UtcNow.ToString('o') }
  $root.slept = $slept
  $root.sleptAt = $stamp
  foreach ($kid in @(Get-Descendants $root.id)) {
    $kid.slept = $slept
    $kid.sleptAt = $stamp
  }
  $script:List.items = @(Invoke-Thread @($script:List.items))
  [void](Write-Store $script:List)
  Refresh-Note
}
function Set-Slept([string]$id, [bool]$slept) {
  Invoke-Locked { Set-SleptUnlocked $id $slept }
}
function Set-PinnedUnlocked([string]$id, [bool]$pinned) {
  # A pin belongs to the task, and a pinned task leads its group. Ticking it
  # does not unpin it; clearing completed tasks unticks it and keeps it.
  [void](Sync-List $true)
  $item = $null
  foreach ($i in @($script:List.items)) { if ($i.id -eq $id) { $item = $i; break } }
  if ($null -eq $item -or $item.parentId) { return }
  $item.pinned = $pinned
  $script:List.items = @(Invoke-Thread @($script:List.items))
  [void](Write-Store $script:List)
  Refresh-Note
}
function Set-Pinned([string]$id, [bool]$pinned) {
  Invoke-Locked { Set-PinnedUnlocked $id $pinned }
}
function Clear-CompletedUnlocked {
  # Everything ticked leaves the list, into the archive and the Obsidian day
  # file. Ticked items stay put until he asks for this (owner, 2026-12-08).
  [void](Sync-List $true)
  $script:LastCleared = 0
  # A list that could not be read is never rewritten, so clearing it would only
  # file the same tasks again on every click.
  if ($script:ListUnreadable) {
    Set-Flash 'List unreadable, so nothing cleared.'
    Refresh-Note
    return
  }
  $anyTicked = $false
  foreach ($i in @($script:List.items)) { if ($i.completed -and -not $i.pinned) { $anyTicked = $true; break } }
  if (Invoke-Sweep $script:List $true) { [void](Write-Store $script:List) }
  # The archive refused them: they are all still listed, and the note has said so.
  if ($script:FileFailed) { Refresh-Note; return }
  $n = $script:LastCleared
  $reset = $script:PinnedReset
  if ($n -gt 0) {
    $msg = $(if ($n -eq 1) { 'Cleared 1 task.' } else { 'Cleared ' + $n + ' tasks.' })
    if ($reset -gt 0) { $msg += ' Pinned ones unticked.' }
    Set-Flash $msg
  } elseif ($reset -gt 0) {
    Set-Flash 'Pinned tasks unticked.'
  } elseif ($anyTicked) {
    Set-Flash 'Tasks with open steps stay.'
  } else {
    Set-Flash 'Nothing completed to clear.'
  }
  Refresh-Note
}
function Clear-Completed {
  Invoke-Locked { Clear-CompletedUnlocked }
}
function Get-CompletedCount {
  # What "Clear completed tasks" would actually act on: ticked with nothing open
  # beneath it (it leaves), or ticked and pinned (it stays, unticked). A ticked
  # task with an open step stays as it is.
  $n = 0
  foreach ($i in @($script:List.items)) {
    if ($i.completed -and ($i.pinned -or -not (Test-OpenBelow $script:List ([string]$i.id)))) { $n++ }
  }
  return $n
}
function Remove-Priority([string]$id) {
  Invoke-Locked { Remove-PriorityUnlocked $id }
}

# --- look: the Riah interface signature, drawn ---
#
# HAZARD: PowerShell variable names are case-insensitive AND functions can see
# their caller's locals. A `foreach ($c in ...)` anywhere therefore hides this
# colour table from every function that call goes on to make -- the drawing then
# fails with "cannot find an appropriate constructor for SolidBrush". Same trap
# for $F below. Never use $c or $f as a loop variable in this file.
$C = @{
  Bg     = [System.Drawing.Color]::FromArgb(15, 15, 17)
  Raised = [System.Drawing.Color]::FromArgb(24, 24, 28)
  Row    = [System.Drawing.Color]::FromArgb(20, 20, 23)
  Border = [System.Drawing.Color]::FromArgb(50, 50, 54)
  Hard   = [System.Drawing.Color]::FromArgb(237, 237, 239)
  Text   = [System.Drawing.Color]::FromArgb(237, 237, 239)
  Dim    = [System.Drawing.Color]::FromArgb(154, 154, 162)
  Faint  = [System.Drawing.Color]::FromArgb(119, 119, 127)
  Keep   = [System.Drawing.Color]::FromArgb(63, 207, 127)
  Hot    = [System.Drawing.Color]::FromArgb(242, 109, 91)
  Brand  = [System.Drawing.Color]::FromArgb(255, 92, 168)
}

# Real brand fonts: the package ships Instrument Serif / Space Grotesk /
# Space Mono as .woff2 (web format) PLUS .ttf (added 2026-08-09) in
# assets/fonts/. WinForms cannot load .woff2, so this used Georgia / Segoe UI /
# Consolas stand-ins before. A PrivateFontCollection loads the TTFs privately --
# no system-wide font install needed, and it looks the same on Win10 and Win11.
$script:FontDir = Join-Path $script:Root 'assets\fonts'
$script:FontCache = $null
function Get-TrayFont([string]$family, [single]$size, [System.Drawing.FontStyle]$style) {
  try {
    if (-not $script:FontCache) {
      $script:FontCache = New-Object System.Drawing.Text.PrivateFontCollection
      $ttfs = @(Get-ChildItem -LiteralPath $script:FontDir -Filter '*.ttf' -ErrorAction SilentlyContinue)
      foreach ($t in $ttfs) { $script:FontCache.AddFontFile($t.FullName) }
    }
    foreach ($f in $script:FontCache.Families) {
      if ($f.Name -ieq $family) { return New-Object System.Drawing.Font($f, $size, $style) }
    }
  } catch { }
  # Fallback stand-ins, so a missing font file never blanks the tray.
  $fallback = @{ 'Instrument Serif' = 'Georgia'; 'Space Grotesk' = 'Segoe UI'; 'Space Mono' = 'Consolas' }
  $sys = $fallback[$family]
  if (-not $sys) { $sys = 'Segoe UI' }
  return New-Object System.Drawing.Font($sys, $size, $style)
}
$F = @{
  Brand = Get-TrayFont 'Instrument Serif' 14 ([System.Drawing.FontStyle]::Italic)
  Product = Get-TrayFont 'Space Grotesk' 12 ([System.Drawing.FontStyle]::Regular)
  Row   = Get-TrayFont 'Space Grotesk' 10.5 ([System.Drawing.FontStyle]::Regular)
  RowDone = Get-TrayFont 'Space Grotesk' 10.5 ([System.Drawing.FontStyle]::Strikeout)
  Meta  = Get-TrayFont 'Space Mono' 8 ([System.Drawing.FontStyle]::Regular)
  Count = Get-TrayFont 'Space Grotesk' 18 ([System.Drawing.FontStyle]::Bold)
  Kill  = Get-TrayFont 'Space Grotesk' 11 ([System.Drawing.FontStyle]::Regular)
}

# Bigger and longer than the meters box: this one is read and clicked, not
# glanced at.
$DEF_W = 380
$MIN_W = 260
$MAX_W = 900
$PAD = 16
$HEAD_H = 34
# 38 let the big count's descender touch the TODAY heading underneath it.
$TALLY_H = 46
$ROW_MIN_H = 40
$ROW_GAP_Y = 4
$CHECK = 20
$CHECK_GAP = 13
$KILL_W = 26
$ADD_H = 38
$FOOT_H = 4
# How far a subtask is stepped in, and how wide the "+" that starts one is.
$THREAD_INDENT = 24
# Room above the first task of a group for its heading.
$SECTION_H = 26
$PLUS_W = 22
$SLEEP_W = 22
# Equal slots for z / + / x, so the glyphs sit on one line instead of drifting.
$ACTION_SLOT = 22
# Always-visible Wake on a sleeping row.
$WAKE_W = 54
# Room above the add box for the sleeping / back-to-list control.
$SLEEP_BAR_H = 28
# Drag a row this far before it counts as reordering rather than a click.
$ROW_DRAG_SLOP = 5
# How far in from the top-right corner the note sits the FIRST time, before it
# has been dragged anywhere.
$EDGE_GAP = 14
# A click on the icon that merely closed the note must not reopen it.
$REOPEN_GUARD_MS = 450
# How close to an edge counts as "grab to resize".
$GRIP = 6
$CORNER = 14

$script:Rows = @()
# Scrolling. The note grows as the list grows, but a long list eventually meets
# the edge of the screen -- and a note you cannot shrink is worse than a short
# one. Past that point the rows scroll inside whatever height you chose.
$script:ScrollY = 0
$script:ContentBottom = 0
$script:ViewTop = 0
$script:ViewBottom = 0
$script:BarRect = $null
$script:BarThumb = $null
$script:BarDragOffset = 0
$script:BarDragging = $false
$script:HoverId = $null
$script:HoverKill = $false
$script:HoverCheck = $false
$script:EditId = $null
$script:Flash = ''
$script:FlashUntil = $script:LongAgo
$script:PopupOpen = $false
$script:ShownAt = $script:LongAgo
$script:HoverClose = $false
$script:HoverBack = $false
$script:BackRect = $null
$script:HiddenAt = $script:LongAgo
$script:IconHandle = [IntPtr]::Zero
$script:LastPlace = ''
# Geometry the owner chose by dragging. Null means "not placed yet".
$script:WinW = $DEF_W
$script:UserPos = $null
$script:UserMinH = 0
$script:UserHSet = $false
$script:Dragging = $false
$script:Resizing = $false
$script:ResizeEdge = ''
$script:DragStart = $null
$script:DragOrigin = $null
$script:Moved = $false
# Dragging a row to reorder it.
$script:RowDragId = $null
$script:RowDragArmed = $false
$script:RowDragFrom = $null
$script:DropBeforeId = $null
$script:DropAtEnd = $false
$script:DropAfterId = $null
$script:RowDragY = 0
$script:HoverPlus = $false
$script:HoverSleep = $false
$script:HoverSleepBar = $false
$script:HoverSleepHead = $false
$script:SleepOpen = $false
$script:SleepRect = $null
$script:SleepHeadRect = $null
$script:PaintError = $null
# Which list the note is showing: 'list' (today's work), 'sleeping', or
# 'finished' (what has been cleared). The last two open from the ... menu.
$script:View = 'list'
# Which day the list shows: today, tomorrow or later. The arrows on the count
# line step between them so tomorrow can be planned ahead (owner, 2026-12-08).
$script:Day = 'today'
$script:DayOrder = @('today', 'tomorrow', 'future')
$script:FiledRows = @()
$script:HoverPin = $false
$script:HoverClear = $false
$script:HoverMenu = $false
$script:HoverMin = $false
$script:HoverBackList = $false
$script:ClearRect = $null
$script:MenuRect = $null
$script:MinRect = $null
$script:BackListRect = $null
$script:TipText = ''
$script:LastCleared = 0

function Get-Indent([int]$depth) {
  # The first step in is full width; deeper ones narrow, so a six-level thread
  # still leaves the words room on a small note. You can widen it anyway.
  if ($depth -le 0) { return 0 }
  $indent = $THREAD_INDENT
  for ($d = 2; $d -le $depth; $d++) {
    $step = $THREAD_INDENT - (($d - 1) * 4)
    if ($step -lt 10) { $step = 10 }
    $indent += $step
  }
  return $indent
}

function Get-TextWidth([int]$depth = 0) {
  $actions = 4 * $ACTION_SLOT
  if ($WAKE_W + $ACTION_SLOT -gt $actions) { $actions = $WAKE_W + $ACTION_SLOT }
  $w = $script:WinW - (2 * $PAD) - $CHECK - $CHECK_GAP - $actions
  return ($w - (Get-Indent $depth))
}

function Get-RowLeft($row) {
  $depth = 0
  if ($null -ne $row.depth) { $depth = [int]$row.depth }
  return ($PAD + (Get-Indent $depth))
}

# Four equal hit-boxes on the right of a row: kill, plus, sleep, pin. Drawing
# and clicking use the same boxes, or the glyphs drift off the click.
function Get-ActionRect($row, [string]$which) {
  $index = 0
  if ($which -eq 'plus') { $index = 1 }
  elseif ($which -eq 'sleep') { $index = 2 }
  elseif ($which -eq 'pin') { $index = 3 }
  $x = $script:WinW - $PAD - (($index + 1) * $ACTION_SLOT)
  $y = 0; $h = $ROW_MIN_H
  if ($null -ne $row) { $y = [int]$row.y; $h = [int]$row.h }
  return New-Object System.Drawing.Rectangle($x, $y, $ACTION_SLOT, $h)
}

function Get-WakeRect($row) {
  $kill = Get-ActionRect $row 'kill'
  $x = $kill.X - $WAKE_W
  $y = 0; $h = $ROW_MIN_H
  if ($null -ne $row) { $y = [int]$row.y; $h = [int]$row.h }
  return New-Object System.Drawing.Rectangle($x, $y, $WAKE_W, $h)
}

function Draw-Centered($g, [string]$text, $font, $brush, $rect) {
  # PowerShell binds DrawString(..., Rectangle, StringFormat) to the PointF
  # overload and throws. That exception is what WinForms paints as a red X
  # over the whole note. Use the same x,y DrawString the rest of this file uses.
  if ($null -eq $g -or $null -eq $font -or $null -eq $brush -or $null -eq $rect) { return }
  $w = [int]$rect.Width
  $h = [int]$rect.Height
  if ($w -le 0 -or $h -le 0) { return }
  $sz = $g.MeasureString($text, $font)
  $x = [single]([int]$rect.X + (($w - $sz.Width) / 2))
  $y = [single]([int]$rect.Y + (($h - $sz.Height) / 2))
  [void]$g.DrawString($text, $font, $brush, $x, $y)
}

function Draw-Glyph($g, [string]$kind, $rect, [System.Drawing.Color]$ink, [System.Drawing.Color]$under) {
  # The small controls are drawn as shapes, not typed characters. A "+" from the
  # font sat high and thin next to the "x" (owner: "looks gross"); shapes
  # centre exactly in their box and match each other's weight.
  # Every number is cast to [single]: PowerShell otherwise picks the wrong
  # DrawLine overload, and that exception is the red X over the whole note.
  if ($null -eq $g -or $null -eq $rect) { return }
  $cx = [single]($rect.X + ($rect.Width / 2.0))
  $cy = [single]($rect.Y + ($rect.Height / 2.0))
  $pen = New-Object System.Drawing.Pen($ink, [single]1.6)
  $pen.StartCap = [System.Drawing.Drawing2D.LineCap]::Round
  $pen.EndCap = [System.Drawing.Drawing2D.LineCap]::Round
  $ink2 = New-Object System.Drawing.SolidBrush($ink)
  $hole = New-Object System.Drawing.SolidBrush($under)
  $state = $g.Save()
  try {
    switch ($kind) {
      'plus' {
        $g.DrawLine($pen, [single]($cx - 5), $cy, [single]($cx + 5), $cy)
        $g.DrawLine($pen, $cx, [single]($cy - 5), $cx, [single]($cy + 5))
      }
      'kill' {
        $g.DrawLine($pen, [single]($cx - 4), [single]($cy - 4), [single]($cx + 4), [single]($cy + 4))
        $g.DrawLine($pen, [single]($cx - 4), [single]($cy + 4), [single]($cx + 4), [single]($cy - 4))
      }
      'min' {
        # The minimize dash: as wide as the x beside it, on the same centre line.
        $g.DrawLine($pen, [single]($cx - 4.5), $cy, [single]($cx + 4.5), $cy)
      }
      'dots' {
        foreach ($dx in @(-6, 0, 6)) {
          $g.FillEllipse($ink2, [single]($cx + $dx - 1.7), [single]($cy - 1.7), [single]3.4, [single]3.4)
        }
      }
      'sleep' {
        # A crescent moon: the full disc, then the background bitten out of it.
        $g.FillEllipse($ink2, [single]($cx - 5.5), [single]($cy - 5.5), [single]11, [single]11)
        $g.FillEllipse($hole, [single]($cx - 1.5), [single]($cy - 8), [single]10, [single]10)
      }
      'pin' {
        # A pushpin leaning right.
        $g.TranslateTransform($cx, $cy)
        $g.RotateTransform([single]40)
        $g.FillRectangle($ink2, [single]-2.6, [single]-6.5, [single]5.2, [single]5)
        $g.DrawLine($pen, [single]-4.6, [single]-1.2, [single]4.6, [single]-1.2)
        $needle = New-Object System.Drawing.Pen($ink, [single]1.3)
        $needle.EndCap = [System.Drawing.Drawing2D.LineCap]::Round
        $g.DrawLine($needle, [single]0, [single]-1, [single]0, [single]6.5)
        $needle.Dispose()
      }
      'prev' {
        $g.DrawLine($pen, [single]($cx + 2), [single]($cy - 5), [single]($cx - 3), $cy)
        $g.DrawLine($pen, [single]($cx - 3), $cy, [single]($cx + 2), [single]($cy + 5))
      }
      'next' {
        $g.DrawLine($pen, [single]($cx - 2), [single]($cy - 5), [single]($cx + 3), $cy)
        $g.DrawLine($pen, [single]($cx + 3), $cy, [single]($cx - 2), [single]($cy + 5))
      }
      'clear' {
        # A circular arrow: clear what is done and start the list fresh.
        $arrow = New-Object System.Drawing.Pen($ink, [single]1.6)
        $arrow.StartCap = [System.Drawing.Drawing2D.LineCap]::Round
        $arrow.CustomEndCap = New-Object System.Drawing.Drawing2D.AdjustableArrowCap([single]2.6, [single]2.6, $true)
        $g.DrawArc($arrow, [single]($cx - 5.5), [single]($cy - 5.5), [single]11, [single]11, [single]-60, [single]290)
        $arrow.Dispose()
      }
    }
  } finally {
    $g.Restore($state)
    $pen.Dispose(); $ink2.Dispose(); $hole.Dispose()
  }
}

function Get-HeadHeight($g) {
  # Measured once, then shared by the painter, the row layout, and the drag zone
  # so they cannot drift apart on a different DPI or a missing font.
  if ($script:HeadH) { return $script:HeadH }
  $h = $HEAD_H
  try {
    $a = $g.MeasureString('Riah', $F.Brand).Height
    $b = $g.MeasureString('To-Do', $F.Product).Height
    $h = [int][Math]::Ceiling([Math]::Max($a, $b)) + 6
  } catch {}
  $script:HeadH = $h
  return $h
}

function Test-HasOtherSections {
  foreach ($i in @($script:List.items)) {
    if ($i.slept) { continue }
    if (-not $i.parentId -and [string]$i.section -ne 'today') { return $true }
  }
  return $false
}

function Get-SleepingCount {
  $n = 0
  foreach ($i in @($script:List.items)) {
    if (-not $i.parentId -and $i.slept) { $n++ }
  }
  return $n
}

function Measure-Rows($g) {
  $script:HasOtherSections = Test-HasOtherSections
  # Rows wrap to the note's width, so a real sentence stays readable instead of
  # being cut off with dots. Heights are measured once and reused for hit-testing.
  $rows = New-Object System.Collections.ArrayList
  $top = $PAD + (Get-HeadHeight $g) + $TALLY_H
  # The strip the rows live in: below the tally, above the add box.
  $script:ViewTop = $top
  # Sleeping tasks no longer sit in a bar at the bottom (owner, 2026-12-08);
  # they open from the ... menu.
  $script:ViewBottom = $popup.ClientSize.Height - $PAD - $FOOT_H - 6 - $ADD_H - 4
  if ($script:ViewBottom -lt ($top + 20)) { $script:ViewBottom = $top + 20 }
  # Clamp against the previous frame's measurements. One frame of lag is
  # invisible and it saves laying every row out twice.
  $maxScroll = $script:ContentBottom - $script:ViewBottom
  if ($maxScroll -lt 0) { $maxScroll = 0 }
  if ($script:ScrollY -gt $maxScroll) { $script:ScrollY = $maxScroll }
  if ($script:ScrollY -lt 0) { $script:ScrollY = 0 }
  $y = $top
  $seenSection = @{}
  if ($script:View -eq 'finished') {
    # What has been cleared, newest first, under a heading per day.
    $seenDay = @{}
    $filedIds = @{}
    foreach ($e in @($script:FiledRows)) { $filedIds[[string]$e.id] = $true }
    foreach ($e in @($script:FiledRows)) {
      $day = ''
      try {
        $when = if ($e.completedAt) { $e.completedAt } else { $e.filedAt }
        $day = ([datetime]$when).ToLocalTime().ToString('ddd MMM d').ToUpper()
      } catch {}
      $header = $null
      if ($day -and -not $seenDay.ContainsKey($day)) { $seenDay[$day] = $true; $header = $day }
      if ($header) { $y += $SECTION_H }
      $depth = 0
      if ($e.parentId -and $filedIds.ContainsKey([string]$e.parentId)) { $depth = 1 }
      $w = Get-TextWidth $depth
      if ($w -lt 60) { $w = 60 }
      $h = if ($depth -gt 0) { $ROW_MIN_H - 6 } else { $ROW_MIN_H }
      try {
        $size = $g.MeasureString([string]$e.label, $F.RowDone, $w)
        $needed = [int][Math]::Ceiling($size.Height) + 12
        if ($needed -gt $h) { $h = $needed }
      } catch {}
      $item = @{ id = [string]$e.id; label = [string]$e.label; completed = $true; parentId = $e.parentId; slept = $false; pinned = $false }
      [void]$rows.Add(@{ id = ('filed-' + $rows.Count); item = $item; y = ($y - $script:ScrollY); h = $h; depth = $depth; child = ($depth -gt 0); header = $header; filed = $true })
      $y += $h + $ROW_GAP_Y
    }
    $script:Rows = @($rows.ToArray())
    $script:ContentBottom = $y
    return $y
  }
  $source = if ($script:View -eq 'list') { @(Get-DayItems) } else { @($script:List.items) }
  foreach ($i in $source) {
    # The list view shows what is awake; the sleeping view shows only what is not.
    if ([bool]$i.slept -ne ($script:View -eq 'sleeping')) { continue }
    $depth = 0
    if ($null -ne $i.depth) { $depth = [int]$i.depth }
    # A header appears once, above the first task of its group. "Today" is not
    # drawn when nothing else exists -- an unheaded list is the common case.
    $header = $null
    if ($depth -eq 0 -and $script:View -eq 'list') {
      $sec = [string]$i.section
      if (-not $seenSection.ContainsKey($sec)) {
        $seenSection[$sec] = $true
        # One day per page now, so the day name lives on the count line instead.
        $header = $null
      }
    }
    if ($header) { $y += $SECTION_H }
    $w = Get-TextWidth $depth
    if ($w -lt 60) { $w = 60 }
    $font = if ($i.completed) { $F.RowDone } else { $F.Row }
    $h = if ($depth -gt 0) { $ROW_MIN_H - 6 } else { $ROW_MIN_H }
    try {
      $size = $g.MeasureString([string]$i.label, $font, $w)
      $needed = [int][Math]::Ceiling($size.Height) + 12
      if ($needed -gt $h) { $h = $needed }
    } catch {}
    # Rows carry their ON-SCREEN y, so drawing, hit-testing and dragging all
    # agree about where a row is without any of them knowing about scrolling.
    [void]$rows.Add(@{ id = $i.id; item = $i; y = ($y - $script:ScrollY); h = $h; depth = $depth; child = ($depth -gt 0); header = $header })
    $y += $h + $ROW_GAP_Y
  }
  $script:Rows = @($rows.ToArray())
  $script:ContentBottom = $y
  # The window is sized from the UNSCROLLED height, or scrolling down would
  # shrink the note out from under itself.
  return $y
}

function Get-ChromeFloor {
  # The smallest the note may be: header, tally, one row, the add box.
  return ($PAD + $HEAD_H + $TALLY_H + $ROW_MIN_H + 8 + $ADD_H + 6 + $FOOT_H + $PAD)
}

function Measure-Height {
  $g = $null
  try {
    $g = $popup.CreateGraphics()
    $bottom = Measure-Rows $g
  } catch {
    $bottom = $PAD + $HEAD_H + $TALLY_H + (@($script:List.items).Count * ($ROW_MIN_H + $ROW_GAP_Y))
  } finally {
    if ($null -ne $g) { $g.Dispose() }
  }
  if (@($script:Rows).Count -eq 0) { $bottom += 34 }
  return ($bottom + 8 + $ADD_H + 6 + $FOOT_H + $PAD)
}

function Get-DayItems {
  # What one day's page holds, in order. A pinned task is an every-day task
  # (owner, 2026-12-08): it lives on Today and shows on Tomorrow too, where it
  # is drawn unticked -- tomorrow has not happened yet -- as a stand-in row
  # (preview) for the same task.
  $out = New-Object System.Collections.ArrayList
  $root = $null
  foreach ($i in @($script:List.items)) {
    if (-not $i.parentId) { $root = $i }
    if ([string]$i.section -eq $script:Day) { [void]$out.Add($i); continue }
    if ($script:Day -eq 'tomorrow' -and $null -ne $root -and $root.pinned -and [string]$root.section -eq 'today') {
      $copy = @{}
      foreach ($k in @($i.Keys)) { $copy[$k] = $i[$k] }
      $copy.completed = $false
      $copy.completedAt = $null
      $copy.preview = $true
      [void]$out.Add($copy)
    }
  }
  # NOT ", @(...)": callers wrap this in @().
  return $out.ToArray()
}

function Get-Remaining {
  # Only this page's work counts. Parking something for later must not make the
  # number go up -- that would defeat the point of parking it.
  $n = 0
  foreach ($i in @(Get-DayItems)) {
    if ($i.slept) { continue }
    if (-not $i.completed) { $n++ }
  }
  return $n
}

function Get-TodayCount {
  $n = 0
  foreach ($i in @(Get-DayItems)) {
    if ($i.slept) { continue }
    $n++
  }
  return $n
}

function Update-TrayIcon {
  # The icon itself is the status: one bar per priority (up to four), green when
  # ticked. Nothing left = a single green check.
  $bmp = New-Object System.Drawing.Bitmap(32, 32)
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
  $bg = New-Object System.Drawing.SolidBrush($C.Bg)
  $g.FillRectangle($bg, 1, 1, 30, 30)
  $pen = New-Object System.Drawing.Pen($C.Border)
  $g.DrawRectangle($pen, 1, 1, 29, 29)

  $items = @($script:List.items)
  $left = Get-Remaining
  if ($items.Count -gt 0 -and $left -eq 0) {
    $okPen = New-Object System.Drawing.Pen($C.Keep, 3.5)
    $okPen.StartCap = [System.Drawing.Drawing2D.LineCap]::Round
    $okPen.EndCap = [System.Drawing.Drawing2D.LineCap]::Round
    $g.DrawLine($okPen, 8, 16, 14, 22)
    $g.DrawLine($okPen, 14, 22, 24, 10)
    $okPen.Dispose()
  } else {
    $y = 7
    $n = [Math]::Min(4, [Math]::Max($items.Count, 1))
    for ($k = 0; $k -lt $n; $k++) {
      $done = $false
      if ($k -lt $items.Count) { $done = [bool]$items[$k].completed }
      $col = if ($done) { $C.Keep } elseif ($items.Count -eq 0) { $C.Border } else { $C.Brand }
      $dot = New-Object System.Drawing.SolidBrush($col)
      $g.FillRectangle($dot, 7, $y, 4, 4)
      $dot.Dispose()
      $bar = New-Object System.Drawing.SolidBrush($(if ($done) { $C.Border } else { $C.Dim }))
      $g.FillRectangle($bar, 14, ($y + 1), 11, 2)
      $bar.Dispose()
      $y += 6
    }
  }
  $pen.Dispose(); $bg.Dispose(); $g.Dispose()
  if ($env:RIAH_TODO_TRAY_ICON) {
    try { $bmp.Save($env:RIAH_TODO_TRAY_ICON, [System.Drawing.Imaging.ImageFormat]::Png) } catch {}
  }
  $h = $bmp.GetHicon()
  $notify.Icon = [System.Drawing.Icon]::FromHandle($h)
  if ($script:HasNative -and $script:IconHandle -ne [IntPtr]::Zero) {
    try { [RiahTodo.Native]::DestroyIcon($script:IconHandle) | Out-Null } catch {}
  }
  $script:IconHandle = $h
  $bmp.Dispose()
}

function Clear-TrayTip { try { $notify.Text = [string]::Empty } catch {} }

# --- placement (mirrors Riah Usage: the note lives on the icon's monitor) ---
function Get-ScreenForPoint([System.Drawing.Point]$pt) {
  try {
    foreach ($s in [System.Windows.Forms.Screen]::AllScreens) { if ($s.Bounds.Contains($pt)) { return $s } }
  } catch {}
  return $null
}

function Get-NotifyPrivate([string[]]$names) {
  $flags = [System.Reflection.BindingFlags]'Instance, NonPublic'
  $t = $notify.GetType()
  foreach ($n in $names) {
    $field = $t.GetField($n, $flags)
    if ($field) { return $field.GetValue($notify) }
  }
  return $null
}

function Get-IconRectRaw {
  if (-not $script:HasNative) { return $null }
  try {
    $idObj = Get-NotifyPrivate @('id', 'Id')
    $win = Get-NotifyPrivate @('window', 'Window')
    if ($null -eq $idObj -or -not $win) { return $null }
    $hwnd = $win.Handle
    if ($hwnd -eq [IntPtr]::Zero) { return $null }
    $nid = New-Object 'RiahTodo.Native+NOTIFYICONIDENTIFIER'
    $nid.cbSize = [uint32][System.Runtime.InteropServices.Marshal]::SizeOf($nid)
    $nid.hWnd = $hwnd
    $nid.uID = [uint32]$idObj
    $nid.guidItem = [guid]::Empty
    $rc = New-Object 'RiahTodo.Native+RECT'
    if ([RiahTodo.Native]::Shell_NotifyIconGetRect([ref]$nid, [ref]$rc) -ne 0) { return $null }
    $rw = $rc.Right - $rc.Left
    $rh = $rc.Bottom - $rc.Top
    if ($rw -lt 4 -or $rh -lt 4 -or $rw -gt 160 -or $rh -gt 160) { return $null }
    return New-Object System.Drawing.Rectangle($rc.Left, $rc.Top, $rw, $rh)
  } catch { return $null }
}

function Clamp-ToScreen($scr, [int]$x, [int]$y, [int]$w, [int]$h) {
  $wa = $scr.WorkingArea
  if ($x + $w -gt $wa.Right - 4) { $x = $wa.Right - $w - 4 }
  if ($y + $h -gt $wa.Bottom - 4) { $y = $wa.Bottom - $h - 4 }
  if ($x -lt $wa.Left + 4) { $x = $wa.Left + 4 }
  if ($y -lt $wa.Top + 4) { $y = $wa.Top + 4 }
  return ,@($x, $y)
}

function Load-Geometry {
  # Where the note was last dragged to, and how big it was made. A half-written or
  # empty file means "not placed yet", never 0,0.
  try {
    $script:UserPos = $null
    if (-not (Test-Path $script:PosPath)) { return }
    $j = Get-Content -Path $script:PosPath -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($null -eq $j) { return }
    if ($null -ne $j.w) {
      $w = [int]$j.w
      if ($w -ge $MIN_W -and $w -le $MAX_W) { $script:WinW = $w }
    }
    if ($null -ne $j.h) { $script:UserMinH = [Math]::Max(0, [int]$j.h) }
    # Only a deliberate drag of a top or bottom edge counts as choosing a height.
    if ($null -ne $j.hSet) { $script:UserHSet = [bool]$j.hSet }
    if ($null -eq $j.x -or $null -eq $j.y) { return }
    $script:UserPos = New-Object System.Drawing.Point([int]$j.x, [int]$j.y)
    Write-TrayLog ('geometry_loaded ' + $j.x + ',' + $j.y + ' ' + $script:WinW + 'x' + $script:UserMinH)
  } catch { $script:UserPos = $null }
}

function Save-Geometry {
  try {
    $dir = Split-Path -Parent $script:PosPath
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $o = @{ x = [int]$popup.Left; y = [int]$popup.Top; w = [int]$popup.Width
            h = [int]$popup.Height; hSet = [bool]$script:UserHSet }
    ($o | ConvertTo-Json -Compress) | Set-Content -Path $script:PosPath -Encoding ASCII
    $script:UserPos = New-Object System.Drawing.Point($popup.Left, $popup.Top)
    $script:WinW = $popup.Width
    $script:UserMinH = $popup.Height
  } catch {}
}

function Clear-Geometry([string]$why) {
  $script:UserPos = $null
  try { '{}' | Set-Content -Path $script:PosPath -Encoding ASCII } catch {}
  Write-TrayLog ('geometry_cleared ' + $why)
}

function Place-Popup {
  # Where you put it wins. Until it has been placed anywhere, the top-right corner
  # of the screen holding the tray icon -- so the first open lands on the monitor
  # just clicked on, not always the main one.
  $contentH = Measure-Height
  $icon = Get-IconRectRaw
  $scr = $null
  if ($null -ne $icon) {
    $scr = Get-ScreenForPoint (New-Object System.Drawing.Point(
      ($icon.Left + [int]($icon.Width / 2)), $icon.Top))
  }
  if ($null -eq $scr) { $scr = Get-ScreenForPoint ([System.Windows.Forms.Cursor]::Position) }
  if ($null -eq $scr) { $scr = [System.Windows.Forms.Screen]::PrimaryScreen }

  $src = 'top_right'
  if ($null -ne $script:UserPos) {
    # A saved spot on a monitor that is no longer there would put the note
    # nowhere. Check before obeying it.
    $centre = New-Object System.Drawing.Point(
      ($script:UserPos.X + [int]($script:WinW / 2)), ($script:UserPos.Y + 40))
    $savedScr = Get-ScreenForPoint $centre
    if ($null -ne $savedScr) { $scr = $savedScr; $src = 'saved' }
    else { Clear-Geometry 'saved_spot_off_screen' }
  }
  $wa = $scr.WorkingArea

  # Until you drag an edge, the note grows with the list -- the good part. Once
  # a height is set, that IS the height and the list scrolls inside it. It used
  # to be treated as a floor, which meant a long list could not be pulled back
  # down to something small -- you must be able to make it smaller at any time.
  $floor = Get-ChromeFloor
  if ($script:UserHSet -and $script:UserMinH -gt 0) {
    $winH = [Math]::Min([Math]::Max($script:UserMinH, $floor), $wa.Height)
  } else {
    $winH = [Math]::Min([Math]::Max($contentH, $floor), [int]($wa.Height * 0.95))
  }
  if ($src -eq 'saved') {
    $x = $script:UserPos.X
    $y = $script:UserPos.Y
  } else {
    $x = $wa.Right - $script:WinW - $EDGE_GAP
    $y = $wa.Top + $EDGE_GAP
  }
  $xy = Clamp-ToScreen $scr $x $y $script:WinW $winH
  $x = $xy[0]; $y = $xy[1]
  $script:LastPlace = $src + ' want=' + $x + ',' + $y + ' ' + $script:WinW + 'x' + $winH +
    ' work=' + $wa.Left + ',' + $wa.Top + ' ' + $wa.Width + 'x' + $wa.Height
  $popup.SetBounds($x, $y, $script:WinW, $winH)
  Layout-AddBox
  return ,@($x, $y, $script:WinW, $winH)
}

function Test-NoteMinimized {
  try { return ($popup.WindowState -eq [System.Windows.Forms.FormWindowState]::Minimized) } catch { return $false }
}

function Force-PopupOnScreen([int]$x, [int]$y, [int]$w, [int]$h) {
  # The note is a regular window on the taskbar now (owner, 2026-12-08), so
  # no topmost band: this only makes sure it landed where Place-Popup asked.
  if (-not $script:HasNative -or (Test-NoteMinimized)) { return }
  try {
    $hw = $popup.Handle
    if ($hw -eq [IntPtr]::Zero) { return }
    # SWP_NOZORDER | SWP_NOACTIVATE
    [void][RiahTodo.Native]::SetWindowPos($hw, [IntPtr]::Zero, $x, $y, $w, $h, [uint32](0x0004 -bor 0x0010))
  } catch {}
}

function Raise-Note {
  # In front of whatever is there, without staying on top afterwards.
  if (-not $script:HasNative) { return }
  try {
    $hw = $popup.Handle
    if ($hw -eq [IntPtr]::Zero) { return }
    $flags = [uint32](0x0001 -bor 0x0002 -bor 0x0010)
    [void][RiahTodo.Native]::SetWindowPos($hw, (New-Object IntPtr(-1)), 0, 0, 0, 0, $flags)
    [void][RiahTodo.Native]::SetWindowPos($hw, (New-Object IntPtr(-2)), 0, 0, 0, 0, $flags)
  } catch {}
}

function Test-PopupShown {
  try {
    if (-not $popup.Visible) { return $false }
    if ($script:HasNative) {
      $h = $popup.Handle
      if ($h -ne [IntPtr]::Zero -and -not [RiahTodo.Native]::IsWindowVisible($h)) { return $false }
    }
    return $true
  } catch { return $false }
}

function Refresh-Note {
  Update-TrayIcon
  Clear-TrayTip
  if ($script:View -eq 'finished') { $script:FiledRows = @(Read-Filed) }
  # Nothing to show any more in a side view: go back to the list.
  if ($script:View -eq 'sleeping' -and (Get-SleepingCount) -eq 0) { $script:View = 'list'; $script:ScrollY = 0 }
  if ((Test-PopupShown) -and -not (Test-NoteMinimized)) {
    try {
      $want = Place-Popup
      Force-PopupOnScreen $want[0] $want[1] $want[2] $want[3]
      $popup.Invalidate()
    } catch {
      # Swallowing this silently once cost an afternoon: the note kept its old
      # size and nothing anywhere said why.
      Write-TrayLog ('refresh_place_fail ' + $_.Exception.Message)
    }
  }
}

function Show-Note {
  try {
    Clear-TrayTip
    [void](Sync-List $false)
    if (Test-NoteMinimized) { $popup.WindowState = [System.Windows.Forms.FormWindowState]::Normal }
    $want = Place-Popup
    $script:PopupOpen = $true
    $popup.Invalidate()
    $popup.Show()
    Force-PopupOnScreen $want[0] $want[1] $want[2] $want[3]
    Raise-Note
    # It takes focus so he can type straight away.
    try { $popup.Activate(); $addBox.Focus() | Out-Null } catch {}
    $script:ShownAt = Get-Date
    Write-TrayLog ('show_ok ' + $script:LastPlace)
  } catch {
    $script:PopupOpen = $false
    Write-TrayLog ('show_fail: ' + $_.Exception.Message)
  }
}

function Dismiss-Note {
  # Tucks the note down to the taskbar: the - button and a taskbar click.
  # The x quits, like any other program (owner, 2026-12-11).
  # A half-typed rename is saved, not thrown away, when the note goes.
  if ($script:EditId) { Stop-Edit $true }
  $script:PopupOpen = $false
  $script:HiddenAt = Get-Date
  Set-HoverTip ''
  try { $popup.WindowState = [System.Windows.Forms.FormWindowState]::Minimized } catch {}
}

function Toggle-Note {
  # Parenthesised on purpose: "Test-PopupShown -and ..." would pass -and to the
  # function as an argument instead of comparing anything.
  if (Test-PopupShown) { Dismiss-Note; return }
  # Clicking the icon while the note is open deactivates it first, which already
  # closed it. Without this guard that same click would immediately reopen it.
  if (((Get-Date) - $script:HiddenAt).TotalMilliseconds -lt $REOPEN_GUARD_MS) { return }
  Show-Note
}

function Open-Board([string]$hash = '') {
  # The board is optional, so start it if it is not up, then open the page.
  try {
    $up = $false
    try {
      $r = Invoke-WebRequest -Uri ($script:BaseUrl + '/api/list') -UseBasicParsing -TimeoutSec 1
      if ($r.StatusCode -eq 200) { $up = $true }
    } catch {}
    if (-not $up) {
      $vbs = Join-Path $script:Root 'start-hidden.vbs'
      if (Test-Path $vbs) {
        Start-Process -FilePath 'wscript.exe' -ArgumentList '//B', '//Nologo', ('"{0}"' -f $vbs) -WorkingDirectory $script:Root
        Start-Sleep -Milliseconds 900
      } else {
        Write-TrayLog ('board_start_fail missing_vbs ' + $vbs)
      }
    }
    Start-Process ($script:BaseUrl + '/' + $hash)
  } catch {}
}

function Quit-Tray {
  if ($script:Quitting) { return }
  $script:Quitting = $true
  if ($script:EditId) { try { Stop-Edit $true } catch {} }
  try { $fileTimer.Stop(); $awayTimer.Stop() } catch {}
  try { $notify.Visible = $false; $notify.Dispose() } catch {}
  try { if ($script:ShowSignal) { $script:ShowSignal.Dispose(); $script:ShowSignal = $null } } catch {}
  [System.Windows.Forms.Application]::Exit()
}

function Show-NoteMinimized {
  # Up on the taskbar but not in the way: used after an update restart.
  try {
    [void](Sync-List $false)
    [void](Place-Popup)
    $popup.WindowState = [System.Windows.Forms.FormWindowState]::Minimized
    $popup.Show()
    $script:PopupOpen = $false
    $script:HiddenAt = Get-Date
    Write-TrayLog 'show_minimized'
  } catch { Write-TrayLog ('show_min_fail ' + $_.Exception.Message) }
}

function Restart-ForUpdate {
  # Swap this copy for the newer one on disk. Only ever called with the note
  # closed and nothing in the middle of a gesture, so there is nothing to lose:
  # the list itself lives in the file, not in here.
  Write-TrayLog 'restart_for_update'
  try { $fileTimer.Stop(); $awayTimer.Stop() } catch {}
  try { $notify.Visible = $false; $notify.Dispose() } catch {}
  try { if ($script:Mutex) { [void]$script:Mutex.ReleaseMutex(); $script:Mutex.Dispose() } } catch {}
  try { if ($script:ShowSignal) { $script:ShowSignal.Dispose() } } catch {}
  # Minimized stays minimized: an update must not pop the window up unasked.
  if (Test-NoteMinimized) { $env:RIAH_TODO_START_MIN = '1' } else { $env:RIAH_TODO_START_MIN = '' }
  try {
    Start-Process -FilePath 'powershell.exe' -WindowStyle Hidden -ArgumentList @(
      '-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-STA',
      '-File', ('"{0}"' -f $PSCommandPath)
    ) | Out-Null
  } catch { Write-TrayLog ('restart_failed ' + $_.Exception.Message) }
  [System.Windows.Forms.Application]::Exit()
}

# --- the note itself ---
# NoteForm (in the kept native build) carries the minimize style, so the
# taskbar button minimizes and restores this borderless window.
if ('RiahTodo.NoteForm' -as [type]) { $popup = New-Object RiahTodo.NoteForm }
else { $popup = New-Object System.Windows.Forms.Form }
$popup.Text = 'Riah To-Do'
$popup.FormBorderStyle = 'None'
# On the taskbar like any program, and not pinned above other windows.
$popup.ShowInTaskbar = $true
$popup.MinimizeBox = $true
$popup.StartPosition = 'Manual'
$popup.TopMost = $false
$script:AppIconPath = Join-Path $script:Root 'assets\riah-todo.ico'
if (Test-Path -LiteralPath $script:AppIconPath) {
  try { $popup.Icon = New-Object System.Drawing.Icon($script:AppIconPath) } catch {}
}
$popup.BackColor = $C.Bg
$popup.KeyPreview = $true
$db = $popup.GetType().GetProperty('DoubleBuffered', [System.Reflection.BindingFlags]'Instance,NonPublic')
if ($db) { $db.SetValue($popup, $true, $null) }
[void]$popup.Handle
# The taskbar button's identity: To-Do icon, and a pin that relaunches the note.
if (-not $script:ShotPath -and ('RiahTodo.AppIdentity' -as [type])) {
  try {
    $wscript = Join-Path $env:SystemRoot 'System32\wscript.exe'
    $vbs = Join-Path $PSScriptRoot 'tray-hidden.vbs'
    $relaunch = '"' + $wscript + '" //B //Nologo "' + $vbs + '"'
    $hr = [RiahTodo.AppIdentity]::SetWindow($popup.Handle, $script:AppId, $relaunch, ($script:AppIconPath + ',0'), 'Riah To-Do')
    Write-TrayLog ('appid_window hr=' + $hr)
  } catch { Write-TrayLog ('appid_window_fail ' + $_.Exception.Message) }
}
# Win11 rounded corners (DWMWA_WINDOW_CORNER_PREFERENCE=33, round=2).
# No-op on Win10 -- the attribute does not exist there, so the call fails
# silently and the form keeps its square corners. Guarded so a failure
# never stops the tray from showing.
if ($script:HasNative) {
  try {
    $pref = 2
    [void][RiahTodo.Native]::DwmSetWindowAttribute($popup.Handle, 33, [ref]$pref, 4)
  } catch {}
}
Load-Geometry


$ADD_HINT = 'Add a priority'
$addBox = New-Object System.Windows.Forms.TextBox
$addBox.BorderStyle = 'None'
$addBox.BackColor = $C.Raised
$addBox.ForeColor = $C.Faint
$addBox.Font = $F.Row
$addBox.Text = $ADD_HINT
$addBox.MaxLength = $script:MaxLabel
$popup.Controls.Add($addBox)

# When set, whatever is typed next becomes a step under that task instead of a
# new task of its own.
$script:SubtaskParentId = $null

function Get-DayHint {
  switch ($script:Day) {
    'tomorrow' { return 'Add for tomorrow' }
    'future'   { return 'Add for later' }
    default    { return $ADD_HINT }
  }
}

function Get-AddHint {
  if (-not $script:SubtaskParentId) { return (Get-DayHint) }
  foreach ($i in @($script:List.items)) {
    if ($i.id -eq $script:SubtaskParentId) {
      $label = [string]$i.label
      if ($label.Length -gt 22) { $label = $label.Substring(0, 22) + '...' }
      return ('Add a step to ' + $label)
    }
  }
  return (Get-DayHint)
}

function Reset-AddBox {
  $script:SubtaskParentId = $null
  $addBox.Text = Get-AddHint
  $addBox.ForeColor = $C.Faint
}

function Exit-Subtask {
  # The way back out of a thread, without having to add something first.
  Reset-AddBox
  try { $popup.Activate(); $addBox.Focus() | Out-Null } catch {}
  $popup.Invalidate()
}

function Start-Subtask([string]$parentId) {
  $script:SubtaskParentId = $parentId
  $addBox.Text = Get-AddHint
  $addBox.ForeColor = $C.Faint
  try { $popup.Activate(); $addBox.Focus() | Out-Null } catch {}
  $popup.Invalidate()
}

function Layout-AddBox {
  try {
    $y = $popup.ClientSize.Height - $PAD - $FOOT_H - 6 - $ADD_H
    # While adding into a thread, leave room on the right for the way back out.
    $backW = 0
    if ($script:SubtaskParentId) { $backW = 26 }
    $addBox.SetBounds(($PAD + 8), ($y + 8), ($script:WinW - (2 * $PAD) - 16 - $backW), 18)
    $script:AddRect = New-Object System.Drawing.Rectangle($PAD, $y, ($script:WinW - 2 * $PAD), $ADD_H)
    if ($backW -gt 0) {
      $script:BackRect = New-Object System.Drawing.Rectangle(
        ($script:WinW - $PAD - $backW), ($y + 6), ($backW - 4), ($ADD_H - 12))
    } else {
      $script:BackRect = $null
    }
  } catch {}
}

# --- editing a priority in place ---
# Click the words and they become an editable line, right where they are. No
# menu, no separate field at the bottom -- click in place, edit in place.
$editBox = New-Object System.Windows.Forms.TextBox
$editBox.BorderStyle = 'None'
$editBox.BackColor = $C.Row
$editBox.ForeColor = $C.Text
$editBox.Font = $F.Row
$editBox.MaxLength = $script:MaxLabel
$editBox.Multiline = $true
$editBox.Visible = $false
$popup.Controls.Add($editBox)

function Stop-Edit([bool]$commit) {
  $id = $script:EditId
  if (-not $id) { return }
  $value = $editBox.Text
  $script:EditId = $null
  $editBox.Visible = $false
  if ($commit) {
    $value = ($value -replace '\r?\n', ' ').Trim()
    if ($value) { Rename-Priority $id $value }
  }
  $popup.Invalidate()
}

function Start-Edit([string]$id) {
  if ($script:EditId -eq $id) { return }
  if ($script:EditId) { Stop-Edit $true }
  $row = $null
  foreach ($r in $script:Rows) { if ($r.id -eq $id) { $row = $r; break } }
  if ($null -eq $row) { return }
  $script:EditId = $id
  $editBox.Text = [string]$row.item.label
  $editBox.SetBounds(
    ($PAD + $CHECK + $CHECK_GAP), ($row.y + 5), (Get-TextWidth), ($row.h - 10))
  $editBox.Visible = $true
  $editBox.BringToFront()
  try { $popup.Activate(); $editBox.Focus() | Out-Null; $editBox.SelectAll() } catch {}
  $popup.Invalidate()
}

$editBox.add_KeyDown({
  param($s, $e)
  if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Return) {
    $e.SuppressKeyPress = $true
    Stop-Edit $true
    return
  }
  if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Escape) {
    $e.SuppressKeyPress = $true
    Stop-Edit $false
  }
})
# Clicking another row, or the add box, commits what was typed rather than
# throwing it away.
$editBox.add_Leave({ Stop-Edit $true })

$addBox.add_Enter({
  # Keep the hint visible on focus and clear it on the first real keystroke --
  # an empty box with a blinking caret does not say what it is for.
  if ($addBox.Text -eq (Get-AddHint)) { $addBox.SelectionStart = 0; $addBox.SelectionLength = 0 }
  else { $addBox.ForeColor = $C.Text }
})
$addBox.add_KeyPress({
  if ($addBox.Text -eq (Get-AddHint)) {
    $addBox.Text = ''
    $addBox.ForeColor = $C.Text
  }
})
$addBox.add_Leave({
  if (-not $addBox.Text.Trim()) { Reset-AddBox }
})
$addBox.add_KeyDown({
  param($s, $e)
  if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Return) {
    $e.SuppressKeyPress = $true
    $value = $addBox.Text.Trim()
    $parent = $script:SubtaskParentId
    # Something new belongs on the list, so show the list it went onto.
    if ($value -and $value -ne (Get-AddHint) -and $script:View -ne 'list') { $script:View = 'list'; $script:ScrollY = 0 }
    if ($value -and $value -ne (Get-AddHint)) {
      $script:LastAddOk = $false
      Add-Priority $value $parent
      # Not saved (busy, full, or the file refused it): keep the words in the
      # box so nothing typed is lost; the note has already said why.
      if (-not $script:LastAddOk) { return }
    }
    $addBox.ForeColor = $C.Text
    $addBox.Text = ''
    # Stay in the same thread: adding one step usually means adding the next.
    return
  }
  if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Escape) {
    $e.SuppressKeyPress = $true
    # Esc backs out of the thread, then out of a side view, then clears what
    # was typed. It never hides the window -- this is a program that stays up.
    if ($script:SubtaskParentId) { Reset-AddBox; $popup.Invalidate(); return }
    if ($script:View -ne 'list') { Set-View 'list'; return }
    Reset-AddBox
    $popup.Invalidate()
  }
})

$popup.add_KeyDown({
  param($s, $e)
  if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Escape -and $script:View -ne 'list') {
    Set-View 'list'
    # Handled here, so the add box does not also clear what is typed in it.
    $e.Handled = $true
    $e.SuppressKeyPress = $true
  }
  # Alt+Left / Alt+Right step between today, tomorrow and later.
  if ($e.Alt -and ($e.KeyCode -eq [System.Windows.Forms.Keys]::Left -or $e.KeyCode -eq [System.Windows.Forms.Keys]::Right)) {
    Step-Day $(if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Right) { 1 } else { -1 })
    $e.Handled = $true
    $e.SuppressKeyPress = $true
  }
})

function Get-DayName([string]$day) {
  switch ($day) { 'tomorrow' { 'TOMORROW' } 'future' { 'LATER' } default { 'TODAY' } }
}

function Set-Day([string]$day) {
  if ($script:DayOrder -notcontains $day) { return }
  if ($script:EditId) { Stop-Edit $true }
  $script:Day = $day
  $script:View = 'list'
  $script:ScrollY = 0
  $script:HoverId = $null
  # The box is still showing its hint (nothing typed): swap it for this day's.
  $typed = ($addBox.Text -and $addBox.ForeColor -ne $C.Faint)
  $script:SubtaskParentId = $null
  if (-not $typed) { $addBox.Text = Get-AddHint; $addBox.ForeColor = $C.Faint }
  Refresh-Note
}

function Step-Day([int]$dir) {
  $at = [Array]::IndexOf($script:DayOrder, $script:Day) + $dir
  if ($at -lt 0 -or $at -ge $script:DayOrder.Count) { return }
  Set-Day $script:DayOrder[$at]
}

function Set-View([string]$view) {
  if ($script:EditId) { Stop-Edit $true }
  $script:View = $view
  $script:ScrollY = 0
  $script:HoverId = $null
  if ($view -eq 'finished') { $script:FiledRows = @(Read-Filed) }
  Refresh-Note
}

function Draw-Check($g, [int]$x, [int]$y, [bool]$done, [bool]$hot) {
  $box = New-Object System.Drawing.Rectangle($x, $y, $CHECK, $CHECK)
  if ($done) {
    $fill = New-Object System.Drawing.SolidBrush($C.Keep)
    $g.FillRectangle($fill, $box)
    $fill.Dispose()
    $tick = New-Object System.Drawing.Pen($C.Bg, 2)
    $tick.StartCap = [System.Drawing.Drawing2D.LineCap]::Round
    $tick.EndCap = [System.Drawing.Drawing2D.LineCap]::Round
    $g.DrawLine($tick, ($x + 4), ($y + 9), ($x + 7), ($y + 12))
    $g.DrawLine($tick, ($x + 7), ($y + 12), ($x + 13), ($y + 5))
    $tick.Dispose()
  } else {
    $col = if ($hot) { $C.Brand } else { $C.Border }
    $pen = New-Object System.Drawing.Pen($col, 1.5)
    $g.DrawRectangle($pen, $box)
    $pen.Dispose()
  }
}

# Held in a variable rather than written inline so a poster shot can run the very
# same drawing against a scaled Graphics. A marketing image of a redrawn
# lookalike would be a lie; this is the note itself, rendered larger.
$script:PaintNote = {
  param($s, $e)
  $g = $e.Graphics
  $g.Clear($C.Bg)
  $g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::ClearTypeGridFit
  $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
  $script:SleepHeadRect = $null

  $bText = New-Object System.Drawing.SolidBrush($C.Text)
  $bDim = New-Object System.Drawing.SolidBrush($C.Dim)
  $bFaint = New-Object System.Drawing.SolidBrush($C.Faint)
  $bBrand = New-Object System.Drawing.SolidBrush($C.Brand)
  $pen = New-Object System.Drawing.Pen($C.Border)
  [void]$g.DrawRectangle($pen, 0, 0, ($popup.ClientSize.Width - 1), ($popup.ClientSize.Height - 1))

  # Header: the inline lockup, never a badge. Brand first, always.
  # Measure the real glyph box -- Georgia's italic descender will sit on the hard
  # rule if the gap is guessed instead of measured.
  $y = $PAD
  $riahSize = $g.MeasureString('Riah', $F.Brand)
  $prodSize = $g.MeasureString('To-Do', $F.Product)
  $headH = Get-HeadHeight $g
  [void]$g.DrawString('Riah', $F.Brand, $bBrand, $PAD, $y)
  # Sit the product name on the wordmark's baseline rather than its box top.
  [void]$g.DrawString('To-Do', $F.Product, $bText,
    ($PAD + $riahSize.Width - 4), ($y + $riahSize.Height - $prodSize.Height - 1))

  # Top right: the ... menu, a minimize dash, and x (also minimize). Same box
  # size, same centre line, drawn as shapes so they match. The dash is there so
  # minimizing looks like it does on any window (owner, 2026-12-10: "needs a
  # minimize button"). "Clear completed tasks" lives only in the ... menu, not
  # as a button of its own (owner, 2026-12-08).
  $btnY = $y + [int](($headH - 22) / 2) - 1
  $script:CloseRect = New-Object System.Drawing.Rectangle(($script:WinW - $PAD - 20), $btnY, 22, 22)
  # Left to right: - ... x. The menu sits by the x, the dash furthest out.
  $script:MenuRect = New-Object System.Drawing.Rectangle(($script:CloseRect.X - 26), $btnY, 22, 22)
  $script:MinRect = New-Object System.Drawing.Rectangle(($script:MenuRect.X - 26), $btnY, 22, 22)
  $script:ClearRect = $null
  $menuCol = if ($script:HoverMenu) { $C.Brand } else { $C.Dim }
  Draw-Glyph $g 'dots' $script:MenuRect $menuCol $C.Bg
  $minCol = if ($script:HoverMin) { $C.Brand } else { $C.Dim }
  Draw-Glyph $g 'min' $script:MinRect $minCol $C.Bg
  $closeCol = if ($script:HoverClose) { $C.Hot } else { $C.Dim }
  Draw-Glyph $g 'kill' $script:CloseRect $closeCol $C.Bg

  $y += $headH
  $hard = New-Object System.Drawing.Pen($C.Hard, 2)
  [void]$g.DrawLine($hard, $PAD, $y, ($script:WinW - $PAD), $y)
  $hard.Dispose()

  # Tally: what is LEFT is the number that matters.
  $y += 8
  $items = @($script:List.items)
  $left = Get-Remaining
  $todayCount = Get-TodayCount
  $done = $todayCount - $left
  $script:BackListRect = $null
  $script:DayPrevRect = $null
  $script:DayNextRect = $null
  if ($script:View -ne 'list' -and -not $script:ListUnreadable) {
    # A side view says what it is, and the way back sits right where the count
    # usually is -- at the top, not at the bottom of the note.
    $viewName = if ($script:View -eq 'sleeping') { 'SLEEPING' } else { 'FINISHED' }
    $viewN = if ($script:View -eq 'sleeping') { Get-SleepingCount } else { @($script:FiledRows).Count }
    $backTxt = '<  BACK TO LIST'
    $backSz = $g.MeasureString($backTxt, $F.Meta)
    $script:BackListRect = New-Object System.Drawing.Rectangle(($PAD - 4), ($y), ([int]$backSz.Width + 10), 24)
    $backCol = if ($script:HoverBackList) { $C.Brand } else { $C.Dim }
    $bBackList = New-Object System.Drawing.SolidBrush($backCol)
    [void]$g.DrawString($backTxt, $F.Meta, $bBackList, $PAD, ($y + 6))
    $bBackList.Dispose()
    $nameTxt = $viewName + '  ' + $viewN
    $nameW = $g.MeasureString($nameTxt, $F.Meta).Width
    [void]$g.DrawString($nameTxt, $F.Meta, $bFaint, ($script:WinW - $PAD - $nameW), ($y + 6))
  } elseif ($script:ListUnreadable) {
    # Never draw a convincing empty list over a file we could not read.
    $bBad = New-Object System.Drawing.SolidBrush($C.Hot)
    [void]$g.DrawString('LIST FILE UNREADABLE', $F.Meta, $bBad, $PAD, ($y + 4))
    [void]$g.DrawString('Nothing was changed. Your file is', $F.Row, $bText, $PAD, ($y + 22))
    [void]$g.DrawString('untouched - open the folder to fix it.', $F.Row, $bText, $PAD, ($y + 40))
    $bBad.Dispose()
  } else {
    # The day switcher, right end of the count line:  <  TODAY  >
    $dayIdx = [Array]::IndexOf($script:DayOrder, $script:Day)
    $dayName = Get-DayName $script:Day
    $dayW = [int][Math]::Ceiling($g.MeasureString($dayName, $F.Meta).Width)
    $script:DayNextRect = New-Object System.Drawing.Rectangle(($script:WinW - $PAD - 20), ($y + 2), 22, 22)
    $dayX = $script:DayNextRect.X - $dayW - 2
    $script:DayPrevRect = New-Object System.Drawing.Rectangle(($dayX - 24), ($y + 2), 22, 22)
    $canPrev = ($dayIdx -gt 0)
    $canNext = ($dayIdx -lt ($script:DayOrder.Count - 1))
    $prevCol = if (-not $canPrev) { $C.Border } elseif ($script:HoverDayPrev) { $C.Brand } else { $C.Dim }
    $nextCol = if (-not $canNext) { $C.Border } elseif ($script:HoverDayNext) { $C.Brand } else { $C.Dim }
    Draw-Glyph $g 'prev' $script:DayPrevRect $prevCol $C.Bg
    Draw-Glyph $g 'next' $script:DayNextRect $nextCol $C.Bg
    # Pink once you are off today, so planning ahead never looks like today.
    $dayCol = if ($script:Day -eq 'today') { $C.Dim } else { $C.Brand }
    $bDay = New-Object System.Drawing.SolidBrush($dayCol)
    [void]$g.DrawString($dayName, $F.Meta, $bDay, [single]$dayX, [single]($y + 6))
    $bDay.Dispose()
    $roomRight = $script:DayPrevRect.X - 6

    if ($todayCount -eq 0) {
      $none = switch ($script:Day) { 'tomorrow' { 'NOTHING FOR TOMORROW YET' } 'future' { 'NOTHING FOR LATER YET' } default { 'NOTHING CHOSEN YET' } }
      if ($g.MeasureString($none, $F.Meta).Width -gt ($roomRight - $PAD)) { $none = 'NOTHING YET' }
      [void]$g.DrawString($none, $F.Meta, $bFaint, [single]$PAD, [single]($y + 6))
    } else {
      $allClear = ($left -eq 0 -and ($script:Day -ne 'today' -or (Get-SleepingCount) -eq 0))
      $countCol = if ($allClear) { $C.Keep } else { $C.Text }
      $bCount = New-Object System.Drawing.SolidBrush($countCol)
      $countTxt = [string]$left
      [void]$g.DrawString($countTxt, $F.Count, $bCount, $PAD, ($y - 4))
      $cw = $g.MeasureString($countTxt, $F.Count).Width
      $tailX = $PAD + $cw + 2
      $tails = if ($allClear) { @(('ALL CLEAR - ' + $done + ' DONE'), 'ALL CLEAR', '') }
        else { @(('LEFT OF ' + $todayCount + ' - ' + $done + ' DONE'), ('LEFT - ' + $done + ' DONE'), 'LEFT', '') }
      # The longest wording that still clears the day switcher.
      $tail = ''
      foreach ($t in $tails) {
        if (($tailX + $g.MeasureString($t, $F.Meta).Width) -le $roomRight) { $tail = $t; break }
      }
      if ($tail) { [void]$g.DrawString($tail, $F.Meta, $bFaint, [single]$tailX, [single]($y + 6)) }
      $bCount.Dispose()
    }
  }

  # Rows
  [void](Measure-Rows $g)
  # Everything from here to the scrollbar is clipped to the row strip, so a
  # scrolled row cannot paint over the header or the add box.
  $oldClip = $g.Clip
  $g.SetClip((New-Object System.Drawing.Rectangle(
    1, $script:ViewTop, ($popup.ClientSize.Width - 2), ($script:ViewBottom - $script:ViewTop))))
  foreach ($r in $script:Rows) {
    $item = $r.item
    # The group heading, drawn once above the first task of its section.
    if ($r.header) {
      if ($r.filed) { $labelText = [string]$r.header }
      else {
        $labelText = switch ($r.header) {
          'tomorrow' { 'TOMORROW' }
          'future'   { 'LATER' }
          'sleeping' { 'SLEEPING' }
          default    { 'TODAY' }
        }
      }
      $hy = $r.y - $SECTION_H + 6
      if ($r.header -eq 'sleeping') {
        $script:SleepHeadRect = New-Object System.Drawing.Rectangle(
          $PAD, ($hy - 4), ($script:WinW - 2 * $PAD), ($SECTION_H + 2))
      }
      $headCol = if ($r.header -eq 'sleeping' -and $script:HoverSleepHead) { $C.Brand } else { $C.Faint }
      $bSec = New-Object System.Drawing.SolidBrush($headCol)
      [void]$g.DrawString($labelText, $F.Meta, $bSec, $PAD, $hy)
      $secW = $g.MeasureString($labelText, $F.Meta).Width
      $secPen = New-Object System.Drawing.Pen($C.Border)
      $lineY = $hy + 7
      [void]$g.DrawLine($secPen, ($PAD + $secW + 8), $lineY, ($script:WinW - $PAD), $lineY)
      $secPen.Dispose()
      $bSec.Dispose()
    }
    $hover = ($script:HoverId -eq $r.id)
    $editing = ($script:EditId -eq $r.id)
    $dragging = ($script:RowDragId -eq $r.id -and $script:RowDragArmed)
    $left = Get-RowLeft $r
    $textW = Get-TextWidth ([int]$r.depth)
    if ($textW -lt 60) { $textW = 60 }

    if (($hover -or $editing) -and -not $dragging) {
      $rowBg = New-Object System.Drawing.SolidBrush($C.Row)
      $g.FillRectangle($rowBg, ($left - 4), $r.y, ($script:WinW - $left - $PAD + 8), $r.h)
      $rowBg.Dispose()
    }
    if ($editing) {
      $edge = New-Object System.Drawing.Pen($C.Brand)
      $g.DrawRectangle($edge, ($left - 4), $r.y, ($script:WinW - $left - $PAD + 7), ($r.h - 1))
      $edge.Dispose()
    }
    # The thread line: a subtask is visibly hanging off the task above it.
    if ($r.depth -gt 0) {
      $thread = New-Object System.Drawing.Pen($C.Border)
      $mid = $r.y + [int]($r.h / 2)
      $stem = $PAD + (Get-Indent ([int]$r.depth - 1)) + 9
      [void]$g.DrawLine($thread, $stem, $r.y, $stem, $mid)
      [void]$g.DrawLine($thread, $stem, $mid, ($left - 5), $mid)
      $thread.Dispose()
    }

    Draw-Check $g $left ($r.y + [int](($r.h - $CHECK) / 2)) ([bool]$item.completed) ($hover -and $script:HoverCheck)
    # While a row is being edited its text lives in the edit box on top of it.
    if (-not $editing) {
      $font = if ($item.completed) { $F.RowDone } else { $F.Row }
      $brush = if ($item.completed) { $bFaint } else { $bText }
      if ($dragging) { $brush = $bDim }
      $box = New-Object System.Drawing.RectangleF(
        ($left + $CHECK + $CHECK_GAP), ($r.y + 6), $textW, ($r.h - 10))
      [void]$g.DrawString([string]$item.label, $font, $brush, $box)
    }
    $asleep = [bool]$item.slept
    $showWake = ($asleep -and [int]$r.depth -eq 0 -and -not $editing -and -not $dragging)
    if ($showWake) {
      $wakeRect = Get-WakeRect $r
      $wakeCol = $C.Brand
      $bWake = New-Object System.Drawing.SolidBrush($wakeCol)
      Draw-Centered $g 'WAKE' $F.Meta $bWake $wakeRect
      $bWake.Dispose()
    }
    $under = if (($hover -or $editing) -and -not $dragging) { $C.Row } else { $C.Bg }
    $isPinned = ([bool]$item.pinned -and [int]$r.depth -eq 0 -and -not $r.filed)
    # The pin shows only while the row is hovered, pink if pinned (owner,
    # 2026-12-08: no pink pins sitting on the list). A pinned task still leads
    # its group, which is how the list shows it.
    if ($isPinned -and $hover -and -not $editing -and -not $dragging -and -not $asleep) {
      $pinCol = if ($hover -and $script:HoverPin) { $C.Text } else { $C.Brand }
      Draw-Glyph $g 'pin' (Get-ActionRect $r 'pin') $pinCol $under
    }
    if ($hover -and -not $editing -and -not $dragging -and -not $r.filed) {
      # pin / sleep / + / x share equal boxes and one vertical centre. Sleeping
      # rows drop all but x -- WAKE is already on the row.
      if (-not $asleep) {
        if ([int]$r.depth -eq 0 -and -not $isPinned) {
          $pinCol = if ($script:HoverPin) { $C.Brand } else { $C.Faint }
          Draw-Glyph $g 'pin' (Get-ActionRect $r 'pin') $pinCol $under
        }
        $zCol = if ($script:HoverSleep) { $C.Brand } else { $C.Faint }
        Draw-Glyph $g 'sleep' (Get-ActionRect $r 'sleep') $zCol $under
        if ([int]$r.depth -lt $script:MaxDepth) {
          $plusCol = if ($script:HoverPlus) { $C.Brand } else { $C.Faint }
          Draw-Glyph $g 'plus' (Get-ActionRect $r 'plus') $plusCol $under
        }
      } elseif (-not $showWake) {
        $zCol = if ($script:HoverSleep) { $C.Brand } else { $C.Faint }
        Draw-Glyph $g 'sleep' (Get-ActionRect $r 'sleep') $zCol $under
      }
      $killCol = if ($script:HoverKill) { $C.Hot } else { $C.Faint }
      Draw-Glyph $g 'kill' (Get-ActionRect $r 'kill') $killCol $under
    }
  }

  # The row you are holding, lifted and following the pointer. A drop line alone
  # tells you where it will land but not that you are carrying anything.
  # The row should feel like it drags with you.
  if ($script:RowDragId -and $script:RowDragArmed) {
    $held = $null
    foreach ($r in $script:Rows) { if ($r.id -eq $script:RowDragId) { $held = $r; break } }
    if ($null -ne $held) {
      $gy = $script:RowDragY - [int]($held.h / 2)
      $gx = $PAD - 4
      $gw = $script:WinW - (2 * $PAD) + 8
      $ghostBg = New-Object System.Drawing.SolidBrush($C.Raised)
      $g.FillRectangle($ghostBg, $gx, $gy, $gw, $held.h)
      $ghostBg.Dispose()
      $ghostPen = New-Object System.Drawing.Pen($C.Brand)
      $g.DrawRectangle($ghostPen, $gx, $gy, ($gw - 1), ($held.h - 1))
      $ghostPen.Dispose()
      $gLeft = $gx + 8 + (Get-Indent ([int]$held.depth))
      Draw-Check $g $gLeft ($gy + [int](($held.h - $CHECK) / 2)) ([bool]$held.item.completed) $false
      $gFont = if ($held.item.completed) { $F.RowDone } else { $F.Row }
      $gBox = New-Object System.Drawing.RectangleF(
        ($gLeft + $CHECK + $CHECK_GAP), ($gy + 6),
        ($gw - ($gLeft - $gx) - $CHECK - $CHECK_GAP - 10), ($held.h - 10))
      [void]$g.DrawString([string]$held.item.label, $gFont, $bText, $gBox)
    }
  }

  # Where a dragged row would land.
  if ($script:RowDragId -and ($script:DropBeforeId -or $script:DropAtEnd)) {
    $lineY = $null
    $lineLeft = $PAD
    foreach ($r in $script:Rows) {
      if ($r.id -eq $script:DropBeforeId) {
        $lineY = $r.y - 2
        $lineLeft = Get-RowLeft $r
        break
      }
    }
    if ($null -eq $lineY -and $script:DropAfterId) {
      foreach ($r in $script:Rows) {
        if ($r.id -eq $script:DropAfterId) {
          # After the last sibling means after its whole thread, or the line
          # would appear above work that belongs to it.
          $bottom = $r.y + $r.h
          foreach ($k in $script:Rows) {
            if ($k.y -gt $r.y -and $k.depth -gt $r.depth) { $bottom = $k.y + $k.h } elseif ($k.y -gt $r.y) { break }
          }
          $lineY = $bottom + 1
          $lineLeft = Get-RowLeft $r
          break
        }
      }
    }
    if ($null -ne $lineY) {
      $dropPen = New-Object System.Drawing.Pen($C.Brand, 2)
      [void]$g.DrawLine($dropPen, $lineLeft, $lineY, ($script:WinW - $PAD), $lineY)
      $dropPen.Dispose()
    }
  }

  $g.Clip = $oldClip
  $oldClip.Dispose()

  # Sleeping tasks no longer have a bar down here; they open from the ... menu.
  $script:SleepRect = $null
  if ($script:View -eq 'finished' -and @($script:Rows).Count -eq 0) {
    [void]$g.DrawString('NOTHING CLEARED YET', $F.Meta, $bFaint, $PAD, ($script:ViewTop + 8))
  }

  # The scrollbar, drawn only when there is more list than room. Thin, on the
  # right edge of the row strip, and draggable.
  $script:BarRect = $null
  $script:BarThumb = $null
  $maxScroll = Get-MaxScroll
  if ($maxScroll -gt 0) {
    $viewH = $script:ViewBottom - $script:ViewTop
    $barX = $script:WinW - $PAD + 4
    $script:BarRect = New-Object System.Drawing.Rectangle($barX, $script:ViewTop, 5, $viewH)
    $bTrack = New-Object System.Drawing.SolidBrush($C.Raised)
    $g.FillRectangle($bTrack, $script:BarRect)
    $bTrack.Dispose()
    $thumbH = [int]([Math]::Max(28, $viewH * $viewH / $script:ContentBottom))
    if ($thumbH -gt $viewH) { $thumbH = $viewH }
    $thumbY = $script:ViewTop + [int](($viewH - $thumbH) * $script:ScrollY / $maxScroll)
    $script:BarThumb = New-Object System.Drawing.Rectangle($barX, $thumbY, 5, $thumbH)
    $bThumb = New-Object System.Drawing.SolidBrush($C.Border)
    $g.FillRectangle($bThumb, $script:BarThumb)
    $bThumb.Dispose()
  }

  # Empty means empty. The box below already says "Add a priority"; saying it
  # twice in a fuller sentence was overexplaining.

  # Add box chrome (the real TextBox sits inside this rectangle)
  Layout-AddBox
  if ($script:AddRect) {
    $addBg = New-Object System.Drawing.SolidBrush($C.Raised)
    $g.FillRectangle($addBg, $script:AddRect)
    $addBg.Dispose()
    $addPen = New-Object System.Drawing.Pen($(if ($script:SubtaskParentId) { $C.Brand } else { $C.Border }))
    $g.DrawRectangle($addPen, $script:AddRect)
    $addPen.Dispose()
  }
  # The way back to the top level, always visible while inside a thread.
  if ($script:BackRect) {
    $backCol = if ($script:HoverBack) { $C.Hot } else { $C.Faint }
    $bBack = New-Object System.Drawing.SolidBrush($backCol)
    [void]$g.DrawString('x', $F.Kill, $bBack, ($script:BackRect.X + 3), ($script:BackRect.Y - 1))
    $bBack.Dispose()
  }

  # No standing hint line -- the explanation at the bottom was deliberately cut.
  # The only thing that appears down here is a refusal, and only while it matters.
  if ($script:Flash -and (Get-Date) -lt $script:FlashUntil) {
    $flashBrush = New-Object System.Drawing.SolidBrush($C.Hot)
    [void]$g.DrawString($script:Flash, $F.Meta, $flashBrush,
      ($PAD + 2), ($script:AddRect.Y - 15))
    $flashBrush.Dispose()
  }

  # Resize grip, so "you can drag this bigger" is visible rather than folklore.
  $gripCol = New-Object System.Drawing.SolidBrush($C.Border)
  $gx = $popup.ClientSize.Width - 5
  $gy = $popup.ClientSize.Height - 5
  for ($i = 0; $i -lt 3; $i++) {
    for ($j = 0; $j -lt (3 - $i); $j++) {
      $g.FillRectangle($gripCol, ($gx - ($i * 4)), ($gy - ($j * 4)), 2, 2)
    }
  }
  $gripCol.Dispose()

  $bText.Dispose(); $bDim.Dispose(); $bFaint.Dispose(); $bBrand.Dispose(); $pen.Dispose()
}
$popup.add_Paint({
  param($s, $e)
  try {
    & $script:PaintNote $s $e
    $script:PaintError = $null
  } catch {
    $script:PaintError = $_.Exception.Message
    Write-TrayLog ('paint_fail ' + $_.Exception.Message)
  }
})

function Get-NotePoster([int]$scale) {
  # The note drawn at a multiple of its size: same code, scaled Graphics, so the
  # text is rasterised at the larger size instead of being blown up afterwards.
  $w = $popup.ClientSize.Width
  $h = $popup.ClientSize.Height
  $bmp = New-Object System.Drawing.Bitmap(($w * $scale), ($h * $scale))
  # Do NOT also raise the bitmap's DPI. Point-sized fonts are converted using
  # it, so with the transform as well every string came out at scale-squared,
  # wrapped early, and the list ran off the bottom of its own window.
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.ScaleTransform($scale, $scale)
  # ClearType assumes it is drawing on a real window; on a bitmap it fringes the
  # letters with colour. Greyscale antialiasing is what a screenshot should look
  # like at this size.
  $g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::AntiAliasGridFit
  $ev = New-Object System.Windows.Forms.PaintEventArgs($g, (New-Object System.Drawing.Rectangle(0, 0, $w, $h)))
  & $script:PaintNote $popup $ev
  # The add box is a real TextBox sitting on top of the form, so the paint code
  # draws its frame but never its words. Put them back.
  if ($script:AddRect) {
    $bHint = New-Object System.Drawing.SolidBrush($C.Faint)
    [void]$g.DrawString((Get-AddHint), $F.Row, $bHint, ($PAD + 8), ($script:AddRect.Y + 9))
    $bHint.Dispose()
  }
  $g.Dispose()
  return $bmp
}

function Get-RowAt([System.Drawing.Point]$client) {
  # A row scrolled under the header or below the add box is not there to click,
  # however much of it the maths says overlaps the pointer.
  if ($client.Y -lt $script:ViewTop -or $client.Y -ge $script:ViewBottom) { return $null }
  foreach ($r in $script:Rows) {
    if ($client.Y -ge $r.y -and $client.Y -lt ($r.y + $r.h)) { return $r }
  }
  return $null
}

function Move-ScrollThumb([int]$y) {
  if ($null -eq $script:BarRect -or $null -eq $script:BarThumb) { return }
  $travel = $script:BarRect.Height - $script:BarThumb.Height
  if ($travel -le 0) { return }
  $rel = $y - $script:BarDragOffset - $script:BarRect.Y
  Set-Scroll ([int]((Get-MaxScroll) * $rel / $travel))
}

function Get-MaxScroll {
  $max = $script:ContentBottom - $script:ViewBottom
  if ($max -lt 0) { return 0 }
  return $max
}

function Set-Scroll([int]$value) {
  $max = Get-MaxScroll
  $next = $value
  if ($next -gt $max) { $next = $max }
  if ($next -lt 0) { $next = 0 }
  if ($next -eq $script:ScrollY) { return }
  $script:ScrollY = $next
  # An edit box floats above a row; scrolling would leave it stranded.
  if ($script:EditId) { Stop-Edit $true }
  $popup.Invalidate()
}

function Test-InCheck([System.Drawing.Point]$pt, $row) {
  # The tick box, generously padded. Everything else on the row is the words.
  if ($null -eq $row -or $row.filed) { return $false }
  $left = Get-RowLeft $row
  return ($pt.X -ge ($left - 4) -and $pt.X -lt ($left + $CHECK + 6))
}

function Test-InKill([System.Drawing.Point]$pt, $row) {
  if ($null -eq $row -or $row.filed) { return $false }
  return (Get-ActionRect $row 'kill').Contains($pt)
}

function Test-InPlus([System.Drawing.Point]$pt, $row) {
  # Any row can start a sub-thread, right down to the depth limit.
  if ($null -eq $row -or $row.filed -or [int]$row.depth -ge $script:MaxDepth) { return $false }
  if ([bool]$row.item.slept) { return $false }
  return (Get-ActionRect $row 'plus').Contains($pt)
}

function Test-InPin([System.Drawing.Point]$pt, $row) {
  # Only a task can be pinned, and not while it is asleep.
  if ($null -eq $row -or $row.filed -or [int]$row.depth -ne 0 -or [bool]$row.item.slept) { return $false }
  return (Get-ActionRect $row 'pin').Contains($pt)
}

function Test-InSleep([System.Drawing.Point]$pt, $row) {
  if ($null -eq $row -or $row.filed) { return $false }
  if ([bool]$row.item.slept -and [int]$row.depth -eq 0) {
    return (Get-WakeRect $row).Contains($pt)
  }
  return (Get-ActionRect $row 'sleep').Contains($pt)
}

function Get-DropTarget([System.Drawing.Point]$pt) {
  # Which row the dragged one would land above. Past the last one means the end.
  #
  # A row reorders among ITS OWN SIBLINGS -- tasks among tasks, and a step among
  # the steps of the same task -- a sub-thread reorders within itself. Dragging a
  # step out of its thread is a re-parent, which is a different gesture.
  $script:DropBeforeId = $null
  $script:DropAtEnd = $false
  $script:DropAfterId = $null
  if (@($script:Rows).Count -eq 0 -or -not $script:RowDragId) { return }

  $dragged = $null
  foreach ($r in $script:Rows) { if ($r.id -eq $script:RowDragId) { $dragged = $r; break } }
  if ($null -eq $dragged) { return }
  $parentId = $dragged.item.parentId

  $movingIds = @{}
  $movingIds[[string]$script:RowDragId] = $true
  foreach ($kid in @(Get-Descendants $script:RowDragId)) { $movingIds[[string]$kid.id] = $true }

  $siblings = New-Object System.Collections.ArrayList
  foreach ($r in $script:Rows) {
    if ($movingIds.ContainsKey([string]$r.id)) { continue }
    # Same parent means same level of the same thread. $null -eq $null covers the
    # top level without a special case.
    if ([string]$r.item.parentId -ne [string]$parentId) { continue }
    [void]$siblings.Add($r)
  }
  if ($siblings.Count -eq 0) { return }

  foreach ($r in $siblings) {
    if ($pt.Y -lt ($r.y + [int]($r.h / 2))) { $script:DropBeforeId = $r.id; return }
  }
  # Past the last sibling: land after it, which for a nested row is NOT the end
  # of the whole list.
  $script:DropAfterId = $siblings[$siblings.Count - 1].id
  $script:DropAtEnd = $true
}

function Get-ResizeEdge([System.Drawing.Point]$pt) {
  # Which border is under the pointer, if any. Corners win over sides.
  $w = $popup.ClientSize.Width
  $h = $popup.ClientSize.Height
  $left = ($pt.X -le $GRIP)
  $right = ($pt.X -ge ($w - $GRIP))
  $top = ($pt.Y -le $GRIP)
  $bottom = ($pt.Y -ge ($h - $GRIP))
  $nearL = ($pt.X -le $CORNER)
  $nearR = ($pt.X -ge ($w - $CORNER))
  $nearT = ($pt.Y -le $CORNER)
  $nearB = ($pt.Y -ge ($h - $CORNER))
  if (($right -and $nearB) -or ($bottom -and $nearR)) { return 'se' }
  if (($left -and $nearB) -or ($bottom -and $nearL)) { return 'sw' }
  if (($right -and $nearT) -or ($top -and $nearR)) { return 'ne' }
  if (($left -and $nearT) -or ($top -and $nearL)) { return 'nw' }
  if ($right) { return 'e' }
  if ($left) { return 'w' }
  if ($bottom) { return 's' }
  if ($top) { return 'n' }
  return ''
}

function Get-CursorForEdge([string]$edge) {
  switch ($edge) {
    'e'  { return [System.Windows.Forms.Cursors]::SizeWE }
    'w'  { return [System.Windows.Forms.Cursors]::SizeWE }
    'n'  { return [System.Windows.Forms.Cursors]::SizeNS }
    's'  { return [System.Windows.Forms.Cursors]::SizeNS }
    'se' { return [System.Windows.Forms.Cursors]::SizeNWSE }
    'nw' { return [System.Windows.Forms.Cursors]::SizeNWSE }
    'ne' { return [System.Windows.Forms.Cursors]::SizeNESW }
    'sw' { return [System.Windows.Forms.Cursors]::SizeNESW }
  }
  return [System.Windows.Forms.Cursors]::Default
}

$popup.add_MouseDown({
  param($s, $e)
  if ($e.Button -ne [System.Windows.Forms.MouseButtons]::Left) { return }
  $pt = New-Object System.Drawing.Point($e.X, $e.Y)
  $edge = Get-ResizeEdge $pt
  if ($edge) {
    $script:Resizing = $true
    $script:ResizeEdge = $edge
    # Grabbing a top or bottom edge is choosing a height. From here on the note
    # keeps it instead of growing back to fit the list.
    if ($edge -match 'n|s') { $script:UserHSet = $true }
    $script:DragStart = [System.Windows.Forms.Cursor]::Position
    $script:DragOrigin = New-Object System.Drawing.Rectangle(
      $popup.Left, $popup.Top, $popup.Width, $popup.Height)
    return
  }
  # The scrollbar takes the click before any row does.
  if ($null -ne $script:BarRect) {
    $barHit = New-Object System.Drawing.Rectangle(
      ($script:BarRect.X - 7), $script:BarRect.Y, ($script:BarRect.Width + 10), $script:BarRect.Height)
    if ($barHit.Contains($pt)) {
      if ($null -ne $script:BarThumb -and $pt.Y -ge $script:BarThumb.Y `
          -and $pt.Y -lt ($script:BarThumb.Y + $script:BarThumb.Height)) {
        # Grab it where you took hold of it, so the thumb does not jump.
        $script:BarDragOffset = $pt.Y - $script:BarThumb.Y
      } else {
        $script:BarDragOffset = [int]($script:BarThumb.Height / 2)
      }
      $script:BarDragging = $true
      Move-ScrollThumb $pt.Y
      return
    }
  }
  # The header buttons and the way back are clicks, never a window drag.
  foreach ($hit in @($script:ClearRect, $script:MenuRect, $script:MinRect, $script:CloseRect, $script:BackListRect, $script:DayPrevRect, $script:DayNextRect)) {
    if ($null -ne $hit -and $hit.Contains($pt)) { return }
  }
  $row = Get-RowAt $pt
  if ($null -ne $row) {
    # Arm a row drag. It only becomes a reorder once the pointer actually moves,
    # so a plain click still ticks or edits. Finished rows are a record: no drag.
    # Nor an every-day task shown on Tomorrow: it lives on Today.
    if ($row.filed -or $row.item.preview) { return }
    if (-not (Test-InKill $pt $row) -and -not (Test-InPlus $pt $row) -and -not (Test-InSleep $pt $row) -and -not (Test-InPin $pt $row) -and $script:EditId -ne $row.id) {
      $script:RowDragId = $row.id
      $script:RowDragArmed = $false
      $script:RowDragFrom = [System.Windows.Forms.Cursor]::Position
    }
    return
  }
  # Anywhere that is not a row and not the add box is a handle: grab it and move
  # the note wherever you want it, the way the meters box moves.
  if ($script:AddRect -and $script:AddRect.Contains($pt)) { return }
  if ($script:BackRect -and $script:BackRect.Contains($pt)) { return }
  if ($script:SleepRect -and $script:SleepRect.Contains($pt)) { return }
  if ($script:SleepHeadRect -and $script:SleepHeadRect.Contains($pt)) { return }
  $script:Dragging = $true
  $script:Moved = $false
  $script:DragStart = [System.Windows.Forms.Cursor]::Position
  $script:DragOrigin = New-Object System.Drawing.Rectangle(
    $popup.Left, $popup.Top, $popup.Width, $popup.Height)
})

$popup.add_MouseMove({
  param($s, $e)
  $pt = New-Object System.Drawing.Point($e.X, $e.Y)

  if ($script:Resizing) {
    $cur = [System.Windows.Forms.Cursor]::Position
    $dx = $cur.X - $script:DragStart.X
    $dy = $cur.Y - $script:DragStart.Y
    $o = $script:DragOrigin
    $x = $o.X; $y = $o.Y; $w = $o.Width; $h = $o.Height
    if ($script:ResizeEdge -match 'e') { $w = $o.Width + $dx }
    if ($script:ResizeEdge -match 'w') { $w = $o.Width - $dx; $x = $o.X + $dx }
    if ($script:ResizeEdge -match 's') { $h = $o.Height + $dy }
    if ($script:ResizeEdge -match 'n') { $h = $o.Height - $dy; $y = $o.Y + $dy }
    if ($w -lt $MIN_W) { if ($script:ResizeEdge -match 'w') { $x = $o.X + $o.Width - $MIN_W }; $w = $MIN_W }
    if ($w -gt $MAX_W) { if ($script:ResizeEdge -match 'w') { $x = $o.X + $o.Width - $MAX_W }; $w = $MAX_W }
    $floor = Get-ChromeFloor
    if ($h -lt $floor) { if ($script:ResizeEdge -match 'n') { $y = $o.Y + $o.Height - $floor }; $h = $floor }
    $script:WinW = $w
    $script:HeadH = $null
    $popup.SetBounds($x, $y, $w, $h)
    Layout-AddBox
    $popup.Invalidate()
    return
  }

  if ($script:BarDragging) { Move-ScrollThumb $pt.Y; return }

  if ($script:Dragging) {
    $cur = [System.Windows.Forms.Cursor]::Position
    $dx = $cur.X - $script:DragStart.X
    $dy = $cur.Y - $script:DragStart.Y
    if (-not $script:Moved -and [Math]::Abs($dx) -lt 4 -and [Math]::Abs($dy) -lt 4) { return }
    $script:Moved = $true
    $popup.SetBounds(($script:DragOrigin.X + $dx), ($script:DragOrigin.Y + $dy),
      $popup.Width, $popup.Height)
    return
  }

  if ($script:RowDragId) {
    $cur = [System.Windows.Forms.Cursor]::Position
    $dy = $cur.Y - $script:RowDragFrom.Y
    $dx = $cur.X - $script:RowDragFrom.X
    if (-not $script:RowDragArmed) {
      if ([Math]::Abs($dy) -lt $ROW_DRAG_SLOP -and [Math]::Abs($dx) -lt $ROW_DRAG_SLOP) { return }
      $script:RowDragArmed = $true
      if ($script:EditId) { Stop-Edit $true }
    }
    Get-DropTarget $pt
    # Over a day arrow, the drop means "move it to that day", not a reorder.
    $dayAt = [Array]::IndexOf($script:DayOrder, $script:Day)
    $onPrev = ($script:DayPrevRect -and $dayAt -gt 0 -and $script:DayPrevRect.Contains($pt))
    $onNext = ($script:DayNextRect -and $dayAt -lt ($script:DayOrder.Count - 1) -and $script:DayNextRect.Contains($pt))
    if ($onPrev -or $onNext) { $script:DropBeforeId = $null; $script:DropAtEnd = $false; $script:DropAfterId = $null }
    $script:HoverDayPrev = $onPrev
    $script:HoverDayNext = $onNext
    if ($onPrev -or $onNext) {
      $toDay = $script:DayOrder[$dayAt + $(if ($onNext) { 1 } else { -1 })]
      Set-HoverTip ('Drop to move it to ' + (Get-DayName $toDay).ToLower()) $pt.X $pt.Y
    } else { Set-HoverTip '' }
    $script:RowDragY = $pt.Y
    $popup.Cursor = if ($onPrev -or $onNext) { [System.Windows.Forms.Cursors]::Hand } else { [System.Windows.Forms.Cursors]::SizeNS }
    $popup.Invalidate()
    return
  }

  $edge = Get-ResizeEdge $pt
  $row = Get-RowAt $pt
  $id = $null
  if ($null -ne $row -and -not $row.filed) { $id = $row.id }
  $inCheck = Test-InCheck $pt $row
  $overKill = ($null -ne $row -and (Test-InKill $pt $row))
  $overPlus = (Test-InPlus $pt $row)
  $overSleep = (Test-InSleep $pt $row)
  $overPin = (Test-InPin $pt $row)
  $overClose = ($script:CloseRect -and $script:CloseRect.Contains($pt))
  $overMenu = ($script:MenuRect -and $script:MenuRect.Contains($pt))
  $overMin = ($script:MinRect -and $script:MinRect.Contains($pt))
  $overClear = ($script:ClearRect -and $script:ClearRect.Contains($pt))
  $overBackList = ($script:BackListRect -and $script:BackListRect.Contains($pt))
  $dayAt = [Array]::IndexOf($script:DayOrder, $script:Day)
  $overDayPrev = ($script:DayPrevRect -and $dayAt -gt 0 -and $script:DayPrevRect.Contains($pt))
  $overDayNext = ($script:DayNextRect -and $dayAt -lt ($script:DayOrder.Count - 1) -and $script:DayNextRect.Contains($pt))
  $overBack = ($script:BackRect -and $script:BackRect.Contains($pt))
  $overSleepBar = $false
  $overSleepHead = $false
  if ($id -ne $script:HoverId -or $overKill -ne $script:HoverKill -or
      $overClose -ne $script:HoverClose -or $inCheck -ne $script:HoverCheck -or
      $overPlus -ne $script:HoverPlus -or $overBack -ne $script:HoverBack -or
      $overSleep -ne $script:HoverSleep -or $overPin -ne $script:HoverPin -or
      $overMenu -ne $script:HoverMenu -or $overMin -ne $script:HoverMin -or $overClear -ne $script:HoverClear -or
      $overBackList -ne $script:HoverBackList -or
      $overDayPrev -ne $script:HoverDayPrev -or $overDayNext -ne $script:HoverDayNext) {
    $script:HoverId = $id
    $script:HoverKill = $overKill
    $script:HoverClose = $overClose
    $script:HoverCheck = $inCheck
    $script:HoverPlus = $overPlus
    $script:HoverBack = $overBack
    $script:HoverSleep = $overSleep
    $script:HoverPin = $overPin
    $script:HoverMenu = $overMenu
    $script:HoverMin = $overMin
    $script:HoverClear = $overClear
    $script:HoverBackList = $overBackList
    $script:HoverDayPrev = $overDayPrev
    $script:HoverDayNext = $overDayNext
    $script:HoverSleepBar = $false
    $script:HoverSleepHead = $false
    $popup.Invalidate()
  }
  # Every small control says what it does on hover ("what's the Z?").
  $tipText = ''
  if ($overClear) { $tipText = 'Clear completed tasks' }
  elseif ($overMenu) { $tipText = 'Clear completed, sleeping, finished, settings' }
  elseif ($overMin) { $tipText = 'Minimize' }
  elseif ($overClose) { $tipText = 'Quit' }
  elseif ($overDayPrev -or $overDayNext) {
    $toDay = $script:DayOrder[$dayAt + $(if ($overDayNext) { 1 } else { -1 })]
    $tipText = switch ($toDay) {
      'tomorrow' { 'Tomorrow, ' + ([datetime]::ParseExact((Get-ListDay), 'yyyy-MM-dd', $null)).AddDays(1).ToString('ddd MMM d') }
      'future'   { 'Later' }
      default    { 'Today' }
    }
  }
  elseif ($overPin) { $tipText = $(if ([bool]$row.item.pinned) { 'Unpin' } else { 'Pin: every day, at the top' }) }
  elseif ($inCheck -and $row.item.preview) { $tipText = 'Every day. Tick it on Today.' }
  elseif ($overSleep) { $tipText = $(if ([bool]$row.item.slept) { 'Wake it: back on the list' } else { 'Sleep: off the list until you wake it' }) }
  elseif ($overPlus) { $tipText = 'Add a step under this' }
  elseif ($overKill) { $tipText = 'Delete' }
  elseif ($overBack) { $tipText = 'Done adding steps' }
  Set-HoverTip $tipText $pt.X $pt.Y
  # The cursor is the instruction now that the hint line is gone: a hand over the
  # controls, a text caret over the words, arrows on the edges.
  $popup.Cursor = if ($edge) { Get-CursorForEdge $edge }
    elseif ($overClose -or $overMin -or $overKill -or $inCheck -or $overPlus -or $overBack -or $overSleep -or $overPin -or $overMenu -or $overClear -or $overBackList -or $overDayPrev -or $overDayNext) { [System.Windows.Forms.Cursors]::Hand }
    elseif ($null -ne $row -and $row.filed) { [System.Windows.Forms.Cursors]::Default }
    elseif ($null -ne $row) { [System.Windows.Forms.Cursors]::IBeam }
    elseif ($script:AddRect -and $script:AddRect.Contains($pt)) { [System.Windows.Forms.Cursors]::IBeam }
    else { [System.Windows.Forms.Cursors]::SizeAll }
})

$popup.add_MouseUp({
  param($s, $e)
  $pt = New-Object System.Drawing.Point($e.X, $e.Y)

  if ($script:Resizing) {
    $script:Resizing = $false
    $script:ResizeEdge = ''
    Save-Geometry
    Refresh-Note
    return
  }
  if ($script:BarDragging) { $script:BarDragging = $false; return }

  if ($script:Dragging) {
    $wasMove = $script:Moved
    $script:Dragging = $false
    $script:Moved = $false
    if ($wasMove) { Save-Geometry; return }
  }

  if ($script:RowDragId) {
    $dragged = $script:RowDragId
    $armed = $script:RowDragArmed
    $before = $script:DropBeforeId
    $atEnd = $script:DropAtEnd
    $script:RowDragId = $null
    $script:RowDragArmed = $false
    $script:DropBeforeId = $null
    $script:DropAtEnd = $false
    $script:DropAfterId = $null
    if ($armed) {
      # Dropped on a day arrow: the task moves to that day.
      $dayAt = [Array]::IndexOf($script:DayOrder, $script:Day)
      $toDay = $null
      if ($script:DayNextRect -and $script:DayNextRect.Contains($pt) -and $dayAt -lt ($script:DayOrder.Count - 1)) { $toDay = $script:DayOrder[$dayAt + 1] }
      elseif ($script:DayPrevRect -and $script:DayPrevRect.Contains($pt) -and $dayAt -gt 0) { $toDay = $script:DayOrder[$dayAt - 1] }
      if ($toDay) {
        Set-Section $dragged $toDay
        Set-Flash ('Moved to ' + (Get-DayName $toDay).ToLower() + '.')
        Refresh-Note
        return
      }
      if ($before -or $atEnd) { Move-Before $dragged $before }
      else { $popup.Invalidate() }
      return
    }
  }

  $row = Get-RowAt $pt
  # Right-click a row: a small menu to edit it or move it to another day
  # (owner, 2026-12-08). Clicking the words still edits in place.
  if ($e.Button -eq [System.Windows.Forms.MouseButtons]::Right) {
    if ($null -ne $row -and -not $row.filed -and -not $row.item.preview) {
      if ([System.Windows.Forms.Control]::ModifierKeys -band [System.Windows.Forms.Keys]::Shift) {
        # Shift+right-click moves it to the next group: today -> tomorrow ->
        # later -> today.
        $cur = [string]$row.item.section
        $next = switch ($cur) { 'today' { 'tomorrow' } 'tomorrow' { 'future' } default { 'today' } }
        Set-Section $row.id $next
        Set-Flash ('Moved to ' + (Get-DayName $next).ToLower() + '.')
        Refresh-Note
      } else {
        Show-RowMenu $row $pt
      }
    }
    return
  }
  if ($e.Button -ne [System.Windows.Forms.MouseButtons]::Left) { return }
  if ($script:MinRect -and $script:MinRect.Contains($pt)) { Dismiss-Note; return }
  if ($script:CloseRect -and $script:CloseRect.Contains($pt)) { Write-TrayLog 'quit_by_x'; Quit-Tray; return }
  if ($script:ClearRect -and $script:ClearRect.Contains($pt)) {
    if ($script:EditId) { Stop-Edit $true }
    Clear-Completed
    return
  }
  if ($script:MenuRect -and $script:MenuRect.Contains($pt)) {
    Set-HoverTip ''
    # A second click on the dots closes the menu. That click's mouse-down has
    # already closed it, so only open it if it was not up a moment ago.
    if ($noteMenu.Visible) { $noteMenu.Close(); return }
    if ($script:MenuClosedAt -and ((Get-Date) - $script:MenuClosedAt).TotalMilliseconds -lt 400) {
      $script:MenuClosedAt = $null
      return
    }
    Show-NoteMenu
    return
  }
  if ($script:BackListRect -and $script:BackListRect.Contains($pt)) { Set-View 'list'; return }
  if ($script:DayPrevRect -and $script:DayPrevRect.Contains($pt)) { Step-Day -1; return }
  if ($script:DayNextRect -and $script:DayNextRect.Contains($pt)) { Step-Day 1; return }
  if ($script:BackRect -and $script:BackRect.Contains($pt)) { Exit-Subtask; return }
  if ($null -eq $row) {
    if ($script:EditId) { Stop-Edit $true }
    return
  }
  # Finished rows are a record of what got done, not something to edit.
  if ($row.filed) { return }
  if (Test-InKill $pt $row) { Remove-Priority $row.id; return }
  if (Test-InPin $pt $row) {
    if ($script:EditId) { Stop-Edit $true }
    Set-Pinned $row.id (-not [bool]$row.item.pinned)
    return
  }
  if (Test-InSleep $pt $row) {
    if ($script:EditId) { Stop-Edit $true }
    $asleep = [bool]$row.item.slept
    Set-Slept $row.id (-not $asleep)
    return
  }
  if (Test-InPlus $pt $row) {
    if ($script:EditId) { Stop-Edit $true }
    Start-Subtask $row.id
    return
  }
  # In the box marks it done. Anywhere else on the row edits the words.
  if (Test-InCheck $pt $row) {
    if ($script:EditId) { Stop-Edit $true }
    # An every-day task on Tomorrow's page is tomorrow's copy: it is ticked on
    # the day, on Today.
    if ($row.item.preview) {
      Set-Flash 'Every day. Tick it on Today.'
      $popup.Invalidate()
      return
    }
    Toggle-Priority $row.id
    return
  }
  Start-Edit $row.id
})

$popup.add_MouseLeave({
  if ($script:Dragging -or $script:Resizing) { return }
  $script:HoverId = $null
  $script:HoverKill = $false
  $script:HoverClose = $false
  $script:HoverMin = $false
  $script:HoverCheck = $false
  $script:HoverPlus = $false
  $script:HoverSleep = $false
  $script:HoverSleepBar = $false
  $script:HoverSleepHead = $false
  $script:HoverPin = $false
  $script:HoverMenu = $false
  $script:HoverClear = $false
  $script:HoverBackList = $false
  $script:HoverDayPrev = $false
  $script:HoverDayNext = $false
  Set-HoverTip ''
  $popup.Invalidate()
})

# The wheel scrolls the list. It is attached to the boxes as well as the form
# because WinForms sends the wheel to whatever has focus, and the add box almost
# always does -- on the form alone it would only work after clicking a row.
$script:OnWheel = {
  param($s, $e)
  Set-Scroll ($script:ScrollY - ([int]($e.Delta / 120) * 48))
}
$popup.add_MouseWheel($script:OnWheel)
$addBox.add_MouseWheel($script:OnWheel)
$editBox.add_MouseWheel($script:OnWheel)

# Clicking elsewhere no longer hides the note: it is a program that stays up and
# minimizes only from its taskbar button or its x (owner, 2026-12-08).
$popup.add_Deactivate({ Set-HoverTip '' })

# Hover labels for the small controls.
$script:Tip = New-Object System.Windows.Forms.ToolTip
$script:Tip.UseAnimation = $false
$script:Tip.UseFading = $false
function Set-HoverTip([string]$text, [int]$x = 0, [int]$y = 0) {
  if ($text -eq $script:TipText) { return }
  $script:TipText = $text
  try {
    if (-not $text) { $script:Tip.Hide($popup); return }
    $script:Tip.Show($text, $popup, ($x + 12), ($y + 22), 4000)
  } catch {}
}

function Get-ClosedOutFolder {
  if (-not $script:VaultPath) { return $null }
  $folder = $script:VaultPath
  if ($script:VaultSubfolder) { $folder = Join-Path $folder $script:VaultSubfolder }
  return $folder
}

function Open-ClosedOut {
  # Straight into the Obsidian section where every cleared task is logged.
  $folder = Get-ClosedOutFolder
  if (-not $folder) { Set-View 'finished'; return }
  $door = Join-Path $folder ((Split-Path -Leaf $folder) + '.md')
  $target = if (Test-Path -LiteralPath $door) { $door } else { $folder }
  try { Start-Process ('obsidian://open?path=' + [uri]::EscapeDataString($target)) }
  catch { Write-TrayLog ('obsidian_open_fail ' + $_.Exception.Message) }
}

# The ... menu by the x: the side views, the board, settings, quit.
$noteMenu = New-Object System.Windows.Forms.ContextMenuStrip
$noteMenu.ShowImageMargin = $false
$noteMenu.Font = $F.Row
$noteMenu.BackColor = $C.Raised
$noteMenu.ForeColor = $C.Text
if ('RiahTodo.DarkMenuColors' -as [type]) {
  try {
    $noteMenu.Renderer = New-Object System.Windows.Forms.ToolStripProfessionalRenderer(
      (New-Object RiahTodo.DarkMenuColors))
  } catch {}
}
function Add-NoteMenuItem([string]$text, [scriptblock]$action, [bool]$enabled = $true) {
  $mi = New-Object System.Windows.Forms.ToolStripMenuItem($text)
  $mi.ForeColor = $(if ($enabled) { $C.Text } else { $C.Faint })
  $mi.Enabled = $enabled
  $mi.Padding = New-Object System.Windows.Forms.Padding(2, 3, 2, 3)
  $mi.add_Click($action)
  [void]$noteMenu.Items.Add($mi)
}
$script:MenuClosedAt = $null
$noteMenu.add_Closed({ $script:MenuClosedAt = Get-Date })

function Show-NoteMenu {
  if ($script:EditId) { Stop-Edit $true }
  [void](Sync-List $true)
  $noteMenu.Items.Clear()
  $doneN = Get-CompletedCount
  $sleepN = Get-SleepingCount
  Add-NoteMenuItem $(if ($doneN -gt 0) { 'Clear completed tasks (' + $doneN + ')' } else { 'Clear completed tasks' }) { Clear-Completed } ($doneN -gt 0)
  [void]$noteMenu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
  if ($script:View -ne 'list') { Add-NoteMenuItem "Today's list" { Set-View 'list' } }
  Add-NoteMenuItem ('Sleeping (' + $sleepN + ')') { Set-View 'sleeping' } ($sleepN -gt 0)
  Add-NoteMenuItem 'Finished tasks' { Set-View 'finished' }
  if (Get-ClosedOutFolder) { Add-NoteMenuItem 'Closed out, in Obsidian' { Open-ClosedOut } }
  [void]$noteMenu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
  Add-NoteMenuItem 'Open the board' { Open-Board }
  Add-NoteMenuItem 'Settings' { Open-Board '#settings' }
  [void]$noteMenu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
  Add-NoteMenuItem 'Quit Riah To-Do' { Quit-Tray }
  $at = New-Object System.Drawing.Point(($script:MenuRect.Right - 4), ($script:MenuRect.Bottom + 4))
  # Right edge under the dots, opening down and to the left.
  $noteMenu.Show($popup, $at, [System.Windows.Forms.ToolStripDropDownDirection]::BelowLeft)
}

# The right-click menu on a row: Edit, then the days it can move to.
$rowMenu = New-Object System.Windows.Forms.ContextMenuStrip
$rowMenu.ShowImageMargin = $false
$rowMenu.Font = $F.Row
$rowMenu.BackColor = $C.Raised
$rowMenu.ForeColor = $C.Text
if ('RiahTodo.DarkMenuColors' -as [type]) {
  try {
    $rowMenu.Renderer = New-Object System.Windows.Forms.ToolStripProfessionalRenderer(
      (New-Object RiahTodo.DarkMenuColors))
  } catch {}
}
# The row the menu is for. Click handlers run later, so they read it from here.
$script:RowMenuId = $null
function Add-RowMenuItem([string]$text, [scriptblock]$action, [bool]$enabled = $true) {
  $mi = New-Object System.Windows.Forms.ToolStripMenuItem($text)
  $mi.ForeColor = $(if ($enabled) { $C.Text } else { $C.Faint })
  $mi.Enabled = $enabled
  $mi.Padding = New-Object System.Windows.Forms.Padding(2, 3, 2, 3)
  if ($action) { $mi.add_Click($action) }
  [void]$rowMenu.Items.Add($mi)
}
function Move-RowToDay([string]$section) {
  $id = $script:RowMenuId
  if (-not $id) { return }
  Set-Section $id $section
  Set-Flash ('Moved to ' + (Get-DayName $section).ToLower() + '.')
  Refresh-Note
}
function Show-RowMenu($row, [System.Drawing.Point]$at) {
  if ($script:EditId) { Stop-Edit $true }
  Set-HoverTip ''
  $script:RowMenuId = [string]$row.id
  # A step moves with its whole task, so the task decides what is offered.
  $root = $row.item
  $guard = 0
  while ($root.parentId -and $guard -lt 50) {
    $guard++
    $up = $null
    foreach ($p in @($script:List.items)) { if ($p.id -eq $root.parentId) { $up = $p; break } }
    if ($null -eq $up) { break }
    $root = $up
  }
  $cur = [string]$root.section
  $rowMenu.Items.Clear()
  Add-RowMenuItem 'Edit' { if ($script:RowMenuId) { Start-Edit $script:RowMenuId } }
  [void]$rowMenu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
  if ($root.pinned) {
    # Every-day tasks always sit on Today; moving one would not stick.
    Add-RowMenuItem 'Every-day task: unpin to move it' $null $false
  } else {
    if ($cur -ne 'today') { Add-RowMenuItem 'Move to Today' { Move-RowToDay 'today' } }
    if ($cur -ne 'tomorrow') { Add-RowMenuItem 'Move to Tomorrow' { Move-RowToDay 'tomorrow' } }
    if ($cur -ne 'future') { Add-RowMenuItem 'Move to Later' { Move-RowToDay 'future' } }
  }
  $rowMenu.Show($popup, $at)
}

# --- tray icon ---
$notify = New-Object System.Windows.Forms.NotifyIcon
$notify.Text = [string]::Empty
$notify.Visible = $false

try { Merge-BubbleCopies } catch { Write-TrayLog ('bubble_check_fail ' + $_.Exception.Message) }
[void](Sync-List $true)
try { Update-TrayIcon; Clear-TrayTip } catch { Write-TrayLog ('icon_boot_fail ' + $_.Exception.Message) }

$menu = New-Object System.Windows.Forms.ContextMenuStrip
$miShow = $menu.Items.Add("Today's list")
$miShow.add_Click({ Show-Note })
$miBoard = $menu.Items.Add('Open the board')
$miBoard.add_Click({ Open-Board })
# Settings live on the board, where there is room for real controls -- the note
# stays a note.
$miFinished = $menu.Items.Add("What I've finished")
$miFinished.add_Click({ Open-Board '#finished' })
$miSettings = $menu.Items.Add('Settings')
$miSettings.add_Click({ Open-Board '#settings' })
$miClear = $menu.Items.Add('Clear completed tasks')
$miClear.add_Click({ Clear-Completed })
[void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
$miQuit = $menu.Items.Add('Quit')
$miQuit.add_Click({ Quit-Tray })
$notify.ContextMenuStrip = $menu

$notify.add_MouseUp({
  param($s, $e)
  Clear-TrayTip
  if ($e.Button -eq [System.Windows.Forms.MouseButtons]::Left) {
    Write-TrayLog 'left_click'
    Toggle-Note
  }
})

# Deliberately NO MouseMove handler on the icon: hovering must do nothing.

$notify.add_BalloonTipClicked({ Show-Note })

# The desktop icon, double-clicked while this is already running, starts a
# second copy that only rings this bell and leaves. Answer it by coming forward.
$awayTimer = New-Object System.Windows.Forms.Timer
$awayTimer.Interval = 250
$awayTimer.add_Tick({
  if (-not $script:ShowSignal) { return }
  try {
    if ($script:ShowSignal.WaitOne(0)) {
      Write-TrayLog 'show_signal'
      Show-Note
    }
  } catch {}
})

# Closing the window from its taskbar button (or Alt+F4) quits the program, like
# any other, and so does the x on the note.
$popup.add_FormClosed({
  param($s, $e)
  if (-not $script:Quitting) {
    Write-TrayLog 'closed_by_user'
    Quit-Tray
  }
})

# Riah Code and the board write the same file. Poll so the note follows them
# instead of quietly showing yesterday.
$fileTimer = New-Object System.Windows.Forms.Timer
$fileTimer.Interval = 1500
$fileTimer.add_Tick({
  # Never re-lay-out the rows while someone is typing into one of them.
  if ($script:EditId) { return }

  # A newer copy of this script on disk is an update. Take it while the note is
  # minimized and no gesture is in flight -- never mid-drag, never mid-shot.
  # Never while words sit half-typed in the add box: a restart would drop them.
  $typed = ''
  # The hint is drawn faint; anything else in the box was typed.
  try { if ($addBox.ForeColor -ne $C.Faint) { $typed = [string]$addBox.Text.Trim() } } catch {}
  if ($script:ScriptStamp -and -not $script:ShotPath -and ((Test-NoteMinimized) -or -not (Test-PopupShown)) `
      -and -not $typed -and -not $script:RowDragId -and -not $script:Dragging -and -not $script:Resizing) {
    $stamp = $null
    try { $stamp = (Get-Item $PSCommandPath).LastWriteTimeUtc.Ticks } catch {}
    if ($stamp -and $stamp -ne $script:ScriptStamp) {
      # Only once the file has stopped changing. Relaunching an editor's
      # half-written save would leave no tray at all.
      if ($script:PendingStamp -eq $stamp) { Restart-ForUpdate; return }
      $script:PendingStamp = $stamp
    } elseif ($script:PendingStamp) { $script:PendingStamp = $null }
  }

  $today = Get-ListDay
  $rolled = ($script:List.date -ne $today)
  if ((Sync-List $rolled) -or $rolled) {
    # 5 am: yesterday's "tomorrow" is today now, so show today.
    if ($rolled -and $script:Day -ne 'today') { Set-Day 'today' } else { Refresh-Note }
  }
  elseif ($script:Flash -and (Get-Date) -ge $script:FlashUntil) {
    $script:Flash = ''
    if (Test-PopupShown) { $popup.Invalidate() }
  }
})

Clear-TrayTip
# No icon by the clock any more: Riah To-Do lives on the taskbar as a program
# (owner, 2026-12-08). The NotifyIcon stays built but hidden.
$notify.Visible = $false
# Log what the FILE holds next to what we ended up with. When the note showed
# three of twelve there was no line anywhere that said so, and working out which
# stage lost them took a copy of the file and three separate experiments.
$onDiskCount = -1
try {
  if (Test-Path -LiteralPath $script:StorePath) {
    $onDiskCount = @(((Get-Content -LiteralPath $script:StorePath -Raw) | ConvertFrom-Json).items).Count
  }
} catch {}
Write-TrayLog ('notify_visible items=' + @($script:List.items).Count + ' onDisk=' + $onDiskCount +
  ' unreadable=' + [bool]$script:ListUnreadable + ' store=' + $script:StorePath)

$fileTimer.Start()
$awayTimer.Start()

if (-not $script:ShotPath) {
  # Up on screen as soon as it starts, like any program. After an update restart
  # that happened while minimized, it comes back minimized.
  if ($env:RIAH_TODO_START_MIN -eq '1') { Show-NoteMinimized } else { Show-Note }
  $env:RIAH_TODO_START_MIN = ''
}

function Test-ShotHasContent($bmp) {
  # A real note has a pink wordmark, ink text and a rule. One colour across the
  # whole sample means the capture failed, whatever the API returned.
  try {
    $seen = @{}
    for ($x = 2; $x -lt $bmp.Width; $x += 9) {
      for ($y = 2; $y -lt $bmp.Height; $y += 9) {
        $p = $bmp.GetPixel($x, $y)
        $seen[('{0},{1},{2}' -f $p.R, $p.G, $p.B)] = $true
        if ($seen.Count -ge 5) { return $true }
      }
    }
    return $false
  } catch {
    return $false
  }
}

if ($script:ShotPath) {
  # Draw the note exactly as the user would see it and write it to a file, so the
  # look can be checked without anyone driving the mouse.
  $shotTimer = New-Object System.Windows.Forms.Timer
  $shotTimer.Interval = 700
  $shotTimer.add_Tick({
    $shotTimer.Stop()
    try {
      Show-Note
      [System.Windows.Forms.Application]::DoEvents()
      Start-Sleep -Milliseconds 350
      if ($env:RIAH_TODO_TRAY_EXERCISE -eq '1') {
        # Drive the same paths a click drives, so the write side is proven and
        # not just the drawing. The checker reads the file afterwards.
        Add-Priority 'Added by the note'
        $first = @($script:List.items)[0]
        if ($first) { Toggle-Priority $first.id }

        # Threads and dragging: the parts most likely to break quietly.
        $host2 = $null
        foreach ($i in @($script:List.items)) {
          if ($i.label -eq 'Added by the note') { $host2 = $i; break }
        }
        if ($host2) {
          Add-Priority 'Step one' $host2.id
          Add-Priority 'Step two' $host2.id
          # And a sub-thread under a sub-point, which is the whole point of
          # nesting past one level.
          $stepOne = $null
          foreach ($i in @($script:List.items)) { if ($i.label -eq 'Step one') { $stepOne = $i; break } }
          if ($stepOne) {
            Add-Priority 'Deeper still' $stepOne.id
            $deeper = $null
            foreach ($i in @($script:List.items)) { if ($i.label -eq 'Deeper still') { $deeper = $i; break } }
            if ($deeper) { Add-Priority 'Deepest of all' $deeper.id }
          }
          # Ticking the task ticks that row only; its steps stay open.
          Toggle-Priority $host2.id
          # Pin it, so the pin is drawn and written.
          Set-Pinned $host2.id $true
          # Plan something for tomorrow from tomorrow's page, then come back.
          Set-Day 'tomorrow'
          Add-Priority 'Plan for tomorrow'
          Set-Day 'today'
          # Park something for later so the groups are exercised and drawn.
          Add-Priority 'Riah Money'
          $later = $null
          foreach ($i in @($script:List.items)) { if ($i.label -eq 'Riah Money') { $later = $i; break } }
          if ($later) { Set-Section $later.id 'future' }
          # Sleep then wake, so the write path for slept is proven without
          # hiding the later group from the screenshot.
          Set-Slept $later.id $true
          Set-Slept $later.id $false
          # Sleep it again: it leaves the list for the Sleeping view (the ...
          # menu), and the list must still draw without it.
          Set-Slept $later.id $true
          # Drag it to the very top, thread and all.
          $top = @(Get-TopLevel)[0]
          if ($top -and $top.id -ne $host2.id) { Move-Before $host2.id $top.id }

          # A step must reorder among its OWN steps. Regression:
          # dragging "Make the songs" above "Tiktok vid" did nothing. This drives
          # the real pointer path -- Get-DropTarget on real row geometry, then
          # the same call MouseUp makes -- not just Move-Before on its own.
          $popup.Invalidate()
          [System.Windows.Forms.Application]::DoEvents()
          Start-Sleep -Milliseconds 150
          $gm = $null
          try { $gm = $popup.CreateGraphics(); [void](Measure-Rows $gm) } catch {} finally { if ($gm) { $gm.Dispose() } }
          $rowOne = $null; $rowTwo = $null
          foreach ($r in $script:Rows) {
            if ([string]$r.item.label -eq 'Step one') { $rowOne = $r }
            if ([string]$r.item.label -eq 'Step two') { $rowTwo = $r }
          }
          if ($rowOne -and $rowTwo) {
            $script:RowDragId = $rowTwo.id
            $script:RowDragArmed = $true
            Get-DropTarget (New-Object System.Drawing.Point(60, ($rowOne.y + 2)))
            Write-Host ("SUBDRAG before=" + $script:DropBeforeId + " end=" + $script:DropAtEnd + " want=" + $rowOne.id)
            if ($script:DropBeforeId -or $script:DropAtEnd) {
              Move-Before $rowTwo.id $script:DropBeforeId
            }
            $script:RowDragId = $null
            $script:RowDragArmed = $false
            $script:DropBeforeId = $null
            $script:DropAtEnd = $false
            $script:DropAfterId = $null
          }
        }

        # Scrolling. A list longer than the note must scroll inside it, the note
        # must keep the height the owner chose, and the top row must never be
        # cut off -- the top item used to clip at maximum height.
        $fillers = New-Object System.Collections.ArrayList
        for ($n = 1; $n -le 24; $n++) {
          $fillLabel = 'Filler ' + $n
          Add-Priority $fillLabel
          foreach ($i in @($script:List.items)) { if ($i.label -eq $fillLabel) { [void]$fillers.Add($i.id); break } }
        }
        $script:UserHSet = $true
        $script:UserMinH = 320
        # Place-Popup, not Refresh-Note: Refresh-Note deliberately leaves a
        # hidden note alone, and anything at all taking focus during the
        # exercise would make this measure whatever height it happened to have.
        [void](Place-Popup)
        [System.Windows.Forms.Application]::DoEvents()
        Start-Sleep -Milliseconds 200
        $gs = $null
        try { $gs = $popup.CreateGraphics(); [void](Measure-Rows $gs) } catch {} finally { if ($gs) { $gs.Dispose() } }
        $restTop = @($script:Rows)[0].y
        $roomFor = Get-MaxScroll
        Set-Scroll 200
        try { $gs = $popup.CreateGraphics(); [void](Measure-Rows $gs) } catch {} finally { if ($gs) { $gs.Dispose() } }
        $scrolledTop = @($script:Rows)[0].y
        $diag = 'SCROLL height=' + $popup.Height + ' max=' + $roomFor + ' resttop=' + $restTop +
          ' viewtop=' + $script:ViewTop + ' scrolledtop=' + $scrolledTop + ' at=' + $script:ScrollY
        Write-Host $diag
        Write-TrayLog ($diag + ' shown=' + (Test-PopupShown) + ' visible=' + $popup.Visible +
          ' hset=' + $script:UserHSet + ' minh=' + $script:UserMinH)
        Set-Scroll 0
        foreach ($fid in $fillers) { Remove-Priority $fid }
        $script:UserHSet = $false
        $script:UserMinH = 0

        [System.Windows.Forms.Application]::DoEvents()
        Start-Sleep -Milliseconds 250
      }
      if ($env:RIAH_TODO_TRAY_DAY) { Set-Day $env:RIAH_TODO_TRAY_DAY }
      if ($env:RIAH_TODO_TRAY_ROWMENU -eq '1') {
        # The right-click menu: what it offers, and that picking a day moves the
        # task. Same call the mouse makes, then the same click on the item.
        $gm = $null
        try { $gm = $popup.CreateGraphics(); [void](Measure-Rows $gm) } catch {} finally { if ($gm) { $gm.Dispose() } }
        $target = $null
        foreach ($r in $script:Rows) {
          if (-not $r.filed -and -not $r.item.preview -and -not $r.item.pinned -and -not $r.item.parentId) { $target = $r; break }
        }
        if ($target) {
          Show-RowMenu $target (New-Object System.Drawing.Point(40, ($target.y + 4)))
          [System.Windows.Forms.Application]::DoEvents()
          $names = @($rowMenu.Items | Where-Object { $_ -is [System.Windows.Forms.ToolStripMenuItem] } | ForEach-Object { $_.Text })
          Write-Host ('ROWMENU id=' + $target.id + ' items=' + ($names -join '|'))
          foreach ($mi in @($rowMenu.Items)) { if ($mi.Text -eq 'Move to Tomorrow') { $mi.PerformClick(); break } }
          $rowMenu.Close()
          [System.Windows.Forms.Application]::DoEvents()
        } else { Write-Host 'ROWMENU none' }
      }
      if ($env:RIAH_TODO_TRAY_MINBTN -eq '1') {
        # The minimize dash: hover says what it does, a click minimizes. The
        # same mouse handlers a real pointer goes through, then back up for the shot.
        $popup.Refresh()
        [System.Windows.Forms.Application]::DoEvents()
        $minTip = ''
        $minState = 'no_button'
        if ($script:MinRect) {
          $mx = $script:MinRect.X + [int]($script:MinRect.Width / 2)
          $my = $script:MinRect.Y + [int]($script:MinRect.Height / 2)
          $flags = [System.Reflection.BindingFlags]'Instance,NonPublic'
          $mArgs = [System.Windows.Forms.MouseEventArgs]::new([System.Windows.Forms.MouseButtons]::None, 0, $mx, $my, 0)
          [void]$popup.GetType().GetMethod('OnMouseMove', $flags).Invoke($popup, [object[]]@($mArgs.psobject.BaseObject))
          $minTip = [string]$script:TipText
          $cArgs = [System.Windows.Forms.MouseEventArgs]::new([System.Windows.Forms.MouseButtons]::Left, 1, $mx, $my, 0)
          [void]$popup.GetType().GetMethod('OnMouseUp', $flags).Invoke($popup, [object[]]@($cArgs.psobject.BaseObject))
          [System.Windows.Forms.Application]::DoEvents()
          $minState = [string]$popup.WindowState
          # Left to right: - ... x
          $minLeftOfMenu = ($script:MinRect.Right -le $script:MenuRect.X)
          $menuLeftOfClose = ($script:MenuRect.Right -le $script:CloseRect.X)
          Write-Host ('MINBTN state=' + $minState + ' tip=' + $minTip + ' order=' + ($minLeftOfMenu -and $menuLeftOfClose))
          Show-Note
          [System.Windows.Forms.Application]::DoEvents()
          Start-Sleep -Milliseconds 250
        } else { Write-Host 'MINBTN none' }
      }
      if ($env:RIAH_TODO_TRAY_CLOSEBTN -eq '1') {
        # The x: hover says Quit, a click quits the program. Runs last and ends
        # the run itself, so no picture is taken.
        $popup.Refresh()
        [System.Windows.Forms.Application]::DoEvents()
        if ($script:CloseRect) {
          $cx = $script:CloseRect.X + [int]($script:CloseRect.Width / 2)
          $cy = $script:CloseRect.Y + [int]($script:CloseRect.Height / 2)
          $flags = [System.Reflection.BindingFlags]'Instance,NonPublic'
          $mArgs = [System.Windows.Forms.MouseEventArgs]::new([System.Windows.Forms.MouseButtons]::None, 0, $cx, $cy, 0)
          [void]$popup.GetType().GetMethod('OnMouseMove', $flags).Invoke($popup, [object[]]@($mArgs.psobject.BaseObject))
          $closeTip = [string]$script:TipText
          $cArgs = [System.Windows.Forms.MouseEventArgs]::new([System.Windows.Forms.MouseButtons]::Left, 1, $cx, $cy, 0)
          [void]$popup.GetType().GetMethod('OnMouseUp', $flags).Invoke($popup, [object[]]@($cArgs.psobject.BaseObject))
          Write-Host ('CLOSEBTN tip=' + $closeTip + ' quitting=' + [bool]$script:Quitting)
        } else { Write-Host 'CLOSEBTN none' }
        if (-not $script:Quitting) { Quit-Tray }
        return
      }
      if ($env:RIAH_TODO_TRAY_CLEAR -eq '1') {
        # The same call "Clear completed tasks" in the ... menu makes.
        Clear-Completed
        Write-Host ('CLEARED ' + $script:LastCleared)
        [System.Windows.Forms.Application]::DoEvents()
      }
      # Poster mode: the note at a multiple of its size, for the README and the
      # page. Never saves geometry -- the real note shares this settings file and
      # must not come back a different shape because a picture was taken.
      if ($env:RIAH_TODO_TRAY_POSTER) {
        $pw = 0; $ph = 0; $pscale = 2
        if ($env:RIAH_TODO_TRAY_POSTER_W) { $pw = [int]$env:RIAH_TODO_TRAY_POSTER_W }
        if ($env:RIAH_TODO_TRAY_POSTER_H) { $ph = [int]$env:RIAH_TODO_TRAY_POSTER_H }
        if ($env:RIAH_TODO_TRAY_POSTER_SCALE) { $pscale = [int]$env:RIAH_TODO_TRAY_POSTER_SCALE }
        if ($pw -gt 0) { $script:WinW = $pw }
        if ($ph -gt 0) {
          $script:UserHSet = $true; $script:UserMinH = $ph
        } else {
          # No height asked for means "as tall as the list needs". Without this
          # the poster would inherit whatever height the real note was left at
          # and cut the list off halfway down.
          $script:UserHSet = $false; $script:UserMinH = 0
        }
        # Width changes how the text wraps, which changes the height, which
        # changes nothing else -- so it settles in two passes. One pass measured
        # at the old width and cut the last rows off.
        for ($pass = 0; $pass -lt 3; $pass++) {
          [void](Place-Popup)
          $popup.Refresh()
          [System.Windows.Forms.Application]::DoEvents()
        }
        Start-Sleep -Milliseconds 250
        $poster = Get-NotePoster $pscale
        $poster.Save($env:RIAH_TODO_TRAY_POSTER, [System.Drawing.Imaging.ImageFormat]::Png)
        Write-Host ('TRAY_POSTER_OK ' + $poster.Width + 'x' + $poster.Height +
          ' rows=' + @($script:Rows).Count + ' win=' + $popup.ClientSize.Height +
          ' content=' + $script:ContentBottom + ' view=' + $script:ViewBottom +
          ' scroll=' + (Get-MaxScroll) + ' at=' + $env:RIAH_TODO_TRAY_POSTER)
        $poster.Dispose()
      }

      $script:PaintError = $null
      $popup.Refresh()
      [System.Windows.Forms.Application]::DoEvents()
      if ($script:PaintError) {
        throw ('paint threw: ' + $script:PaintError)
      }
      $bmp = New-Object System.Drawing.Bitmap($popup.Width, $popup.Height)
      # PrintWindow with PW_RENDERFULLCONTENT captures child controls too, so the
      # shot shows the real note -- text box and all -- not just what Paint drew.
      $shotDone = $false
      if ($script:HasNative) {
        $gs = [System.Drawing.Graphics]::FromImage($bmp)
        $hdc = $gs.GetHdc()
        try { $shotDone = [RiahTodo.Native]::PrintWindow($popup.Handle, $hdc, 2) } catch {}
        $gs.ReleaseHdc($hdc)
        $gs.Dispose()
      }
      if (-not $shotDone) {
        $popup.DrawToBitmap($bmp, (New-Object System.Drawing.Rectangle(0, 0, $popup.Width, $popup.Height)))
      }
      # PrintWindow can return TRUE and still hand back an all-black bitmap when
      # the window is not being composited. Three of four shots on 2026-07-29
      # were solid black and the smoke called them a pass. So check the pixels,
      # and fall back to DrawToBitmap rather than saving a lie.
      if (-not (Test-ShotHasContent $bmp)) {
        Write-TrayLog 'shot_blank: PrintWindow gave an empty image - falling back to DrawToBitmap'
        $popup.Refresh()
        [System.Windows.Forms.Application]::DoEvents()
        Start-Sleep -Milliseconds 200
        $popup.DrawToBitmap($bmp, (New-Object System.Drawing.Rectangle(0, 0, $popup.Width, $popup.Height)))
      }
      if (-not (Test-ShotHasContent $bmp)) {
        $bmp.Dispose()
        throw 'the note drew nothing - every pixel came back the same colour'
      }
      $bmp.Save($script:ShotPath, [System.Drawing.Imaging.ImageFormat]::Png)
      $bmp.Dispose()
      Write-TrayLog ('shot_saved ' + $script:ShotPath + ' ' + $popup.Width + 'x' + $popup.Height +
        ' rows=' + @($script:Rows).Count)
      Write-Host ('TRAY_NOTE_OK size=' + $popup.Width + 'x' + $popup.Height +
        ' rows=' + @($script:Rows).Count + ' shot=' + $script:ShotPath)
    } catch {
      $where = ''
      try { $where = ' at line ' + $_.InvocationInfo.ScriptLineNumber + ': ' + ($_.InvocationInfo.Line).Trim() } catch {}
      Write-TrayLog ('shot_fail ' + $_.Exception.Message + $where)
      Write-Host ('TRAY_NOTE_FAILED ' + $_.Exception.Message + $where)
    }
    Quit-Tray
  })
  $shotTimer.Start()
}

$ctx = New-Object System.Windows.Forms.ApplicationContext
Write-TrayLog 'run_loop'
try {
  [System.Windows.Forms.Application]::Run($ctx)
} catch {
  Write-TrayLog ('run_fail ' + $_.Exception.Message)
} finally {
  Write-TrayLog 'exit'
  try { $notify.Visible = $false; $notify.Dispose() } catch {}
  try { if ($script:IconHandle -ne [IntPtr]::Zero) { [RiahTodo.Native]::DestroyIcon($script:IconHandle) | Out-Null } } catch {}
  try { if ($mutex) { $mutex.ReleaseMutex() } } catch {}
}
