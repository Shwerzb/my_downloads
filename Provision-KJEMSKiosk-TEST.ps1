<#
===============================================================================
 Provision-KJEMSKiosk.ps1
 One-shot provisioning for KJ EMS dispatcher kiosk PCs (replaces ManageEngine).

 WHAT IT DOES (in order):
   1.  Relax the local password policy so short passwords are allowed
   2.  Create the local ADMIN account   (skips if it already exists)
   3.  Create the dispatcher account     (skips if it already exists)
   4.  Set passwords + "never expires" (incl. any $SharedPasswordUsers account,
       e.g. the OEM "User" account, which gets the admin's password)
   5.  Create the dispatcher profile on disk WITHOUT needing an interactive
       logon (Win32 CreateProfile) so per-user settings can be applied in one pass
   6.  Install software (VC++, Chrome, ScreenConnect, Sonaline, Jabra)
       -- fully unattended: silent switches with fallbacks, hidden windows and a
       per-installer timeout, so the run NEVER waits for a keypress, and nothing
       an installer starts is left running -- apps come up at dispatcher login
   7.  Enroll Chrome in Chrome Enterprise Core (needed for our own extension) and
       apply the Chrome kiosk policy (allow/block list, extensions, hardening)
       to the DISPATCHER ONLY  -- the admin keeps a normal Chrome
   8.  Put the EMS links on the Chrome BOOKMARKS BAR *and* on the New Tab page
       as shortcut tiles (Hatzalah Web first, no Web Store tile) -- not on the
       Windows desktop
   9.  Disable Windows 11 widgets, set the wallpaper (Fill) on the desktop,
       the lock screen and the sign-in screen
   9b. Block Edge for the dispatcher + kill Microsoft first-login prompts
       ("finish setting up your device", privacy screen, tips, suggested apps)
   10. Disable Google / Edge / OneDrive updaters
   11. Dispatcher desktop lockdown (settings visibility, OneDrive off,
       recycle bin hidden, clean desktop -- no Volume/Edge/web shortcuts)
   12. Sonaline (phone) policy + auto-launch scheduled task
   12b Jabra Direct auto-launch MINIMISED TO THE SYSTEM TRAY
   13. Retire what was replaced: Bria -> Sonaline, Lexip -> the "PTT Side
       Buttons" Chrome extension (each only once its replacement is in place)
   14. Print a COLOR-CODED summary of every step (OK / FAIL / SKIP + reason)

 HOW TO RUN:
   Right-click > Run with PowerShell (as Administrator), or from an elevated prompt:
       powershell -ExecutionPolicy Bypass -File ".\Provision-KJEMSKiosk.ps1"

 NOTES:
   * Everything is wrapped so ONE failed step never aborts the rest.
   * A full transcript is written to C:\ProgramData\KJEMS\Provision_<timestamp>.log
   * Installers with no download URL are expected in an "Installers" folder next
     to this script (see the $Software table). Edit that table for your files.
===============================================================================
#>

param(
    # Delete the dispatcher profile first so it is recreated fresh (taskbar / Start
    # pins reliably apply only to a brand-new profile). The dispatcher must be
    # signed out. The account itself is kept.
    [switch]$ResetDispatcher
)

# ---------------------------------------------------------------------------
#  Self-elevate: relaunch as Administrator (UAC prompt) if not already elevated
# ---------------------------------------------------------------------------
$__isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $__isAdmin) {
    if (-not $PSCommandPath) {
        Write-Host "Run this as a .ps1 file (not pasted into the console) so it can request elevation." -ForegroundColor Red
        exit 1
    }
    Write-Host "Requesting administrator rights -- approve the UAC prompt..." -ForegroundColor Yellow
    try {
        $relaunchArgs = @("-NoExit","-NoProfile","-ExecutionPolicy","Bypass","-File","`"$PSCommandPath`"")
        if ($ResetDispatcher) { $relaunchArgs += "-ResetDispatcher" }
        Start-Process -FilePath "$PSHOME\powershell.exe" -Verb RunAs -ArgumentList $relaunchArgs
    } catch {
        Write-Host "Elevation was cancelled -- the script did not run." -ForegroundColor Red
        exit 1
    }
    exit
}

# =============================================================================
#  CONFIG  --  EDIT THESE VALUES
# =============================================================================

# ---- Accounts ---------------------------------------------------------------
$DispatcherUser     = "kioskUser1"        # dispatcher account (fresh name; was kioskUser0)
$DispatcherPassword = ""                  # blank = dispatcher logs in with NO password
$DispatcherFullName = "Dispatcher"

# Old dispatcher accounts to FULLY delete on every run (account + all profiles/
# folders/ProfileList entries). Migrating off the ManageEngine-tainted kioskUser0.
$LegacyDispatcherUsers = @("kioskUser0")

$AdminUser          = "Berish"           # local admin account name
$AdminFullName      = "Berish"

# Other local accounts that must end up with the SAME password as $AdminUser --
# e.g. the OEM "User" account Windows ships with. When the admin account is
# created this run its password is reused automatically; when the admin already
# exists the script asks once (press Enter twice to leave these accounts alone).
$SharedPasswordUsers = @("User")
# NOTE: the admin password is NOT stored here -- the script prompts you to type
#       it (twice, hidden) when it runs.

# ---- Chrome kiosk -----------------------------------------------------------
$KioskUrl = "https://hatzalahweb.datavanced.com"

# "PTT Side Buttons" -- our own extension: hold a mouse side button to talk on a
# Team Connect channel. Replaces the Lexip mouse software; works with any mouse
# that has Back/Forward buttons.
#
# NOT from the Chrome Web Store: this script copies the extension onto the PC and
# Chrome installs it from there. Keep ptt-side-buttons.crx and ptt-side-buttons.xml
# next to this script (or in Installers); missing ones are downloaded from our repo.
# To update it later: put the new pair there and re-run.
#
# On a PC that is not domain-joined Chrome only accepts such an extension when the
# browser is enrolled in Chrome Enterprise Core (free, admin.google.com), so this
# script enrolls it: it needs the ENROLLMENT TOKEN from the Admin console
# (Chrome browser > Managed browsers > Enroll).
# Put the token in chrome-token.txt next to this script, or type it when asked.
# Do NOT write it in here -- this file is public.
#
# Until the PC is enrolled and the files are in place, Lexip is left alone so
# nobody loses their talk buttons.
$PttExtensionId = "ibggdccgbckcjganoakeejkpbhphlfke"
$PttDir         = "C:\ProgramData\KJEMS\ptt"      # fixed: the extension itself looks here for updates
$PttUpdateUrl   = "file:///C:/ProgramData/KJEMS/ptt/ptt-side-buttons.xml"
$PttDownloadUrl = "https://raw.githubusercontent.com/Shwerzb/my_downloads/main"

$ChromeExtensionIds = @(
    "mhepdhfghgjcpkkcaeajofhgknanaopl",      # Team Connect controls (Hatzalah Web)
    "hdhinadidafjejdhmfkjgnolgimiaplp"
)
$ChromeExtensionIds += $PttExtensionId

# Extensions that do not come from the Chrome Web Store: ID -> update URL
$ChromeExtensionUpdateUrls = @{ $PttExtensionId = $PttUpdateUrl }

# Never put these tabs to sleep to save memory -- the talk buttons need the
# Team Connect tab alive at all times.
$ChromeKeepAwakeSites = @("teamconnectapp.com")

$ChromeStartupSites = @(
    $KioskUrl
)

# Chrome's URL filter format is:  [scheme://][.]host[:port][/path][@query]
#
#   * a BARE host matches that host AND all of its subdomains, on any scheme,
#     any port and any path -- that is the form you want nearly always
#   * a LEADING DOT (".host") means that exact host ONLY, no subdomains
#   * "*" on its own matches everything
#   * there is NO "*.host" wildcard. A host containing "*" is not a valid
#     hostname, so the rule is parsed but can never match a real URL.
#   * the path is matched as a PREFIX, so a trailing "/*" is taken literally
#     and only matches URLs whose path really begins with "/*"
#
# Both "*.host/*" and "host/*" therefore silently match nothing. That is how
# 7831212.com, 7830112.com and screenconnect.com ended up blocked by the
# catch-all rule, and why extension updates (clients2.google.com) never got
# through either -- every one of them was listed only in a dead form.
# Verified against components/url_matcher/url_util.cc (FilterToComponents /
# CreateConditionSet) and its unit tests.
$ChromeAllowedSites = @(
    # --- EMS systems -------------------------------------------------------
    "datavanced.com",            # includes hatzalahweb.datavanced.com
    "teamconnectapp.com",
    "creativeemssolutions.com",
    "creativeems.com",
    "7831212.com",
    "7830112.com",
    "cloud.samsara.com",
    "screenconnect.com",         # KJ EMS remote support
    "chaverim.ctrls.dev",        # Chaverim dispatch

    # --- Sonaline phone ----------------------------------------------------
    # The app signs in through the browser and comes back on a sonaline: link;
    # "scheme:*" is how Chrome allows links that open another program.
    "sonaline.app",
    "sonaline:*",
    "tel:*",                     # click-to-call

    # --- Maps --------------------------------------------------------------
    "google.com/maps",
    "maps.google.com",

    # --- Chrome extension install/update + browser UI assets ---------------
    "clients2.google.com",
    "clients4.google.com",
    "clients5.google.com",
    "clients6.google.com",
    "chrome.google.com",
    "chromewebstore.google.com",
    "googleusercontent.com",
    "gstatic.com"
) + ($ChromeExtensionIds | ForEach-Object { "chrome-extension://$_" })

# Default page zoom for the dispatcher's Chrome, in percent. Chrome's own preset
# steps are 25 33 50 67 75 80 90 100 110 125 150 175 200 ...; 100 = no zoom.
$ChromeZoomPercent = 80

$ChromeWebStoreUpdateUrl = "https://clients2.google.com/service/update2/crx"

# Sites granted Location (geolocation) + Pop-up permission in the dispatcher Chrome
$ChromeSitePermissionUrls = @(
    "hatzalahweb.datavanced.com",
    "[*.]teamconnectapp.com"
)

# EMS links for the dispatcher's Chrome (name -> URL). The same list becomes
# BOTH the bookmarks bar AND the shortcut tiles on the New Tab page, in this
# order -- so Hatzalah Web is the first tile. Nothing goes on the Windows desktop.
$ChromeBookmarks = @(
    @{ Name = "Hatzalah Web"; Url = "https://hatzalahweb.datavanced.com" },
    @{ Name = "Team Connect"; Url = "https://www.teamconnectapp.com" },
    @{ Name = "Maps";         Url = "https://www.google.com/maps" },
    @{ Name = "PCR";          Url = "https://www.creativeemssolutions.com" }   # <-- set your real PCR URL
)

# Shortcuts that must NOT be on the dispatcher desktop (deleted on every run)
$DesktopShortcutsToRemove = @(
    "Volume Control", "Microsoft Edge",
    "Adobe", "Acrobat",                       # Acrobat Reader DC & friends
    "TeamViewer", "AnyDesk", "Radmin", "RustDesk", "UltraViewer", "Supremo",
    "Hatzalah Web", "Team Connect", "Maps", "PCR"
)

# ---- Dispatcher blocked apps -------------------------------------------------
# The dispatcher is BLOCKED from launching these executables (matched by file
# name). A blocklist keeps the Windows shell fully working (taskbar, volume,
# tray, startup apps) -- a strict allowlist breaks all of that. Add any other
# apps you want to keep the dispatcher out of.
# NOTE: this is a BLOCK list, not an allow list. A strict allow list
# (RestrictRun) kills the Windows 11 shell -- dead volume flyout, a
# "Restrictions" popup at every logon -- which is why the kiosk uses a wide
# block list instead. Add any other app you want the dispatcher kept out of.
$DispatcherBlockedExes = @(
    "msedge.exe",                                          # Edge -- stay on Chrome
    "iexplore.exe","firefox.exe","opera.exe","brave.exe","chromium.exe",  # other browsers
    "cmd.exe","powershell.exe","powershell_ise.exe","pwsh.exe",           # shells
    "wt.exe","WindowsTerminal.exe","OpenConsole.exe","bash.exe","wsl.exe",# terminals
    "regedit.exe","regedt32.exe",                          # registry
    "taskmgr.exe",                                         # task manager
    "mmc.exe","gpedit.exe","secpol.exe","lusrmgr.exe","compmgmt.exe",     # admin consoles
    "msconfig.exe","control.exe","cscript.exe","wscript.exe",             # config/scripting
    "mshta.exe","wmic.exe","schtasks.exe","reg.exe","runas.exe","net.exe","net1.exe",
    "WinStore.App.exe",                                    # Microsoft Store
    # --- accessories the dispatcher has no use for -------------------------
    "calc.exe","CalculatorApp.exe","Calculator.exe",       # Calculator
    "notepad.exe","wordpad.exe","write.exe",               # text editors
    "mspaint.exe","PaintStudio.View.exe","Paint.exe",      # Paint
    "SnippingTool.exe","ScreenSketch.exe","SnipandSketch.exe",
    "charmap.exe","magnify.exe","osk.exe","Narrator.exe",
    "WindowsCamera.exe","Photos.exe","Video.UI.exe","Music.UI.exe",
    "SoundRecorder.exe","StickyNot.exe","Time.exe","WinMail.exe",
    # --- system tools / escape hatches --------------------------------------
    "mstsc.exe","rstrui.exe","cleanmgr.exe","dfrgui.exe",
    "dxdiag.exe","msinfo32.exe","resmon.exe","perfmon.exe","eventvwr.exe",
    "SystemPropertiesAdvanced.exe","SystemPropertiesProtection.exe",
    "SystemPropertiesRemote.exe","SystemPropertiesComputerName.exe",
    "SystemPropertiesHardware.exe","SystemPropertiesPerformance.exe",
    # --- other apps ---------------------------------------------------------
    "AcroRd32.exe","Acrobat.exe","AcroCEF.exe","RdrCEF.exe",   # Acrobat Reader
    "OneDrive.exe","Teams.exe","ms-teams.exe","MicrosoftEdgeUpdate.exe",
    # --- installing / fetching anything new ---------------------------------
    "msiexec.exe","winget.exe","AppInstaller.exe","WSReset.exe",
    "certutil.exe","bitsadmin.exe","ftp.exe","tftp.exe","curl.exe",
    # --- accessibility backdoors used to break out of a kiosk ----------------
    "sethc.exe","utilman.exe","atbroker.exe","DisplaySwitch.exe",
    # --- remote access (ScreenConnect is deliberately NOT here) --------------
    "TeamViewer.exe","TeamViewer_Service.exe","TeamViewer_Desktop.exe","tv_w32.exe","tv_x64.exe",
    "AnyDesk.exe","rustdesk.exe","radmin.exe","rserver3.exe","famitrfc.exe",
    "UltraViewer_Desktop.exe","UltraViewer_Service.exe","AA_v3.exe","Supremo.exe","SupremoService.exe",
    "vncviewer.exe","winvnc.exe","tvnserver.exe","LogMeIn.exe","SplashtopStreamer.exe","remoting_host.exe"
)

# ---- Dispatcher blocked Store apps -------------------------------------------
# DisallowRun above cannot stop a packaged (Store/UWP) app -- the shell activates
# those, it is not a CreateProcess -- and uninstalling the package machine-wide
# would take it away from the admin too. So these are de-registered for the
# DISPATCHER ACCOUNT ONLY, by a logon task that runs as that user. The admin
# keeps Calculator, Notepad, Paint and the rest.
$DispatcherBlockedAppx = @(
    "Microsoft.WindowsCalculator","Microsoft.WindowsNotepad","Microsoft.Paint","Microsoft.MSPaint",
    "Microsoft.Paint3D","Microsoft.Microsoft3DViewer","Microsoft.Windows.Photos","Microsoft.WindowsCamera",
    "Microsoft.ScreenSketch","Microsoft.WindowsAlarms","Microsoft.WindowsMaps",
    "Microsoft.WindowsSoundRecorder","Microsoft.MicrosoftStickyNotes","Microsoft.WindowsTerminal",
    "Microsoft.YourPhone","Microsoft.Windows.DevHome","Microsoft.WindowsMediaPlayer",
    "Microsoft.ZuneVideo","Microsoft.MicrosoftJournal",
    # Store + help/onboarding + the widgets host
    "Microsoft.WindowsStore","Microsoft.StorePurchaseApp","Microsoft.DesktopAppInstaller",
    "Microsoft.GetHelp","Microsoft.Getstarted","MicrosoftWindows.Client.WebExperience"
)

# ---- Remote-access tools to REMOVE -------------------------------------------
# Matched against the installed program name. Every match is uninstalled
# silently, and the executables are blocked for the dispatcher on top of that.
# ScreenConnect is protected by name below -- it is how KJ EMS supports the box.
$RemoteToolsToRemove = @(
    "TeamViewer",
    "AnyDesk",
    "Radmin",        # Famatech Remote Administrator
    "RustDesk",
    "UltraViewer", "Ammyy", "Supremo"
)

# Never uninstalled, whatever the list above matches
$RemoteToolsKeep = @("ScreenConnect", "Connectwise")

# ---- Software to install ----------------------------------------------------
# Each entry:
#   Name    = friendly label shown in the summary
#   Detect  = text matched against installed program names; if found -> SKIP
#   Url     = download URL (leave "" to use a local file from .\Installers)
#   File    = filename in .\Installers  (used when Url is "" OR as download target)
#   ArgsList= ordered list of silent-install switch sets. The first set the
#             package does not reject as an invalid command line is used, so an
#             installer that wants a different switch style still runs unattended
#             (nothing ever opens a window or waits for a keypress).
#   Kind    = 'msi' or 'exe'
#   Upgrade = $true: when it is already installed, install over it if the source
#             is a newer version (only the copy installed for everyone counts)
#
# Apps without a public silent URL: drop the installer in the
# "Installers" folder next to this script using the File name shown, or set Url.
$MsiSilent = @('/qn /norestart', '/quiet /norestart')
# Advanced Installer packages (Jabra) want /exenoui /qn and answer anything
# else with 0xE0000001 (-536870911), so that set is tried first; Burn/NSIS/Inno
# styles follow. Whichever set the package does not reject is the one used.
$ExeSilent = @('/exenoui /qn', '/install /quiet /norestart', '/quiet', '/silent', '/verysilent', '/S', '/s')

$Software = @(
    @{ Name='Microsoft Visual C++ 2015-2022 x64'; Detect='Visual C++ 2015-2022 Redistributable (x64)';
       Url='https://aka.ms/vs/17/release/vc_redist.x64.exe'; File='vc_redist.x64.exe';
       ArgsList=@('/install /quiet /norestart'); Kind='exe' }

    @{ Name='Google Chrome';                       Detect='Google Chrome';
       Url='https://dl.google.com/dl/chrome/install/googlechromestandaloneenterprise64.msi'; File='googlechromestandaloneenterprise64.msi';
       ArgsList=$MsiSilent; Kind='msi'; StopAfter=@('chrome','GoogleUpdate') }

    @{ Name='ScreenConnect (KJEMS)';               Detect='ScreenConnect Client';
       Url='https://kjems.screenconnect.com/Bin/ScreenConnect.ClientSetup.msi?e=Access&y=Guest'; File='screenconnect.msi';
       ArgsList=$MsiSilent; Kind='msi' }

    @{ Name='Sonaline';                            Detect='Sonaline';
       Url='https://sonaline.app/app/windows/msi'; File='Sonaline.msi';          # always the current version
       ArgsList=$MsiSilent; Kind='msi'; StopAfter=@('Sonaline'); Upgrade=$true }

    @{ Name='Jabra Direct';                        Detect='Jabra Direct';
       Url='https://jabraxpressonlineprdstor.blob.core.windows.net/jdo/JabraDirectSetup.exe'; File='JabraDirectSetup.exe';
       ArgsList=$ExeSilent; Kind='exe'; StopAfter=@('jabra-direct','JabraDirect','JabraChromeHost','JabraSDKService') }

)

# ---- Sonaline (phone) --------------------------------------------------------
# The policies from Sonaline.admx. $true / $false = forced; $null = not set.
$SonalineAutoUpdate       = $true     # $true : a SYSTEM task the MSI adds checks every few hours and
                                      #         updates the app while nobody is on a call
                                      # $false: never; re-run this script to update
$SonalineStartWithWindows = $true     # dispatcher only: comes up in the tray at sign-in, so calls ring
$SonalineCrashReports     = $null     # $null = the user's own setting
$SonalineLeanMode         = $null     # for terminal servers; leave $null on a normal PC

# Uninstall Bria once Sonaline is in, and Lexip once the PTT extension is live.
$RemoveReplacedApps = $true

# ---- Paths ------------------------------------------------------------------
$ScriptDir     = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
$InstallersDir = Join-Path $ScriptDir "Installers"
$BookmarksSrc  = Join-Path $ScriptDir "Bookmarks"              # Chrome Bookmarks JSON file (optional)
$WallpaperSrc  = Join-Path $ScriptDir "wallpaper-noclock.png"  # desktop + lock screen image
$WallpaperUrl  = "https://raw.githubusercontent.com/Shwerzb/my_downloads/main/wallpaper-noclock.png"  # auto-downloaded if missing
$ChromeTokenFile = Join-Path $ScriptDir "chrome-token.txt"     # Chrome Enterprise Core enrollment token (optional)
$LogDir        = "C:\ProgramData\KJEMS"

# Remove leftover LOCAL Group Policy (old ADMX / ManageEngine config) that would
# otherwise override this script's registry policies at every logon. Backups are
# saved next to the originals as Registry.pol.kjems-bak.
$RemoveLocalGroupPolicy = $true

# =============================================================================
#  END CONFIG  --  no need to edit below
# =============================================================================

$ErrorActionPreference = "Stop"
# No PowerShell progress banner (that is the blue/yellow strip Invoke-WebRequest
# paints over the top of the console) and never stop to ask a question -- this
# script must run start to finish without a keypress.
$ProgressPreference = 'SilentlyContinue'
$ConfirmPreference  = 'None'
$WarningPreference  = 'SilentlyContinue'
if (-not (Test-Path $LogDir)) { New-Item -Path $LogDir -ItemType Directory -Force | Out-Null }
$stamp   = Get-Date -Format "yyyyMMdd_HHmmss"
$LogFile = Join-Path $LogDir "Provision_$stamp.log"
Start-Transcript -Path $LogFile -Append | Out-Null

# ---- Win32 CreateProfile (materialize a profile without interactive logon) ---
if (-not ("KJEMS.ProfileHelper" -as [type])) {
    Add-Type -Namespace KJEMS -Name ProfileHelper -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("userenv.dll", CharSet=System.Runtime.InteropServices.CharSet.Unicode, SetLastError=true)]
public static extern int CreateProfile(string pszUserSid, string pszUserName, System.Text.StringBuilder pszProfilePath, uint cchProfilePath);
'@
}

# ---- Step runner + colored output -------------------------------------------
$script:Results = New-Object System.Collections.Generic.List[object]

function Write-Banner {
    param([string]$Text)
    $line = "=" * 78
    Write-Host ""
    Write-Host $line          -ForegroundColor DarkCyan
    Write-Host ("  " + $Text) -ForegroundColor White
    Write-Host $line          -ForegroundColor DarkCyan
}

# Call this inside a step's action to record a deliberate skip with a reason.
function Skip-Step { param([string]$Reason) throw ("SKIP::" + $Reason) }

function Invoke-Step {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][scriptblock]$Action
    )
    Write-Host ("  -> {0} ..." -f $Name) -ForegroundColor Cyan
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $status = "OK"; $detail = ""
    try {
        $out = & $Action
        if ($out) { $detail = ($out | Out-String).Trim() }
    }
    catch {
        $msg = $_.Exception.Message
        if ($msg -like "SKIP::*") { $status = "SKIP"; $detail = $msg.Substring(6) }
        else                      { $status = "FAIL"; $detail = $msg }
    }
    $sw.Stop()
    $secs = [math]::Round($sw.Elapsed.TotalSeconds, 1)

    switch ($status) {
        "OK"   { Write-Host ("     [ OK ] {0}  ({1}s)" -f $Name, $secs) -ForegroundColor Green }
        "SKIP" { Write-Host ("     [SKIP] {0}  -- {1}"  -f $Name, $detail) -ForegroundColor Yellow }
        "FAIL" { Write-Host ("     [FAIL] {0}  -- {1}"  -f $Name, $detail) -ForegroundColor Red }
    }
    $script:Results.Add([pscustomobject]@{ Step=$Name; Status=$status; Detail=$detail; Seconds=$secs })
}

# ---- Console progress bar ---------------------------------------------------
# Draws (and re-draws in place) a bar like
#     Google Chrome  [##############......]  71.4%   82.1 / 115.0 MB  9.8 MB/s
# The transcript only gets a line per whole percent, so the log stays readable.
$script:_BarWidth = 30
$script:_CanRedraw = $true
try { $null = $Host.UI.RawUI.CursorPosition } catch { $script:_CanRedraw = $false }

function Format-Size {
    param([double]$Bytes)
    if ($Bytes -ge 1GB) { return ("{0:0.00} GB" -f ($Bytes / 1GB)) }
    if ($Bytes -ge 1MB) { return ("{0:0.0} MB"  -f ($Bytes / 1MB)) }
    if ($Bytes -ge 1KB) { return ("{0:0} KB"    -f ($Bytes / 1KB)) }
    return ("{0} B" -f [int]$Bytes)
}

function Write-ProgressBar {
    param([string]$Label, [double]$Percent, [string]$Right = "", [switch]$Done)
    if ($Percent -lt 0)   { $Percent = 0 }
    if ($Percent -gt 100) { $Percent = 100 }
    $fill = [int][math]::Round($script:_BarWidth * ($Percent / 100))
    $bar  = ("#" * $fill) + ("." * ($script:_BarWidth - $fill))
    $text = ("        {0,-22} [{1}] {2,5:0.0}%  {3}" -f $Label, $bar, $Percent, $Right)
    $color = if ($Done) { "Green" } else { "Cyan" }
    if ($script:_CanRedraw) {
        Write-Host ("`r" + $text.PadRight(96)) -NoNewline -ForegroundColor $color
        if ($Done) { Write-Host "" }
    } else {
        Write-Host $text -ForegroundColor $color
    }
}

# Marquee for downloads whose size the server does not report
function Write-SpinBar {
    param([string]$Label, [int]$Tick, [string]$Right = "")
    $pos  = $Tick % ($script:_BarWidth - 3)
    $bar  = ("." * $pos) + "###" + ("." * ($script:_BarWidth - 3 - $pos))
    $text = ("        {0,-22} [{1}]         {2}" -f $Label, $bar, $Right)
    if ($script:_CanRedraw) { Write-Host ("`r" + $text.PadRight(96)) -NoNewline -ForegroundColor Cyan }
    elseif ($Tick % 20 -eq 0) { Write-Host $text -ForegroundColor Cyan }
}

# Streaming download with the bar above. Writes to <OutFile>.part first so a
# half-finished file is never mistaken for a good installer.
function Invoke-Download {
    param([string]$Url, [string]$OutFile, [string]$Label = "downloading")

    try {
        [Net.ServicePointManager]::SecurityProtocol =
            [Net.SecurityProtocolType]::Tls12 -bor [Net.SecurityProtocolType]::Tls11 -bor [Net.SecurityProtocolType]::Tls
    } catch {}

    $part = "$OutFile.part"
    Remove-Item $part -Force -ErrorAction SilentlyContinue

    $req = [Net.HttpWebRequest]::Create($Url)
    $req.UserAgent         = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) KJEMS-Provision"
    $req.AllowAutoRedirect = $true
    $req.Timeout           = 60000
    $req.ReadWriteTimeout  = 180000
    $resp = $req.GetResponse()
    try {
        $total  = 0
        try { $total = [int64]$resp.ContentLength } catch {}
        $in  = $resp.GetResponseStream()
        $out = [IO.File]::Open($part, [IO.FileMode]::Create, [IO.FileAccess]::Write, [IO.FileShare]::None)
        try {
            $buf     = New-Object byte[] 262144
            $got     = [int64]0
            $lastPct = -1
            $tick    = 0
            $clock   = [Diagnostics.Stopwatch]::StartNew()
            while ($true) {
                $n = $in.Read($buf, 0, $buf.Length)
                if ($n -le 0) { break }
                $out.Write($buf, 0, $n)
                $got += $n
                $secs  = [math]::Max($clock.Elapsed.TotalSeconds, 0.001)
                $speed = Format-Size ($got / $secs)
                if ($total -gt 0) {
                    $pct = 100.0 * $got / $total
                    if ([int]$pct -ne $lastPct) {
                        $lastPct = [int]$pct
                        Write-ProgressBar $Label $pct ("{0} / {1}  {2}/s" -f (Format-Size $got), (Format-Size $total), $speed)
                    }
                } else {
                    $tick++
                    if ($tick % 4 -eq 0) { Write-SpinBar $Label $tick ("{0}  {1}/s" -f (Format-Size $got), $speed) }
                }
            }
            $clock.Stop()
            Write-ProgressBar $Label 100 ("{0}  done in {1:0}s" -f (Format-Size $got), $clock.Elapsed.TotalSeconds) -Done
        } finally { $out.Close(); $in.Close() }
    } finally { $resp.Close() }

    if (-not (Test-Path $part) -or (Get-Item $part).Length -eq 0) { throw "download produced an empty file" }
    Move-Item $part $OutFile -Force
    return $OutFile
}

# Download with a curl.exe fallback (some CDNs behave better with it)
function Get-Installer {
    param([string]$Url, [string]$OutFile, [string]$Label)
    try {
        return (Invoke-Download -Url $Url -OutFile $OutFile -Label $Label)
    } catch {
        $first = $_.Exception.Message
        Write-Host ("        {0,-22} retrying with curl..." -f $Label) -ForegroundColor DarkGray
        & curl.exe -sSL --fail --retry 2 -o "$OutFile" "$Url" 2>&1 | Out-Null
        if ((Test-Path $OutFile) -and (Get-Item $OutFile).Length -gt 0) { return $OutFile }
        throw "download failed: $first"
    }
}

# Runs an installer completely unattended: hidden window, no console inherited,
# a hard timeout, and a walk through the candidate silent-switch sets so we never
# fall back to an interactive UI that waits for a click or a keypress.
# A download that went wrong (an HTML error page, a truncated file) must not be
# handed to msiexec -- check the magic bytes first.
function Test-InstallerFile {
    param([string]$Path, [string]$Kind)
    if (-not (Test-Path $Path)) { return $false }
    $b = New-Object byte[] 8
    $fs = [IO.File]::OpenRead($Path)
    try { $n = $fs.Read($b, 0, 8) } finally { $fs.Close() }
    if ($n -lt 4) { return $false }
    if ($Kind -eq 'msi') {
        # MSI = OLE compound document: D0 CF 11 E0
        return ($b[0] -eq 0xD0 -and $b[1] -eq 0xCF -and $b[2] -eq 0x11 -and $b[3] -eq 0xE0)
    }
    return ($b[0] -eq 0x4D -and $b[1] -eq 0x5A)   # "MZ" = Windows executable
}

function Invoke-Installer {
    param(
        [string]$Source,
        [string]$Kind,
        [string[]]$ArgSets,
        [int]$TimeoutSec = 900
    )
    if (-not $ArgSets -or $ArgSets.Count -eq 0) { $ArgSets = @('') }
    $last = "no attempt made"

    foreach ($set in $ArgSets) {
        if ($Kind -eq 'msi') {
            $exe = "$env:SystemRoot\System32\msiexec.exe"
            $arg = ('/i "{0}" {1}' -f $Source, $set).Trim()
        } else {
            $exe = $Source
            $arg = "$set".Trim()
        }

        $sp = @{ FilePath = $exe; PassThru = $true; WindowStyle = 'Hidden' }
        if ($arg) { $sp.ArgumentList = $arg }
        $p = Start-Process @sp

        if (-not $p.WaitForExit($TimeoutSec * 1000)) {
            try { $p.Kill() } catch {}
            $last = "no response after ${TimeoutSec}s -- installer was killed"
            continue
        }
        $code = $p.ExitCode

        if ($code -eq 0)    { return "" }
        if ($code -eq 3010) { return "installed (reboot required)" }
        if ($code -eq 1641) { return "installed (installer requested a reboot)" }
        if ($code -eq 1638) { return "a newer version is already installed" }

        $last = "exit code $code"
        # These all mean "I do not understand this command line" -- the next set
        # in the list gets a turn. -536870911 (0xE0000001) is the Advanced
        # Installer bootstrapper's version of that. Anything else is a real
        # failure and stops the walk.
        if ($code -notin @(1, 2, 87, 1619, 1620, 1639, -536870911)) { break }
    }
    throw $last
}

# ---- Small helpers ----------------------------------------------------------
function Set-RegValue {
    param([string]$Path,[string]$Name,[string]$Type,$Value)
    if (-not (Test-Path $Path)) { New-Item -Path $Path -Force | Out-Null }
    New-ItemProperty -Path $Path -Name $Name -PropertyType $Type -Value $Value -Force | Out-Null
}

# Escapes a string for embedding in hand-built JSON
function ConvertTo-JsonText {
    param([string]$Text)
    ($Text -replace '\\', '\\') -replace '"', '\"'
}

function Get-UserSid {
    param([string]$UserName)
    return (Get-LocalUser -Name $UserName -ErrorAction Stop).SID.Value
}

# Runs a scriptblock with the user's hive loaded. Passes the registry root
# ("Registry::HKEY_USERS\<sid>") to the block. Only unloads if we loaded it.
function Use-UserHive {
    param([string]$Sid,[string]$NtUserDat,[scriptblock]$Body)
    $hiveArg = "HKU\$Sid"
    $loaded  = $false
    if (-not (Test-Path "Registry::HKEY_USERS\$Sid")) {
        if (-not (Test-Path $NtUserDat)) { throw "NTUSER.DAT not found: $NtUserDat" }
        & reg.exe load $hiveArg "$NtUserDat" | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "reg load failed for $NtUserDat (exit $LASTEXITCODE)" }
        $loaded = $true
        Start-Sleep -Milliseconds 500
    }
    try {
        & $Body "Registry::HKEY_USERS\$Sid"
    }
    finally {
        if ($loaded) {
            [GC]::Collect(); [GC]::WaitForPendingFinalizers(); Start-Sleep -Milliseconds 700
            & reg.exe unload $hiveArg | Out-Null
            if ($LASTEXITCODE -ne 0) {
                Start-Sleep -Milliseconds 1000
                & reg.exe unload $hiveArg | Out-Null
            }
        }
    }
}

function Read-NewPassword {
    param([string]$Prompt, [switch]$AllowEmpty)
    while ($true) {
        $p1 = Read-Host "$Prompt" -AsSecureString
        $p2 = Read-Host "  Confirm password"           -AsSecureString
        $b1 = [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($p1))
        $b2 = [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($p2))
        if ([string]::IsNullOrEmpty($b1)) {
            if ($AllowEmpty -and [string]::IsNullOrEmpty($b2)) { return $null }
            Write-Host "  Password cannot be empty. Try again." -ForegroundColor Yellow; continue
        }
        if ($b1 -ne $b2)                  { Write-Host "  Passwords did not match. Try again."  -ForegroundColor Yellow; continue }
        return $p1
    }
}

function Ensure-Shortcut {
    param([string]$Exe,[string]$Name)
    $dir = Join-Path $env:ProgramData "Microsoft\Windows\Start Menu\Programs"
    $lnk = Join-Path $dir "$Name.lnk"
    if (-not (Test-Path $lnk)) {
        $sh = New-Object -ComObject WScript.Shell
        $sc = $sh.CreateShortcut($lnk)
        $sc.TargetPath       = $Exe
        $sc.WorkingDirectory = Split-Path $Exe
        $sc.Save()
    }
    return $lnk
}

function Get-UninstallInfo {
    param([string]$NamePattern)
    foreach ($k in @(
        "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*",
        "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*")) {
        $hit = Get-ItemProperty $k -ErrorAction SilentlyContinue |
               Where-Object { $_.DisplayName -like "*$NamePattern*" } | Select-Object -First 1
        if ($hit) { return $hit }
    }
    return $null
}

# Get-UninstallInfo returns the first match; this returns them ALL, across the
# 64-bit, 32-bit and per-user uninstall keys.
function Get-UninstallEntries {
    param([string]$NamePattern)
    $hits = @()
    foreach ($k in @(
        "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*",
        "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*",
        "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*")) {
        $hits += Get-ItemProperty $k -ErrorAction SilentlyContinue |
                 Where-Object { $_.DisplayName -like "*$NamePattern*" }
    }
    return $hits
}

# Splits an UninstallString into the program and its arguments
function Split-UninstallString {
    param([string]$Cmd)
    $Cmd = "$Cmd".Trim()
    if ($Cmd -match '^"([^"]+)"\s*(.*)$')   { return @($Matches[1], $Matches[2].Trim()) }
    if ($Cmd -match '^(.+?\.exe)\s*(.*)$')  { return @($Matches[1], $Matches[2].Trim()) }
    return @($Cmd, "")
}

# Runs an uninstaller unattended: hidden, timed out, walking a list of silent
# switches so a UI never opens and nothing waits for a click.
function Invoke-Uninstaller {
    param([string]$Exe, [string]$BaseArgs, [string[]]$ExtraArgSets, [int]$TimeoutSec = 180)
    $last = "no attempt made"
    foreach ($extra in $ExtraArgSets) {
        $a = ("$BaseArgs $extra").Trim()
        $sp = @{ FilePath = $Exe; PassThru = $true; WindowStyle = 'Hidden' }
        if ($a) { $sp.ArgumentList = $a }
        try { $p = Start-Process @sp } catch { $last = $_.Exception.Message; continue }

        if (-not $p.WaitForExit($TimeoutSec * 1000)) {
            try { $p.Kill() } catch {}
            $last = "no response after ${TimeoutSec}s"
            continue
        }
        $code = $p.ExitCode
        # 1605/1614 = the product is already gone, which is the result we want
        if ($code -in @(0, 3010, 1641, 1605, 1614)) { return $code }
        $last = "exit code $code"
    }
    throw $last
}

# Completely remove a local account: the account itself + every profile
# (incl. orphaned/temp), its ProfileList entry, and its C:\Users folder(s).
function Remove-UserAndProfiles {
    param([string]$Name)
    if (-not $Name) { return }
    $live = Get-CimInstance Win32_UserProfile -ErrorAction SilentlyContinue |
        Where-Object { $_.Loaded -and $_.LocalPath -like "C:\Users\$Name*" }
    if ($live) { throw "$Name is signed in -- sign it out, then re-run" }

    if (Get-LocalUser -Name $Name -ErrorAction SilentlyContinue) {
        Remove-LocalUser -Name $Name -ErrorAction SilentlyContinue
    }
    Get-CimInstance Win32_UserProfile -ErrorAction SilentlyContinue |
        Where-Object { $_.LocalPath -like "C:\Users\$Name*" } |
        ForEach-Object { Remove-CimInstance -InputObject $_ -ErrorAction SilentlyContinue }
    $pl = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList"
    Get-ChildItem $pl | ForEach-Object {
        $img = (Get-ItemProperty $_.PSPath -ErrorAction SilentlyContinue).ProfileImagePath
        if ($img -like "C:\Users\$Name*") { Remove-Item $_.PSPath -Recurse -Force -ErrorAction SilentlyContinue }
    }
    Get-ChildItem "C:\Users" -Directory -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -like "$Name*" } |
        ForEach-Object { Remove-Item $_.FullName -Recurse -Force -ErrorAction SilentlyContinue }
}

function Get-JabraExe {
    $p = @(
        "C:\Program Files (x86)\Jabra\Direct6\jabra-direct.exe",
        "C:\Program Files\Jabra\Direct6\jabra-direct.exe",
        "C:\Program Files (x86)\Jabra\Direct\jabra-direct.exe",
        "C:\Program Files\Jabra\Direct\jabra-direct.exe"
    ) | Where-Object { Test-Path $_ } | Select-Object -First 1
    if ($p) { return $p }
    foreach ($root in @("C:\Program Files (x86)\Jabra", "C:\Program Files\Jabra")) {
        if (-not (Test-Path $root)) { continue }
        $p = Get-ChildItem $root -Recurse -Filter "*.exe" -ErrorAction SilentlyContinue |
             Where-Object { $_.Name -match 'jabra[- ]?direct\.exe$' } |
             Select-Object -First 1 -ExpandProperty FullName
        if ($p) { return $p }
    }
    $info = Get-UninstallInfo "Jabra Direct"
    if ($info -and $info.InstallLocation -and (Test-Path $info.InstallLocation)) {
        return (Get-ChildItem $info.InstallLocation -Recurse -Filter "*.exe" -ErrorAction SilentlyContinue |
                Where-Object { $_.Name -match 'jabra' -and $_.Name -notmatch 'updat|uninst|crash|report|setup' } |
                Select-Object -First 1 -ExpandProperty FullName)
    }
    return $null
}

# The copy of Sonaline installed for everyone (the MSI), never a per-user one
function Get-SonalineExe {
    $p = Join-Path $env:ProgramFiles "Sonaline\Sonaline.exe"
    if (Test-Path $p) { return $p }
    return $null
}

# ProductVersion of an .msi file; $null if it cannot be read
function Get-MsiVersion {
    param([string]$Path)
    $wi = $null; $db = $null; $view = $null; $rec = $null
    try {
        $wi   = New-Object -ComObject WindowsInstaller.Installer
        $db   = $wi.GetType().InvokeMember("OpenDatabase", "InvokeMethod", $null, $wi, @($Path, 0))
        $sql  = "SELECT ``Value`` FROM ``Property`` WHERE ``Property``='ProductVersion'"
        $view = $db.GetType().InvokeMember("OpenView", "InvokeMethod", $null, $db, @($sql))
        $view.GetType().InvokeMember("Execute", "InvokeMethod", $null, $view, $null) | Out-Null
        $rec  = $view.GetType().InvokeMember("Fetch", "InvokeMethod", $null, $view, $null)
        $ver  = $rec.GetType().InvokeMember("StringData", "GetProperty", $null, $rec, @(1))
        $view.GetType().InvokeMember("Close", "InvokeMethod", $null, $view, $null) | Out-Null
        return "$ver"
    } catch { return $null }
    finally {
        # Let go of the file, or msiexec finds it locked
        foreach ($o in @($rec, $view, $db, $wi)) {
            if ($o) { [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($o) }
        }
    }
}

# Version in the file name a download link answers with (Sonaline-1.1.9.msi),
# without downloading it; $null if it does not say
function Get-UrlVersion {
    param([string]$Url)
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $req = [Net.HttpWebRequest]::Create($Url)
        $req.Method = "HEAD"; $req.Timeout = 30000
        $resp = $req.GetResponse()
        try { $cd = "$($resp.Headers['Content-Disposition'])" } finally { $resp.Close() }
        if ($cd -match '(\d+\.\d+\.\d+(\.\d+)?)') { return $Matches[1] }
    } catch {}
    return $null
}

# "1.1.9" and "1.1.9.0" are the same version, which [version] does not think
function Test-NewerVersion {
    param([string]$Candidate, [string]$Installed)
    $v = foreach ($t in @($Candidate, $Installed)) {
        $n = @([regex]::Matches($t, '\d+') | ForEach-Object { [int]$_.Value })
        while ($n.Count -lt 4) { $n += 0 }
        New-Object Version($n[0], $n[1], $n[2], $n[3])
    }
    return ($v[0] -gt $v[1])
}

# Is this PC's Chrome enrolled in Chrome Enterprise Core? Chrome keeps the proof
# in one of these two places (chromium: InstallUtil::GetCloudManagementDmTokenLocation)
function Test-ChromeEnrolled {
    foreach ($k in @("HKLM:\SOFTWARE\WOW6432Node\Google\Enrollment", "HKLM:\SOFTWARE\Google\Chrome\Enrollment")) {
        $v = (Get-ItemProperty -Path $k -Name "dmtoken" -ErrorAction SilentlyContinue).dmtoken
        if ($v -and $v.Length -gt 0) { return $true }
    }
    return $false
}

# Are the extension's two files in place, with the right ID?
function Test-PttFiles {
    $xml = Join-Path $PttDir "ptt-side-buttons.xml"
    $crx = Join-Path $PttDir "ptt-side-buttons.crx"
    if (-not (Test-Path $xml) -or -not (Test-Path $crx)) { return $false }
    if ((Get-Item $crx).Length -lt 1000) { return $false }
    return ((Get-Content $xml -Raw) -match $PttExtensionId)
}

# Silently uninstalls every program whose name contains $NamePattern
function Uninstall-Program {
    param([string]$NamePattern)
    $done = @()
    foreach ($e in (Get-UninstallEntries $NamePattern)) {
        $cmd = if ($e.QuietUninstallString) { "$($e.QuietUninstallString)" } else { "$($e.UninstallString)" }
        if (-not $cmd) { continue }
        $parts = Split-UninstallString $cmd
        $exe   = $parts[0]; $uArgs = $parts[1]
        if ($uArgs -match '(\{[0-9A-Fa-f\-]{36}\})') {
            $exe = "$env:SystemRoot\System32\msiexec.exe"
            $uArgs = "/x $($Matches[1])"; $sets = @('/qn /norestart')
        }
        elseif ($e.QuietUninstallString)                          { $sets = @('') }
        elseif ((Split-Path $exe -Leaf) -match '^unins\d*\.exe$') { $sets = @('/VERYSILENT /NORESTART /SUPPRESSMSGBOXES') }
        else                                                      { $sets = @('/S', '/exenoui /qn', '/quiet') }
        Invoke-Uninstaller -Exe $exe -BaseArgs $uArgs -ExtraArgSets $sets | Out-Null
        $done += "$($e.DisplayName)"
    }
    return ($done | Sort-Object -Unique)
}

function Test-AppInstalled {
    param([string]$NamePattern)
    $keys = @(
        "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*",
        "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*",
        "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*"
    )
    foreach ($k in $keys) {
        $hit = Get-ItemProperty $k -ErrorAction SilentlyContinue |
               Where-Object { $_.DisplayName -like "*$NamePattern*" }
        if ($hit) { return $true }
    }
    return $false
}

# =============================================================================
#  START
# =============================================================================
try { $Host.UI.RawUI.BackgroundColor = 'Black'; $Host.UI.RawUI.ForegroundColor = 'Gray'; Clear-Host } catch {}
Write-Banner "KJ EMS Kiosk Provisioning   |   $(Get-Date -Format 'yyyy-MM-dd HH:mm')"
Write-Host   "  Log file: $LogFile" -ForegroundColor DarkGray
Write-Host   ""

# Ask for the admin password only if the admin account doesn't already exist
# (typed twice, hidden, never written to the log/file)
$SharedSecurePassword = $null
if (Get-LocalUser -Name $AdminUser -ErrorAction SilentlyContinue) {
    $AdminSecurePassword = $null
    Write-Host ("  Admin account '{0}' already exists -- keeping its current password." -f $AdminUser) -ForegroundColor Yellow

    # We do not know the existing admin password, so ask for the one to put on
    # the shared accounts (blank = leave them exactly as they are).
    $sharedPresent = @($SharedPasswordUsers | Where-Object { $_ -and (Get-LocalUser -Name $_ -ErrorAction SilentlyContinue) })
    if ($sharedPresent.Count) {
        Write-Host ("  Local account(s) {0} should share '{1}'s password." -f ($sharedPresent -join ", "), $AdminUser) -ForegroundColor Yellow
        Write-Host  "  Type that password, or just press Enter twice to leave them untouched." -ForegroundColor DarkGray
        $SharedSecurePassword = Read-NewPassword ("  Password for " + ($sharedPresent -join ", ")) -AllowEmpty
    }
} else {
    $AdminSecurePassword  = Read-NewPassword "  Enter a password for the new admin account '$AdminUser'"
    $SharedSecurePassword = $AdminSecurePassword
}

# Chrome enrollment token: file next to the script, else ask once (hidden, so it
# does not end up in the log). Not needed when this PC is already enrolled.
$ChromeToken = ""
if (-not (Test-ChromeEnrolled)) {
    if (Test-Path $ChromeTokenFile) { $ChromeToken = "$(Get-Content $ChromeTokenFile -TotalCount 1)".Trim() }
    else {
        Write-Host "  Chrome enrollment token, for the PTT Side Buttons extension (Enter = skip, keep Lexip)" -ForegroundColor Yellow
        $sec = Read-Host "  Token" -AsSecureString
        $ChromeToken = (New-Object Net.NetworkCredential("", $sec)).Password.Trim()
    }
}

# -----------------------------------------------------------------------------
# 1. Relax password policy
# -----------------------------------------------------------------------------
Write-Banner "1. Password policy"
Invoke-Step "Relax local password policy" {
    $cfg = "$env:TEMP\kjems_secpol.cfg"
    $sdb = "$env:TEMP\kjems_secpol.sdb"
    secedit /export /cfg $cfg /areas SECURITYPOLICY | Out-Null
    $c = Get-Content $cfg
    $c = $c -replace "PasswordHistorySize = \d+",  "PasswordHistorySize = 0"
    $c = $c -replace "MaximumPasswordAge = \d+",   "MaximumPasswordAge = -1"
    $c = $c -replace "MinimumPasswordAge = \d+",   "MinimumPasswordAge = 0"
    $c = $c -replace "MinimumPasswordLength = \d+", "MinimumPasswordLength = 0"
    $c = $c -replace "PasswordComplexity = \d+",   "PasswordComplexity = 0"
    $c = $c -replace "ClearTextPassword = \d+",    "ClearTextPassword = 0"
    Set-Content -Path $cfg -Value $c -Force
    secedit /configure /db $sdb /cfg $cfg /areas SECURITYPOLICY /overwrite /quiet | Out-Null
    Remove-Item $cfg,$sdb -ErrorAction SilentlyContinue
    & "$env:SystemRoot\System32\net.exe" accounts /minpwlen:0 /maxpwage:unlimited /minpwage:0 | Out-Null
}

Invoke-Step "Remove leftover Local Group Policy (old ADMX / ManageEngine)" {
    if (-not $RemoveLocalGroupPolicy) { Skip-Step "disabled in config" }
    $removed = @()
    foreach ($f in @(
        "$env:SystemRoot\System32\GroupPolicy\User\Registry.pol",
        "$env:SystemRoot\System32\GroupPolicy\Machine\Registry.pol")) {
        if (Test-Path $f) {
            Copy-Item $f "$f.kjems-bak" -Force -ErrorAction SilentlyContinue   # backup first
            Remove-Item $f -Force -ErrorAction Stop
            $removed += ((Split-Path (Split-Path $f -Parent) -Leaf) + "\Registry.pol")
        }
    }
    # Per-user local GPOs (rare), if present
    Get-ChildItem "$env:SystemRoot\System32\GroupPolicyUsers" -Directory -ErrorAction SilentlyContinue | ForEach-Object {
        $rp = Join-Path $_.FullName "User\Registry.pol"
        if (Test-Path $rp) { Remove-Item $rp -Force -ErrorAction SilentlyContinue; $removed += "$($_.Name)\User\Registry.pol" }
    }
    if ($removed.Count -eq 0) { Skip-Step "no leftover Local GPO found" }
    & gpupdate.exe /force 2>&1 | Out-Null
    "removed + gpupdate: " + ($removed -join ", ")
}

# -----------------------------------------------------------------------------
# 2 & 3. Create accounts (skip if they already exist)
# -----------------------------------------------------------------------------
Write-Banner "2. Local accounts"

Invoke-Step "Remove legacy dispatcher account(s)" {
    $done = @()
    foreach ($u in $LegacyDispatcherUsers) {
        if (-not $u -or $u -eq $DispatcherUser) { continue }
        $exists = (Get-LocalUser -Name $u -ErrorAction SilentlyContinue) -or
                  (Get-ChildItem "C:\Users" -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -like "$u*" })
        if ($exists) { Remove-UserAndProfiles $u; $done += $u }
    }
    if (-not $done.Count) { Skip-Step "no legacy accounts present" }
    "fully removed: " + ($done -join ", ")
}

Invoke-Step "Deep-clean dispatcher profile (-ResetDispatcher)" {
    if (-not $ResetDispatcher) { Skip-Step "not requested" }
    Remove-UserAndProfiles $DispatcherUser
    "purged '$DispatcherUser' account + all its profiles/folders/ProfileList entries -- a clean profile is created next"
}

Invoke-Step "Create admin account '$AdminUser'" {
    if (Get-LocalUser -Name $AdminUser -ErrorAction SilentlyContinue) { Skip-Step "already exists" }
    New-LocalUser -Name $AdminUser -Password $AdminSecurePassword -FullName $AdminFullName `
        -AccountNeverExpires -PasswordNeverExpires -ErrorAction Stop | Out-Null
    Add-LocalGroupMember -Group "Administrators" -Member $AdminUser -ErrorAction SilentlyContinue
    Add-LocalGroupMember -Group "Users"          -Member $AdminUser -ErrorAction SilentlyContinue
}

Invoke-Step "Create dispatcher account '$DispatcherUser'" {
    if (Get-LocalUser -Name $DispatcherUser -ErrorAction SilentlyContinue) { Skip-Step "already exists" }
    if ([string]::IsNullOrEmpty($DispatcherPassword)) {
        New-LocalUser -Name $DispatcherUser -NoPassword -FullName $DispatcherFullName `
            -AccountNeverExpires -ErrorAction Stop | Out-Null
    } else {
        $sec = ConvertTo-SecureString $DispatcherPassword -AsPlainText -Force
        New-LocalUser -Name $DispatcherUser -Password $sec -FullName $DispatcherFullName `
            -AccountNeverExpires -PasswordNeverExpires -ErrorAction Stop | Out-Null
    }
    Add-LocalGroupMember -Group "Users" -Member $DispatcherUser -ErrorAction SilentlyContinue
    Set-LocalUser -Name $DispatcherUser -PasswordNeverExpires $true -ErrorAction SilentlyContinue
}

# -----------------------------------------------------------------------------
# 4. Set passwords / never expires (also fixes existing accounts)
# -----------------------------------------------------------------------------
Invoke-Step "Apply passwords + never-expires" {
    if (Get-LocalUser -Name $AdminUser -ErrorAction SilentlyContinue) {
        if ($AdminSecurePassword) {
            Set-LocalUser -Name $AdminUser -Password $AdminSecurePassword -PasswordNeverExpires $true -ErrorAction Stop
        } else {
            Set-LocalUser -Name $AdminUser -PasswordNeverExpires $true -ErrorAction Stop
        }
    }
    if (Get-LocalUser -Name $DispatcherUser -ErrorAction SilentlyContinue) {
        if ([string]::IsNullOrEmpty($DispatcherPassword)) {
            Set-LocalUser -Name $DispatcherUser -Password (New-Object System.Security.SecureString) -PasswordNeverExpires $true -ErrorAction Stop
        } else {
            $sec = ConvertTo-SecureString $DispatcherPassword -AsPlainText -Force
            Set-LocalUser -Name $DispatcherUser -Password $sec -PasswordNeverExpires $true -ErrorAction Stop
        }
        # Update the display name too (create step is skipped for existing accounts)
        Set-LocalUser -Name $DispatcherUser -FullName $DispatcherFullName -ErrorAction SilentlyContinue
    }
}

Invoke-Step "Give extra local account(s) the same password as '$AdminUser'" {
    if (-not $SharedPasswordUsers -or $SharedPasswordUsers.Count -eq 0) { Skip-Step "none configured" }
    if (-not $SharedSecurePassword) { Skip-Step "no password entered this run -- accounts left untouched" }
    $done = @()
    foreach ($u in $SharedPasswordUsers) {
        if (-not $u -or $u -eq $AdminUser -or $u -eq $DispatcherUser) { continue }
        if (-not (Get-LocalUser -Name $u -ErrorAction SilentlyContinue)) { continue }
        Set-LocalUser -Name $u -Password $SharedSecurePassword -PasswordNeverExpires $true -ErrorAction Stop
        $done += $u
    }
    if (-not $done.Count) { Skip-Step "no such local account on this PC" }
    "same password as '$AdminUser' applied to: " + ($done -join ", ")
}

# -----------------------------------------------------------------------------
# 5. Materialize dispatcher profile on disk (no interactive logon needed)
# -----------------------------------------------------------------------------
Write-Banner "3. Dispatcher profile"

Invoke-Step "Create dispatcher profile on disk" {
    $sid = Get-UserSid $DispatcherUser
    $profileDir = Join-Path "C:\Users" $DispatcherUser
    if (Test-Path (Join-Path $profileDir "NTUSER.DAT")) { Skip-Step "profile already exists" }
    $sb  = New-Object System.Text.StringBuilder 260
    $res = [KJEMS.ProfileHelper]::CreateProfile($sid, $DispatcherUser, $sb, $sb.Capacity)
    # 0 = success ; 0x800700B7 (-2147024713) = already exists
    if ($res -ne 0 -and $res -ne -2147024713) {
        throw ("CreateProfile failed: 0x{0:X8}" -f $res)
    }
    Start-Sleep -Seconds 1
}

# Resolve dispatcher paths for later steps
$DispSid        = $null
try { $DispSid = Get-UserSid $DispatcherUser } catch {}
$DispProfile    = Join-Path "C:\Users" $DispatcherUser
$DispNtUser     = Join-Path $DispProfile "NTUSER.DAT"
$DispChromeDef  = Join-Path $DispProfile "AppData\Local\Google\Chrome\User Data\Default"
$DispStartup    = Join-Path $DispProfile "AppData\Roaming\Microsoft\Windows\Start Menu\Programs\Startup"
$WallpaperDest  = Join-Path $LogDir "kjems-wallpaper.png"

Invoke-Step "Scrub leftover kiosk lockdown policies (ManageEngine/GPO)" {
    if (-not $DispSid) { Skip-Step "no dispatcher profile yet" }
    Use-UserHive -Sid $DispSid -NtUserDat $DispNtUser -Body {
        param($root)
        # Old ManageEngine/GPO lockdown accumulates in these two keys
        # (NoPinningToTaskbar, DisableControlCenter, NoRun, NoDesktop, LockTaskbar,
        # HideTaskViewButton, ...) and breaks the taskbar + volume flyout. Wipe
        # both keys entirely; our later steps re-add ONLY the values we want
        # (SettingsPageVisibility, DisallowRun, StartLayoutFile).
        foreach ($k in @(
            "$root\Software\Policies\Microsoft\Windows\Explorer",
            "$root\Software\Microsoft\Windows\CurrentVersion\Policies\Explorer")) {
            Remove-Item -Path $k -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
    "wiped leftover Explorer lockdown policies (taskbar pinning / volume / Start)"
}

# -----------------------------------------------------------------------------
# 6. Install software
# -----------------------------------------------------------------------------
Write-Banner "4. Software installation"
if (-not (Test-Path $InstallersDir)) { New-Item -Path $InstallersDir -ItemType Directory -Force | Out-Null }

foreach ($app in $Software) {
    Invoke-Step "Install $($app.Name)" {
        $localFile = Join-Path $InstallersDir $app.File
        if ($app.Upgrade) {
            # Get-UninstallInfo reads HKLM only: a copy somebody installed for
            # themselves does not count as installed
            $have = Get-UninstallInfo $app.Detect
            if ($have) {
                $new = if (Test-Path $localFile) { Get-MsiVersion $localFile } else { Get-UrlVersion $app.Url }
                if (-not $new) { Skip-Step "$($have.DisplayVersion) installed; could not tell whether there is a newer one" }
                if (-not (Test-NewerVersion $new "$($have.DisplayVersion)")) { Skip-Step "$($have.DisplayVersion) already installed" }
                Write-Host ("        {0,-22} upgrading {1} -> {2}" -f $app.Name, $have.DisplayVersion, $new) -ForegroundColor DarkGray
            }
        }
        elseif (Test-AppInstalled $app.Detect) { Skip-Step "already installed" }

        # Locate a source: prefer a local file, else download the URL
        $source    = $null
        if (Test-Path $localFile) {
            $source = $localFile
        }
        elseif ($app.Url) {
            $source = Join-Path $env:TEMP $app.File
            $source = Get-Installer -Url $app.Url -OutFile $source -Label $app.Name
        }
        else {
            Skip-Step "no installer -- put '$($app.File)' in $InstallersDir or set a Url"
        }

        if (-not (Test-InstallerFile $source $app.Kind)) {
            throw "'$([IO.Path]::GetFileName($source))' is not a valid $($app.Kind) installer (bad download?)"
        }

        # An upgrade cannot replace files that are in use
        if ($app.Upgrade) {
            foreach ($n in @($app.StopAfter)) { Get-Process -Name $n -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue }
        }

        # Install -- silent, hidden, timed out; never waits for input
        Write-Host ("        {0,-22} installing..." -f $app.Name) -ForegroundColor DarkGray
        $result = Invoke-Installer -Source $source -Kind $app.Kind -ArgSets $app.ArgsList

        # Nothing is allowed to start running during provisioning -- the apps come
        # up at the dispatcher's login, not now. Close whatever the installer ran.
        foreach ($n in @($app.StopAfter)) {
            if ($n) { Get-Process -Name $n -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue }
        }
        $result
    }
}

Invoke-Step "Close anything the installers started" {
    # Provisioning must not leave programs running -- Jabra Direct and Sonaline
    # like to launch themselves at the end of their installer. They come up at
    # the dispatcher's login instead, from their own logon tasks.
    $stop = @(
        'jabra-direct','JabraDirect','JabraChromeHost','JabraSDKService','JabraDeviceService',
        'lcp','LexipControlSoftware','Lexip',
        'BriaEnterprise','Bria','Sonaline',
        'chrome','msedge','GoogleUpdate','OneDrive'
    )
    $killed = @()
    foreach ($n in $stop) {
        Get-Process -Name $n -ErrorAction SilentlyContinue | ForEach-Object {
            try { Stop-Process -Id $_.Id -Force -ErrorAction Stop; $killed += $_.ProcessName } catch {}
        }
    }
    if (-not $killed.Count) { "nothing was left running" }
    else { "closed: " + (($killed | Sort-Object -Unique) -join ", ") }
}

Invoke-Step "Uninstall remote-access tools (TeamViewer, AnyDesk, Radmin, RustDesk)" {
    if (-not $RemoteToolsToRemove -or $RemoteToolsToRemove.Count -eq 0) { Skip-Step "none configured" }

    $removed = @(); $problems = @(); $seen = @()
    foreach ($name in $RemoteToolsToRemove) {
        foreach ($e in (Get-UninstallEntries $name)) {
            $display = "$($e.DisplayName)"
            if (-not $display) { continue }

            # Never touch our own support tool
            $keep = $false
            foreach ($k in $RemoteToolsKeep) { if ($display -like "*$k*") { $keep = $true } }
            if ($keep) { continue }
            if ($seen -contains $display) { continue }
            $seen += $display

            # Stop it before pulling it out from under itself
            foreach ($pn in @('TeamViewer','TeamViewer_Service','tv_w32','tv_x64','AnyDesk',
                              'rustdesk','radmin','rserver3','UltraViewer_Desktop','Supremo')) {
                Get-Process -Name $pn -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
            }

            $cmd   = if ($e.QuietUninstallString) { "$($e.QuietUninstallString)" } else { "$($e.UninstallString)" }
            $quiet = [bool]$e.QuietUninstallString
            if (-not $cmd) { $problems += "$display (no uninstall string)"; continue }

            $parts = Split-UninstallString $cmd
            $exe   = $parts[0]
            $uArgs = $parts[1]

            # Put the switch the installer most likely understands first -- a wrong
            # guess costs a whole timeout while a hidden GUI sits there waiting.
            #   unins###.exe          -> Inno Setup      -> /VERYSILENT
            #   already has --remove/--uninstall -> AnyDesk / RustDesk -> --silent
            #   anything else         -> NSIS (TeamViewer) -> /S
            $exeLeaf = Split-Path $exe -Leaf
            if ($exeLeaf -match '^unins\d*\.exe$') {
                $sets = @('/VERYSILENT /NORESTART /SUPPRESSMSGBOXES', '/SILENT', '/S', '')
            } elseif ($uArgs -match '--remove|--uninstall') {
                $sets = @('--silent', '/S', '/quiet', '')
            } else {
                $sets = @('/S', '--silent', '/silent', '/quiet', '/VERYSILENT /NORESTART', '')
            }

            # An MSI product: rewrite /I{GUID} as a silent /X{GUID}
            if ($uArgs -match '(\{[0-9A-Fa-f\-]{36}\})') {
                $exe   = "$env:SystemRoot\System32\msiexec.exe"
                $uArgs = "/x $($Matches[1])"
                $sets  = @('/qn /norestart', '/quiet /norestart')
                $quiet = $false
            }
            if ($quiet) { $sets = @('') }

            try {
                Invoke-Uninstaller -Exe $exe -BaseArgs $uArgs -ExtraArgSets $sets | Out-Null
                $removed += $display
            } catch {
                $problems += "$display ($($_.Exception.Message))"
            }
        }
    }

    if (-not $removed.Count -and -not $problems.Count) { Skip-Step "none of them are installed" }
    $msg = @()
    if ($removed.Count)  { $msg += "uninstalled: " + ($removed -join ", ") }
    if ($problems.Count) { $msg += "still present: " + ($problems -join "; ") + " (blocked for the dispatcher regardless)" }
    $msg -join "  |  "
}

# -----------------------------------------------------------------------------
# 7. Chrome kiosk policy  (DISPATCHER ONLY)
# -----------------------------------------------------------------------------
Write-Banner "5. Chrome kiosk lockdown (dispatcher only)"
Invoke-Step "Copy the PTT Side Buttons extension onto this PC" {
    if (-not (Test-Path $PttDir)) { New-Item -Path $PttDir -ItemType Directory -Force | Out-Null }
    # .crx first, so the .xml never announces a version that is not there yet
    foreach ($f in @("ptt-side-buttons.crx", "ptt-side-buttons.xml")) {
        $src = @((Join-Path $ScriptDir $f), (Join-Path $InstallersDir $f)) | Where-Object { Test-Path $_ } | Select-Object -First 1
        $dst = Join-Path $PttDir $f
        if ($src) { Copy-Item $src $dst -Force }
        else      { Get-Installer -Url "$PttDownloadUrl/$f" -OutFile $dst -Label $f | Out-Null }
    }
    if (-not (Test-PttFiles)) { throw "the extension files in $PttDir are incomplete or have a different ID" }
    $PttDir
}

Invoke-Step "Enroll Chrome in Chrome Enterprise Core" {
    if (Test-ChromeEnrolled) { Skip-Step "already enrolled" }
    if (-not $ChromeToken)   { throw "no enrollment token -- put it in chrome-token.txt next to this script and re-run" }
    $chrome = @(
        "C:\Program Files\Google\Chrome\Application\chrome.exe",
        "C:\Program Files (x86)\Google\Chrome\Application\chrome.exe"
    ) | Where-Object { Test-Path $_ } | Select-Object -First 1
    if (-not $chrome) { throw "Chrome is not installed" }

    # Machine-wide; enrolling by itself sets no restrictions for the admin
    Set-RegValue "HKLM:\SOFTWARE\Policies\Google\Chrome" "CloudManagementEnrollmentToken" String $ChromeToken

    # Chrome can only save its enrollment THROUGH the Google updater service. An
    # earlier run of this script disabled that, so switch it back on for now; the
    # "Disable updaters" step further down turns it off again.
    Get-Service -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -like "gupdate*" -or $_.Name -like "GoogleUpdater*" } |
        ForEach-Object { Set-Service $_.Name -StartupType Manual -ErrorAction SilentlyContinue }

    # Chrome enrolls when it starts: open it once with a temporary profile, wait,
    # close it again.
    Write-Host "        Chrome opens for a moment to enroll -- leave it alone, it closes by itself" -ForegroundColor DarkGray
    Get-Process chrome -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    $tmp = Join-Path $env:TEMP "kjems-chrome-enroll"
    Start-Process -FilePath $chrome -ArgumentList ('--user-data-dir="{0}" --no-first-run --no-default-browser-check about:blank' -f $tmp)
    $clock = [Diagnostics.Stopwatch]::StartNew()
    while (-not (Test-ChromeEnrolled) -and $clock.Elapsed.TotalSeconds -lt 90) { Start-Sleep -Seconds 2 }
    Get-Process chrome -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 1
    Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue

    if (-not (Test-ChromeEnrolled)) { throw "Chrome did not enroll within 90s -- wrong or revoked token, or no internet" }
    "enrolled"
}

Invoke-Step "Apply Chrome policy to $DispatcherUser" {
    if (-not $DispSid) { throw "dispatcher SID not found" }
    Get-Process chrome -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue

    Use-UserHive -Sid $DispSid -NtUserDat $DispNtUser -Body {
        param($root)
        $base = "$root\Software\Policies\Google\Chrome"
        New-Item -Path $base -Force | Out-Null

        # Allowlist
        $allow = "$base\URLAllowlist"
        Remove-Item $allow -Recurse -Force -ErrorAction SilentlyContinue
        New-Item -Path $allow -Force | Out-Null
        $i = 1; foreach ($s in $ChromeAllowedSites) { Set-RegValue $allow "$i" String $s; $i++ }

        # Blocklist (everything not on the allowlist)
        $block = "$base\URLBlocklist"
        Remove-Item $block -Recurse -Force -ErrorAction SilentlyContinue
        New-Item -Path $block -Force | Out-Null
        Set-RegValue $block "1" String "*"

        # Force-install + pin extensions
        $force = "$base\ExtensionInstallForcelist"
        Remove-Item $force -Recurse -Force -ErrorAction SilentlyContinue
        New-Item -Path $force -Force | Out-Null
        $i = 1; foreach ($ext in $ChromeExtensionIds) {
            $from = if ($ChromeExtensionUpdateUrls[$ext]) { $ChromeExtensionUpdateUrls[$ext] } else { $ChromeWebStoreUpdateUrl }
            Set-RegValue $force "$i" String "$ext;$from"; $i++
            $ep = "$base\Extensions\$ext"; New-Item -Path $ep -Force | Out-Null
            Set-RegValue $ep "ToolbarPin" String "force_pinned"
        }

        # Tabs Chrome must never discard to save memory
        $awake = "$base\TabDiscardingExceptions"
        Remove-Item $awake -Recurse -Force -ErrorAction SilentlyContinue
        New-Item -Path $awake -Force | Out-Null
        $i = 1; foreach ($s in $ChromeKeepAwakeSites) { Set-RegValue $awake "$i" String $s; $i++ }

        # Startup / new tab / home
        Set-RegValue $base "RestoreOnStartup" DWord 4
        $su = "$base\RestoreOnStartupURLs"
        Remove-Item $su -Recurse -Force -ErrorAction SilentlyContinue
        New-Item -Path $su -Force | Out-Null
        $i = 1; foreach ($u in $ChromeStartupSites) { Set-RegValue $su "$i" String $u; $i++ }
        # The New Tab page stays Chrome's own page so the EMS shortcut tiles show
        # on it (see the "New Tab page shortcuts" step). Chrome still OPENS on
        # Hatzalah Web via RestoreOnStartup, and the home button goes there too.
        Remove-ItemProperty -Path $base -Name "NewTabPageLocation" -ErrorAction SilentlyContinue
        Set-RegValue $base "HomepageIsNewTabPage" DWord 0
        Set-RegValue $base "HomepageLocation"     String $KioskUrl
        Set-RegValue $base "ShowHomeButton"       DWord 1

        # Bookmarks bar: the EMS links live IN the browser, so the bar is always
        # visible and the dispatcher cannot rename or delete the bookmarks.
        Set-RegValue $base "BookmarkBarEnabled"            DWord 1
        Set-RegValue $base "ShowAppsShortcutInBookmarkBar" DWord 0
        Set-RegValue $base "EditBookmarksEnabled"          DWord 0

        # Hardening
        Set-RegValue $base "IncognitoModeAvailability"  DWord 1
        Set-RegValue $base "DeveloperToolsAvailability" DWord 2
        Set-RegValue $base "DownloadRestrictions"       DWord 3
        Set-RegValue $base "PromptForDownloadLocation"  DWord 0
        Set-RegValue $base "PrintingEnabled"            DWord 0
        Set-RegValue $base "PasswordManagerEnabled"     DWord 0
        Set-RegValue $base "AutofillAddressEnabled"     DWord 0
        Set-RegValue $base "AutofillCreditCardEnabled"  DWord 0
        Set-RegValue $base "TaskManagerEndProcessEnabled" DWord 0
        Set-RegValue $base "DefaultBrowserSettingEnabled"  DWord 0   # no "make Chrome default" prompt

        # Per-site permissions: allow Location + Pop-ups for the EMS sites
        foreach ($permKey in @("GeolocationAllowedForUrls","PreciseGeolocationAllowedForUrls","PopupsAllowedForUrls")) {
            $kp = "$base\$permKey"
            Remove-Item -Path $kp -Recurse -Force -ErrorAction SilentlyContinue
            New-Item -Path $kp -Force | Out-Null
            $j = 1
            foreach ($u in $ChromeSitePermissionUrls) { Set-RegValue $kp "$j" String $u; $j++ }
        }
    }
}

Invoke-Step "PTT Side Buttons extension" {
    if (-not (Test-PttFiles))       { throw "not deployed: the extension files are not in $PttDir" }
    if (-not (Test-ChromeEnrolled)) { throw "not deployed: Chrome is not enrolled, so it refuses an extension from outside the Web Store" }
    "force-installed at the dispatcher's next Chrome start"
}

# -----------------------------------------------------------------------------
# 8. Bookmarks
# -----------------------------------------------------------------------------
Invoke-Step "Import Chrome bookmarks" {
    if (-not (Test-Path $BookmarksSrc)) { Skip-Step "no 'Bookmarks' file next to script" }
    try { Get-Content $BookmarksSrc -Raw | ConvertFrom-Json | Out-Null }
    catch { throw "Bookmarks file is not valid JSON" }
    if (-not (Test-Path $DispChromeDef)) { New-Item -Path $DispChromeDef -ItemType Directory -Force | Out-Null }
    $dest = Join-Path $DispChromeDef "Bookmarks"
    if (Test-Path $dest) { Copy-Item $dest "$dest.backup" -Force }
    Copy-Item $BookmarksSrc $dest -Force
    if ((Get-FileHash $BookmarksSrc).Hash -ne (Get-FileHash $dest).Hash) { throw "copied bookmarks do not match source" }
}

Invoke-Step "Put EMS links on the Chrome bookmarks bar" {
    # These used to be desktop shortcuts. They are now real Chrome bookmarks,
    # sitting on the bookmarks bar of the dispatcher's Chrome profile.
    if (-not $ChromeBookmarks -or $ChromeBookmarks.Count -eq 0) { Skip-Step "no bookmarks configured" }
    if (Test-Path $BookmarksSrc) { Skip-Step "a custom 'Bookmarks' file was imported -- leaving it untouched" }
    if (-not (Test-Path $DispChromeDef)) { New-Item -Path $DispChromeDef -ItemType Directory -Force | Out-Null }

    # Chrome timestamps: microseconds since 1601-01-01 UTC
    $epoch = New-Object DateTime(1601, 1, 1, 0, 0, 0, ([DateTimeKind]::Utc))
    $now   = [long](([datetime]::UtcNow - $epoch).TotalMilliseconds * 1000)

    $kids = @()
    $id   = 2
    foreach ($b in $ChromeBookmarks) {
        if (-not $b.Url) { continue }
        $kids += ('            {{ "date_added": "{0}", "id": "{1}", "name": "{2}", "type": "url", "url": "{3}" }}' -f `
                  $now, $id, (ConvertTo-JsonText $b.Name), (ConvertTo-JsonText $b.Url))
        $id++
    }
    if (-not $kids.Count) { Skip-Step "no bookmark URLs configured" }

    $json = @"
{
   "roots": {
      "bookmark_bar": {
         "children": [
$($kids -join ",`r`n")
         ],
         "date_added": "$now", "date_modified": "$now", "id": "1", "name": "Bookmarks bar", "type": "folder"
      },
      "other":  { "children": [], "date_added": "$now", "id": "$id",       "name": "Other bookmarks",  "type": "folder" },
      "synced": { "children": [], "date_added": "$now", "id": "$($id + 1)", "name": "Mobile bookmarks", "type": "folder" }
   },
   "version": 1
}
"@

    # Chrome refuses a UTF-8 BOM here, and the stale .bak would be restored over
    # our file on the next launch -- so write raw UTF-8 and drop the backup.
    $dest = Join-Path $DispChromeDef "Bookmarks"
    [IO.File]::WriteAllText($dest, $json, (New-Object Text.UTF8Encoding($false)))
    Remove-Item (Join-Path $DispChromeDef "Bookmarks.bak") -Force -ErrorAction SilentlyContinue

    "bookmarks bar: " + (($ChromeBookmarks | ForEach-Object { $_.Name }) -join ", ")
}

Invoke-Step "Chrome profile: New Tab shortcuts + ${ChromeZoomPercent}% zoom" {
    # The tiles on the New Tab page are Chrome's "custom links". Seeding them
    # switches the New Tab page out of "most visited" mode, which is what puts the
    # Web Store tile there on a fresh profile -- so the Web Store tile goes away
    # and these four are shown instead, Hatzalah Web first.
    if (-not $ChromeBookmarks -or $ChromeBookmarks.Count -eq 0) { Skip-Step "no links configured" }
    if (-not (Test-Path $DispChromeDef)) { New-Item -Path $DispChromeDef -ItemType Directory -Force | Out-Null }

    $links = @()
    foreach ($b in $ChromeBookmarks) {
        if (-not $b.Url) { continue }
        # Chrome stores the canonical URL (a bare host gets a trailing slash)
        $u = try { ([uri]$b.Url).AbsoluteUri } catch { $b.Url }
        $links += ('{{"url":"{0}","title":"{1}","isMostVisited":false}}' -f `
                   (ConvertTo-JsonText $u), (ConvertTo-JsonText $b.Name))
    }
    if (-not $links.Count) { Skip-Step "no link URLs configured" }
    $customLinks = '{"initialized":true,"list":[' + ($links -join ',') + ']}'

    # Seeding custom_links is not enough on its own: Chrome registers
    # ntp.custom_links_visible defaulting to FALSE (chrome/browser/new_tab_page/
    # prefs/ntp_pref_names.h), so the page keeps showing top sites -- which is the
    # Web Store tile on a fresh profile. These four prefs switch the tile source
    # over to our shortcuts. ntp.shortcuts_type is the legacy pref that older
    # builds read (1 = CustomLinks).
    $ntpPrefs = '"ntp":{"shortcust_visible":true,"custom_links_visible":true,' +
                '"use_most_visited_tiles":false,"shortcuts_type":1}'

    # Chrome has no zoom policy, so the profile pref is set directly. Chrome
    # stores a zoom LEVEL, not a percentage: level = log(factor) / log(1.2)
    # (blink's kTextSizeMultiplierRatio), in a dictionary keyed by storage
    # partition -- "x" on current Chrome, "0" on older builds, so both are set.
    # 80% -> -1.2239728...
    $zoomLevel = 0.0
    if ($ChromeZoomPercent -and $ChromeZoomPercent -ne 100) {
        $zoomLevel = [math]::Log(($ChromeZoomPercent / 100.0)) / [math]::Log(1.2)
    }
    $zl = $zoomLevel.ToString("R", [Globalization.CultureInfo]::InvariantCulture)
    $zoomPrefs = '"partition":{"default_zoom_level":{"x":' + $zl + ',"0":' + $zl + '}}'

    $prefFile = Join-Path $DispChromeDef "Preferences"
    $existing = $null
    if (Test-Path $prefFile) {
        try { $existing = Get-Content $prefFile -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop } catch { $existing = $null }
    }

    # Merges our keys into a section without disturbing anything else Chrome
    # keeps there (e.g. partition.per_host_zoom_levels).
    function Merge-PrefSection {
        param($Root, [string]$Name, $Value)
        if ($Root.PSObject.Properties.Name -contains $Name) {
            foreach ($p in $Value.PSObject.Properties) {
                if ($Root.$Name.PSObject.Properties.Name -contains $p.Name) { $Root.$Name.($p.Name) = $p.Value }
                else { $Root.$Name | Add-Member -NotePropertyName $p.Name -NotePropertyValue $p.Value -Force }
            }
        } else {
            $Root | Add-Member -NotePropertyName $Name -NotePropertyValue $Value -Force
        }
    }

    if ($existing) {
        # Keep everything Chrome already wrote; touch only what we own
        $cl = $customLinks | ConvertFrom-Json
        if ($existing.PSObject.Properties.Name -contains 'custom_links') { $existing.custom_links = $cl }
        else { $existing | Add-Member -NotePropertyName 'custom_links' -NotePropertyValue $cl -Force }

        Merge-PrefSection $existing 'ntp'       (('{' + $ntpPrefs  + '}') | ConvertFrom-Json).ntp
        Merge-PrefSection $existing 'partition' (('{' + $zoomPrefs + '}') | ConvertFrom-Json).partition
        $out = $existing | ConvertTo-Json -Depth 100 -Compress
    } else {
        $out = '{"custom_links":' + $customLinks + ',' + $ntpPrefs + ',' + $zoomPrefs + '}'
    }
    [IO.File]::WriteAllText($prefFile, $out, (New-Object Text.UTF8Encoding($false)))

    "new tab tiles: " + (($ChromeBookmarks | ForEach-Object { $_.Name }) -join ", ") +
        ("  |  zoom {0}%" -f $ChromeZoomPercent)
}

# -----------------------------------------------------------------------------
# 9. Disable Windows 11 widgets
# -----------------------------------------------------------------------------
Write-Banner "6. Desktop hardening"
Invoke-Step "Disable Windows 11 widgets" {
    # Machine-wide policy disables the widgets board + lock-screen widgets.
    # Best-effort: on Intune/MDM-managed devices the Dsh policy key can be locked
    # ("unauthorized operation"), which must not fail the whole step.
    $notes = @()
    foreach ($v in @(
        @{ N="AllowNewsAndInterests"; V=0 },
        @{ N="DisableWidgetsOnLockScreen"; V=1 },
        @{ N="DisableWidgetsBoard"; V=1 })) {
        try { Set-RegValue "HKLM:\SOFTWARE\Policies\Microsoft\Dsh" $v.N DWord $v.V }
        catch { $notes += $v.N }
    }
    # Per-user taskbar button
    if ($DispSid) {
        try {
            Use-UserHive -Sid $DispSid -NtUserDat $DispNtUser -Body {
                param($root)
                Set-RegValue "$root\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced" "TaskbarDa" DWord 0
            }
        } catch { $notes += "TaskbarDa" }
    }
    if ($notes.Count) { "some keys locked (likely Intune/MDM), skipped: " + ($notes -join ", ") }
}

Invoke-Step "Set EMS desktop + lock screen wallpaper" {
    # Download the wallpaper if it isn't sitting next to the script
    if (-not (Test-Path $WallpaperSrc) -and $WallpaperUrl) {
        try { Get-Installer -Url $WallpaperUrl -OutFile $WallpaperSrc -Label "Wallpaper" | Out-Null } catch {}
    }
    if (-not (Test-Path $WallpaperSrc)) { Skip-Step "wallpaper not found and download failed" }
    Copy-Item $WallpaperSrc $WallpaperDest -Force

    # Lock screen for ALL users (machine policy). Windows 11 *Pro* ignores this
    # one -- it is Enterprise/Education only -- so PersonalizationCSP below is
    # what actually paints the lock and sign-in screens here. Both are set.
    Set-RegValue "HKLM:\SOFTWARE\Policies\Microsoft\Windows\Personalization" "LockScreenImage" String $WallpaperDest

    $csp = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\PersonalizationCSP"
    Set-RegValue $csp "LockScreenImagePath"   String $WallpaperDest
    Set-RegValue $csp "LockScreenImageUrl"    String $WallpaperDest
    Set-RegValue $csp "LockScreenImageStatus" DWord  1
    Set-RegValue $csp "DesktopImagePath"      String $WallpaperDest
    Set-RegValue $csp "DesktopImageUrl"       String $WallpaperDest
    Set-RegValue $csp "DesktopImageStatus"    DWord  1

    # Show the real picture on the sign-in screen instead of the blurred version
    Set-RegValue "HKLM:\SOFTWARE\Policies\Microsoft\Windows\System" "DisableAcrylicBackgroundOnLogon" DWord 1

    # Desktop wallpaper enforced for the dispatcher, scaled to FILL the screen.
    #
    # CAREFUL: the two places that hold "WallpaperStyle" use DIFFERENT value sets,
    # and the policy one wins. Putting the Control Panel number in the policy key
    # is not an error Windows reports -- it just falls back to Center, which
    # leaves a 1920x1080 image sitting small in the middle of a bigger screen.
    #
    #   Policies\System\WallpaperStyle   (Desktop.admx "Wallpaper" policy)
    #       0 Center  1 Tile  2 Stretch  3 Fit  4 FILL  5 Span
    #   Control Panel\Desktop\WallpaperStyle
    #       0 Center  2 Stretch  6 Fit  10 FILL  22 Span
    if ($DispSid) {
        Use-UserHive -Sid $DispSid -NtUserDat $DispNtUser -Body {
            param($root)
            $sys = "$root\Software\Microsoft\Windows\CurrentVersion\Policies\System"
            Set-RegValue $sys "Wallpaper"      String $WallpaperDest
            Set-RegValue $sys "WallpaperStyle" String "4"      # 4 = Fill (policy enum)
            $cpd = "$root\Control Panel\Desktop"
            Set-RegValue $cpd "Wallpaper"      String $WallpaperDest
            Set-RegValue $cpd "WallpaperStyle" String "10"     # 10 = Fill (Control Panel enum)
            Set-RegValue $cpd "TileWallpaper"  String "0"
        }
    }
}

Invoke-Step "Suppress Microsoft first-login prompts & suggestions" {
    # Machine-wide: skip the OOBE privacy screen, no first-logon animation,
    # kill consumer/cloud "suggested" content and web search in Start
    Set-RegValue "HKLM:\SOFTWARE\Policies\Microsoft\Windows\OOBE" "DisablePrivacyExperience" DWord 1
    Set-RegValue "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System" "EnableFirstLogonAnimation" DWord 0
    $cc = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\CloudContent"
    Set-RegValue $cc "DisableWindowsConsumerFeatures"     DWord 1
    Set-RegValue $cc "DisableConsumerAccountStateContent" DWord 1
    Set-RegValue $cc "DisableCloudOptimizedContent"       DWord 1
    Set-RegValue $cc "DisableSoftLanding"                 DWord 1
    $ws = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Search"
    Set-RegValue $ws "AllowCortana"                DWord 0
    Set-RegValue $ws "DisableWebSearch"            DWord 1
    Set-RegValue $ws "ConnectedSearchUseWeb"       DWord 0
    Set-RegValue $ws "ConnectedSearchUseWebOverMeteredConnections" DWord 0
    Set-RegValue $ws "AllowCloudSearch"            DWord 0
    Set-RegValue $ws "AllowSearchToUseLocation"    DWord 0
    Set-RegValue $ws "EnableDynamicContentInWSB"   DWord 0
    Set-RegValue $ws "AllowSearchHighlights"       DWord 0

    # The one that actually removes Bing / web results from the Windows 11 Start
    # search box (the older Windows Search policies above no longer cover it).
    Set-RegValue "HKLM:\SOFTWARE\Policies\Microsoft\Windows\Explorer" "DisableSearchBoxSuggestions" DWord 1

    # Per-user (dispatcher): disable "suggested content", tips, and the
    # "Let's finish setting up your device" (SCOOBE) prompt + advertising ID
    if ($DispSid) {
        Use-UserHive -Sid $DispSid -NtUserDat $DispNtUser -Body {
            param($root)
            $cdm = "$root\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager"
            $off = @(
                "ContentDeliveryAllowed","OemPreInstalledAppsEnabled","PreInstalledAppsEnabled",
                "PreInstalledAppsEverEnabled","SilentInstalledAppsEnabled","SoftLandingEnabled",
                "SystemPaneSuggestionsEnabled","RotatingLockScreenEnabled","RotatingLockScreenOverlayEnabled",
                "SubscribedContent-310093Enabled","SubscribedContent-338387Enabled","SubscribedContent-338388Enabled",
                "SubscribedContent-338389Enabled","SubscribedContent-338393Enabled","SubscribedContent-353694Enabled",
                "SubscribedContent-353696Enabled","SubscribedContent-353698Enabled"
            )
            foreach ($v in $off) { Set-RegValue $cdm $v DWord 0 }
            Set-RegValue "$root\Software\Microsoft\Windows\CurrentVersion\UserProfileEngagement" "ScoobeSystemSettingEnabled" DWord 0
            Set-RegValue "$root\Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo" "Enabled" DWord 0

            # No web search in the Start menu for the dispatcher
            Set-RegValue "$root\Software\Policies\Microsoft\Windows\Explorer" "DisableSearchBoxSuggestions" DWord 1
            $usrSearch = "$root\Software\Microsoft\Windows\CurrentVersion\Search"
            Set-RegValue $usrSearch "BingSearchEnabled"      DWord 0
            Set-RegValue $usrSearch "CortanaConsent"         DWord 0
            Set-RegValue $usrSearch "AllowSearchToUseLocation" DWord 0
        }
    }
}

Invoke-Step "Block Microsoft Edge for $DispatcherUser" {
    if (-not $DispSid) { throw "dispatcher SID not found" }
    Use-UserHive -Sid $DispSid -NtUserDat $DispNtUser -Body {
        param($root)
        # Edge policy: no first-run wizard, no default-browser nag, no sign-in/sync/background/promos
        $edge = "$root\Software\Policies\Microsoft\Edge"
        Set-RegValue $edge "HideFirstRunExperience"                        DWord 1
        Set-RegValue $edge "DefaultBrowserSettingEnabled"                  DWord 0
        Set-RegValue $edge "BackgroundModeEnabled"                         DWord 0
        Set-RegValue $edge "StartupBoostEnabled"                           DWord 0
        Set-RegValue $edge "BrowserSignin"                                 DWord 0
        Set-RegValue $edge "SyncDisabled"                                  DWord 1
        Set-RegValue $edge "PromotionalTabsEnabled"                        DWord 0
        Set-RegValue $edge "ShowRecommendationsEnabled"                    DWord 0
        Set-RegValue $edge "SpotlightExperiencesAndRecommendationsEnabled" DWord 0
        Set-RegValue $edge "EdgeShoppingAssistantEnabled"                  DWord 0
        Set-RegValue $edge "PersonalizationReportingEnabled"               DWord 0
        # (Edge is also fully prevented from launching by the app allowlist step.)
    }
}

# -----------------------------------------------------------------------------
# Power + default browser
# -----------------------------------------------------------------------------
Write-Banner "8. Power plan & default browser"

Invoke-Step "Power: max performance, screen never off, no sleep" {
    # Prefer Ultimate Performance (this box is Win11 Pro for Workstations), else High Performance
    $ult  = "e9a42b02-d5df-448d-aa00-03f14749eb61"
    $high = "8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c"
    powercfg -duplicatescheme $ult 2>$null | Out-Null
    $active = $high
    if ((powercfg /list 2>$null) -match $ult) { $active = $ult }
    powercfg -setactive $active 2>$null

    # Never turn off display / sleep / disk / hibernate (AC + DC)
    foreach ($t in @("monitor-timeout-ac","monitor-timeout-dc","standby-timeout-ac","standby-timeout-dc",
                      "disk-timeout-ac","disk-timeout-dc","hibernate-timeout-ac","hibernate-timeout-dc")) {
        powercfg -change $t 0 2>$null
    }

    # Kill the lock-screen display-off timeout as well
    powercfg /setacvalueindex SCHEME_CURRENT 7516b95f-f776-4464-8c53-06167f40cc99 8EC4B3A5-6868-48c2-BE75-4F3044BE88A7 0 2>$null
    powercfg /setdcvalueindex SCHEME_CURRENT 7516b95f-f776-4464-8c53-06167f40cc99 8EC4B3A5-6868-48c2-BE75-4F3044BE88A7 0 2>$null

    # Keep USB devices (headset/phone) alive -- disable USB selective suspend
    powercfg /setacvalueindex SCHEME_CURRENT 2a737441-1930-4402-8d77-b2bebba308a3 48e6b7a6-50f5-4782-a5d4-53bb8f07e226 0 2>$null
    powercfg /setdcvalueindex SCHEME_CURRENT 2a737441-1930-4402-8d77-b2bebba308a3 48e6b7a6-50f5-4782-a5d4-53bb8f07e226 0 2>$null

    # "Require a password on wakeup" = No, so a nudge brings the kiosk straight back
    powercfg /setacvalueindex SCHEME_CURRENT SUB_NONE CONSOLELOCK 0 2>$null
    powercfg /setdcvalueindex SCHEME_CURRENT SUB_NONE CONSOLELOCK 0 2>$null

    powercfg -hibernate off 2>$null
    powercfg -setactive SCHEME_CURRENT 2>$null

    # A screen saver would blank the screen even with the display timeout at 0
    if ($DispSid) {
        Use-UserHive -Sid $DispSid -NtUserDat $DispNtUser -Body {
            param($root)
            $cpd = "$root\Control Panel\Desktop"
            Set-RegValue $cpd "ScreenSaveActive"    String "0"
            Set-RegValue $cpd "ScreenSaveTimeOut"   String "0"
            Set-RegValue $cpd "ScreenSaverIsSecure" String "0"
            Remove-ItemProperty -Path $cpd -Name "SCRNSAVE.EXE" -ErrorAction SilentlyContinue
        }
    }
}

Invoke-Step "Turn Windows location services ON (Chrome needs it)" {
    # Chrome asks Windows for the position, so the OS location switch has to be
    # on -- the site-level GeolocationAllowedForUrls policy is not enough on its own.
    $notes = @()

    # Master switch + the service itself
    try {
        Set-RegValue "HKLM:\SYSTEM\CurrentControlSet\Services\lfsvc\Service\Configuration" "Status" DWord 1
    } catch { $notes += "lfsvc Status locked" }
    try {
        Set-Service -Name lfsvc -StartupType Automatic -ErrorAction Stop
        Start-Service -Name lfsvc -ErrorAction SilentlyContinue
    } catch { $notes += "lfsvc service" }

    # Make sure no policy switches it back off
    $las = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\LocationAndSensors"
    Set-RegValue $las "DisableLocation"                DWord 0
    Set-RegValue $las "DisableLocationScripting"       DWord 0
    Set-RegValue $las "DisableWindowsLocationProvider" DWord 0
    Set-RegValue "HKLM:\SOFTWARE\Policies\Microsoft\Windows\AppPrivacy" "LetAppsAccessLocation" DWord 1

    # Allow location for apps AND for desktop (non-packaged) apps -- Chrome is a
    # desktop app, and that second switch is the one that is usually missed.
    $cs = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\location"
    Set-RegValue $cs             "Value" String "Allow"
    Set-RegValue "$cs\NonPackaged" "Value" String "Allow"

    # Same again inside the dispatcher's own profile
    if ($DispSid) {
        Use-UserHive -Sid $DispSid -NtUserDat $DispNtUser -Body {
            param($root)
            $ucs = "$root\Software\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\location"
            Set-RegValue $ucs              "Value" String "Allow"
            Set-RegValue "$ucs\NonPackaged" "Value" String "Allow"
        }
    }

    if ($notes.Count) { "location allowed for desktop apps; not fully applied: " + ($notes -join ", ") }
    else { "location service on, allowed for desktop apps (Chrome) machine-wide and for $DispatcherUser" }
}

Invoke-Step "Set Chrome as default browser" {
    $chrome = @(
        "C:\Program Files\Google\Chrome\Application\chrome.exe",
        "C:\Program Files (x86)\Google\Chrome\Application\chrome.exe"
    ) | Where-Object { Test-Path $_ } | Select-Object -First 1
    if (-not $chrome) { Skip-Step "Chrome not installed" }

    # Windows only honors default-app changes via machine default associations.
    # Set Chrome for every web protocol + file type it handles.
    $xml = Join-Path $LogDir "kjems-default-apps.xml"
    $assoc = @('<?xml version="1.0" encoding="UTF-8"?>','<DefaultAssociations>')
    foreach ($id in @("http","https","ftp","mailto",
                      ".htm",".html",".shtml",".xht",".xhtml",".svg",".webp",".pdf",".mhtml")) {
        $assoc += ('  <Association Identifier="{0}" ProgId="ChromeHTML" ApplicationName="Google Chrome" />' -f $id)
    }
    $assoc += '</DefaultAssociations>'
    Set-Content -Path $xml -Encoding UTF8 -Force -Value $assoc
    & dism.exe /Online /Import-DefaultAppAssociations:"$xml" | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "DISM import failed (exit $LASTEXITCODE)" }
    "applies at the dispatcher's next fresh login"
}

# -----------------------------------------------------------------------------
# Start menu cleanup
# -----------------------------------------------------------------------------
Write-Banner "9. Start menu cleanup"

Invoke-Step "Pin only allowed apps + hide Recommended" {
    $chrome = @(
        "C:\Program Files\Google\Chrome\Application\chrome.exe",
        "C:\Program Files (x86)\Google\Chrome\Application\chrome.exe"
    ) | Where-Object { Test-Path $_ } | Select-Object -First 1
    $sonaline = Get-SonalineExe
    $jabra = Get-JabraExe

    # Build the pinned-apps JSON (backslashes are pre-escaped for JSON)
    $items = @()
    foreach ($app in @(
        @{ Exe = $chrome;   Name = "Google Chrome" },
        @{ Exe = $sonaline; Name = "Sonaline"      },
        @{ Exe = $jabra;    Name = "Jabra Direct"  })) {
        if (-not $app.Exe) { continue }
        Ensure-Shortcut -Exe $app.Exe -Name $app.Name | Out-Null
        $items += ('{{"desktopAppLink":"%ALLUSERSPROFILE%\\Microsoft\\Windows\\Start Menu\\Programs\\{0}.lnk"}}' -f $app.Name)
    }
    # Windows Settings is a packaged app, so it is pinned by its AUMID
    $items += '{"packagedAppId":"windows.immersivecontrolpanel_cw5n1h2txyewy!microsoft.windows.immersivecontrolpanel"}'

    if ($items.Count) {
        $json = '{"pinnedList":[' + ($items -join ',') + ']}'
        $sp = "HKLM:\SOFTWARE\Microsoft\PolicyManager\current\device\Start"
        Set-RegValue $sp "ConfigureStartPins"             String $json
        Set-RegValue $sp "ConfigureStartPins_ProviderSet" DWord  1
    }

    # Hide the Recommended section ("Get Started", recent files). The GP value
    # is ignored on Win11 Pro, so also set the CSP policy under PolicyManager --
    # that's the path that actually took effect for the pins above.
    Set-RegValue "HKLM:\SOFTWARE\Policies\Microsoft\Windows\Explorer" "HideRecommendedSection" DWord 1
    $spRec = "HKLM:\SOFTWARE\Microsoft\PolicyManager\current\device\Start"
    Set-RegValue $spRec "HideRecommendedSection"             DWord 1
    Set-RegValue $spRec "HideRecommendedSection_ProviderSet" DWord 1

    # Per-user: stop tracking recent docs/apps + turn off "iris" recommendations
    if ($DispSid) {
        Use-UserHive -Sid $DispSid -NtUserDat $DispNtUser -Body {
            param($root)
            $adv = "$root\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced"
            Set-RegValue $adv "Start_TrackDocs"           DWord 0
            Set-RegValue $adv "Start_TrackProgs"          DWord 0
            Set-RegValue $adv "Start_IrisRecommendations" DWord 0
        }
    }

    $pinned = @()
    if ($chrome) { $pinned += "Chrome" }
    if ($sonaline) { $pinned += "Sonaline" }
    if ($jabra)  { $pinned += "Jabra Direct" }
    $pinned += "Settings"
    "pinned: " + ($pinned -join ", ")
}

Invoke-Step "Remove Microsoft bloatware apps" {
    $patterns = @(
        "Microsoft.BingNews","Microsoft.BingWeather","Microsoft.BingSearch",
        "Microsoft.GamingApp","Microsoft.Xbox*","Microsoft.ZuneMusic","Microsoft.ZuneVideo",
        "Microsoft.MicrosoftSolitaireCollection","Microsoft.People","Microsoft.windowscommunicationsapps",
        "Microsoft.Todos","Microsoft.PowerAutomateDesktop","*Clipchamp*","*Teams*","MicrosoftTeams",
        "Microsoft.WindowsFeedbackHub","Microsoft.GetHelp","Microsoft.Getstarted","Microsoft.MicrosoftOfficeHub",
        "*WhatsApp*","*LinkedIn*","*Spotify*","*Disney*","*Facebook*","*Instagram*","*Prime*","*TikTok*",
        "Microsoft.549981C3F5F10","Microsoft.MixedReality.Portal","Microsoft.OutlookForWindows"
    )
    # NOTE: accessories (Calculator, Notepad, Paint, ...) are deliberately NOT in
    # this list -- it uninstalls machine-wide and the admin needs them. They are
    # taken away from the DISPATCHER only, see $DispatcherBlockedAppx.
    $removed = 0
    foreach ($p in $patterns) {
        Get-AppxPackage -AllUsers -Name $p -ErrorAction SilentlyContinue | ForEach-Object {
            try { Remove-AppxPackage -Package $_.PackageFullName -AllUsers -ErrorAction Stop; $removed++ } catch {}
        }
        Get-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue |
            Where-Object { $_.DisplayName -like $p } |
            ForEach-Object { try { Remove-AppxProvisionedPackage -Online -PackageName $_.PackageName -ErrorAction Stop | Out-Null } catch {} }
    }
    "removed $removed installed package(s) + matching provisioned packages"
}

# -----------------------------------------------------------------------------
# 10. Disable Google / Edge / OneDrive updaters
# -----------------------------------------------------------------------------
Invoke-Step "Disable Google/Edge/OneDrive updaters" {
    # Fully disable Microsoft OneDrive (no sync, don't run) + keep it off startup
    Set-RegValue "HKLM:\SOFTWARE\Policies\Microsoft\Windows\OneDrive" "DisableFileSyncNGSC" DWord 1
    Set-RegValue "HKLM:\SOFTWARE\Policies\Microsoft\Windows\OneDrive" "DisableFileSync"     DWord 1
    Remove-ItemProperty -Path "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run" -Name "OneDriveSetup" -ErrorAction SilentlyContinue
    Get-Process OneDrive -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    # Keep apps allowed to run in the background (don't let Windows suspend them)
    Set-RegValue "HKLM:\SOFTWARE\Policies\Microsoft\Windows\AppPrivacy" "LetAppsRunInBackground" DWord 1

    $gu = "HKLM:\SOFTWARE\Policies\Google\Update"
    Set-RegValue $gu "UpdateDefault" DWord 0
    Set-RegValue $gu "Update{8A69D345-D564-463C-AFF1-A69D9E530F96}" DWord 0
    Set-RegValue $gu "AutoUpdateCheckPeriodMinutes" DWord 0

    Get-Service -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -like "gupdate*" -or $_.Name -like "GoogleUpdater*" -or $_.Name -like "edgeupdate*" } |
        ForEach-Object {
            try { Stop-Service $_.Name -Force -ErrorAction SilentlyContinue; Set-Service $_.Name -StartupType Disabled -ErrorAction SilentlyContinue } catch {}
        }

    Get-ScheduledTask -ErrorAction SilentlyContinue |
        Where-Object { $_.TaskName -like "*GoogleUpdate*" -or $_.TaskName -like "*GoogleUpdater*" -or
                       $_.TaskName -like "*MicrosoftEdgeUpdate*" -or $_.TaskName -like "*OneDrive Standalone Update*" } |
        ForEach-Object { try { Disable-ScheduledTask -TaskName $_.TaskName -TaskPath $_.TaskPath -ErrorAction Stop | Out-Null } catch {} }
}

# -----------------------------------------------------------------------------
# 11. Dispatcher desktop lockdown (per-user)
# -----------------------------------------------------------------------------
Invoke-Step "Dispatcher per-user lockdown (settings, OneDrive, recycle bin)" {
    if (-not $DispSid) { throw "dispatcher SID not found" }
    Use-UserHive -Sid $DispSid -NtUserDat $DispNtUser -Body {
        param($root)
        # Only show Wi-Fi / sound / bluetooth in Settings
        $exp = "$root\Software\Microsoft\Windows\CurrentVersion\Policies\Explorer"
        Set-RegValue $exp "SettingsPageVisibility" String "showonly:network-wifi;sound;bluetooth"
        # No file browsing: hide every drive letter in This PC and deny access to
        # them from Explorer and the common file dialogs (0x03FFFFFF = A: .. Z:).
        # This is what closes the "my files" route out of the kiosk. Apps are not
        # affected -- only the Explorer namespace is.
        Set-RegValue $exp "NoDrives"         DWord 0x03FFFFFF
        Set-RegValue $exp "NoViewOnDrive"    DWord 0x03FFFFFF
        Set-RegValue $exp "NoFolderOptions"  DWord 1
        Set-RegValue $exp "NoRecentDocsMenu" DWord 1

        # No Run box (Win+R) and no network-connection fiddling. File Explorer
        # itself cannot be blocked outright -- it IS the shell, and blocking
        # explorer.exe kills the desktop and taskbar with it -- but with every
        # drive hidden and access denied above there is nothing left to browse.
        Set-RegValue $exp "NoRun"                  DWord 1
        Set-RegValue $exp "NoNetConnectDisconnect" DWord 1
        Set-RegValue $exp "NoNetHood"              DWord 1

        # Explorer reads this at logon and swallows the listed Win+<key> combos:
        # E = File Explorer, R = Run box, X = the power-user menu. Without this,
        # Win+E still opens an Explorer window even with everything else locked.
        Set-RegValue "$root\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced" "DisabledHotkeys" String "ERX"

        # Turn the Microsoft Store off for this user (User Configuration >
        # Windows Components > Store > "Turn off the Store application")
        Set-RegValue "$root\Software\Policies\Microsoft\WindowsStore" "RemoveWindowsStore" DWord 1

        # Remove OneDrive auto-start
        Remove-ItemProperty -Path "$root\Software\Microsoft\Windows\CurrentVersion\Run" -Name "OneDrive" -ErrorAction SilentlyContinue
        # Hide Recycle Bin icon
        Set-RegValue "$root\Software\Microsoft\Windows\CurrentVersion\Policies\NonEnum" "{645FF040-5081-101B-9F08-00AA002F954E}" DWord 1
    }
    Stop-Process -Name OneDrive -Force -ErrorAction SilentlyContinue
}

Invoke-Step "Clean dispatcher desktop (no Volume / Edge / web shortcuts)" {
    # The EMS links are bookmarks inside Chrome now, and the volume flyout on the
    # taskbar replaces the old SndVol shortcut -- so the desktop stays empty.
    $desktops = @(
        (Join-Path $DispProfile "Desktop"),
        (Join-Path $env:PUBLIC   "Desktop"),
        "C:\Users\Default\Desktop"
    ) | Where-Object { Test-Path $_ }

    $removed = @()
    foreach ($d in $desktops) {
        foreach ($n in $DesktopShortcutsToRemove) {
            foreach ($ext in @("lnk", "url")) {
                Get-ChildItem -Path $d -Filter "$n*.$ext" -Force -ErrorAction SilentlyContinue | ForEach-Object {
                    Remove-Item $_.FullName -Force -ErrorAction SilentlyContinue
                    $removed += $_.Name
                }
            }
        }
    }

    # Stop Edge from dropping its desktop icon back on every update
    $eu = "HKLM:\SOFTWARE\Policies\Microsoft\EdgeUpdate"
    Set-RegValue $eu "CreateDesktopShortcutDefault" DWord 0
    Set-RegValue $eu "RemoveDesktopShortcutDefault" DWord 1

    if (-not $removed.Count) { "desktop already clean" }
    else { "removed: " + (($removed | Sort-Object -Unique) -join ", ") }
}

Invoke-Step "Set dispatcher startup app (Chrome -> Hatzalah Web)" {
    if (-not $DispSid) { throw "dispatcher SID not found" }
    # Chrome opens straight onto Hatzalah Web. Sonaline and Jabra Direct each start
    # from their own logon scheduled task -- Jabra lands in the system tray.

    # Chrome exe
    $chrome = @(
        "C:\Program Files\Google\Chrome\Application\chrome.exe",
        "C:\Program Files (x86)\Google\Chrome\Application\chrome.exe"
    ) | Where-Object { Test-Path $_ } | Select-Object -First 1

    $script:_StartChrome = $chrome

    # Register under the dispatcher's per-user Run key (starts them at that user's
    # login; Chrome opens the kiosk URL via the RestoreOnStartup policy)
    Use-UserHive -Sid $DispSid -NtUserDat $DispNtUser -Body {
        param($root)
        $run = "$root\Software\Microsoft\Windows\CurrentVersion\Run"
        if (-not (Test-Path $run)) { New-Item -Path $run -Force | Out-Null }
        if ($script:_StartChrome) {
            Set-RegValue $run "GoogleChrome" String ('"{0}" --start-maximized "{1}"' -f $script:_StartChrome, $KioskUrl)
        }
        # Jabra must NOT be in the Run key -- Explorer starts Run-key apps in the
        # foreground, which is what kept popping its window open. It is started
        # minimised to the tray by its own logon task instead.
        Remove-ItemProperty -Path $run -Name "LexipControl" -ErrorAction SilentlyContinue
        Remove-ItemProperty -Path $run -Name "JabraDirect"  -ErrorAction SilentlyContinue
    }

    if (-not $chrome) { throw "Chrome not installed -- cannot start it at login" }
    "Chrome starts at logon on $KioskUrl"
}

Invoke-Step "Pin Chrome + Sonaline to the taskbar (dispatcher)" {
    if (-not $DispSid) { throw "dispatcher SID not found" }
    $chrome = @(
        "C:\Program Files\Google\Chrome\Application\chrome.exe",
        "C:\Program Files (x86)\Google\Chrome\Application\chrome.exe"
    ) | Where-Object { Test-Path $_ } | Select-Object -First 1
    $sonaline = Get-SonalineExe

    $links = @()
    if ($chrome) { $links += (Ensure-Shortcut -Exe $chrome -Name "Google Chrome") }
    if ($sonaline) { $links += (Ensure-Shortcut -Exe $sonaline -Name "Sonaline") }
    if ($links.Count -eq 0) { Skip-Step "neither Chrome nor Sonaline installed yet" }

    # LayoutModification.xml applied to the dispatcher profile before first logon.
    # PinListPlacement="Replace" also clears the default Edge/Store taskbar pins.
    $pins = ($links | ForEach-Object {
        '        <taskbar:DesktopApp DesktopApplicationLinkPath="{0}" />' -f $_
    }) -join "`r`n"

    $xml = @(
        '<?xml version="1.0" encoding="utf-8"?>',
        '<LayoutModificationTemplate xmlns="http://schemas.microsoft.com/Start/2014/LayoutModification" xmlns:defaultlayout="http://schemas.microsoft.com/Start/2014/FullDefaultLayout" xmlns:start="http://schemas.microsoft.com/Start/2014/StartLayout" xmlns:taskbar="http://schemas.microsoft.com/Start/2014/TaskbarLayout" Version="1">',
        '  <CustomTaskbarLayoutCollection PinListPlacement="Replace">',
        '    <defaultlayout:TaskbarLayout>',
        '      <taskbar:TaskbarPinList>',
        $pins,
        '      </taskbar:TaskbarPinList>',
        '    </defaultlayout:TaskbarLayout>',
        '  </CustomTaskbarLayoutCollection>',
        '</LayoutModificationTemplate>'
    )

    # Current supported method (Win11 24H2/25H2): the profile "Shell folder" file
    # is IGNORED since 24H2 -- the "Start Layout" policy must point to the XML.
    # Write the XML to a stable machine path:
    $layoutPath = Join-Path $LogDir "taskbar-layout.xml"
    Set-Content -Path $layoutPath -Value $xml -Encoding UTF8 -Force

    # Legacy fallback for older builds: also drop it in the profile Shell folders.
    foreach ($base in @($DispProfile, "C:\Users\Default")) {
        $shellDir = Join-Path $base "AppData\Local\Microsoft\Windows\Shell"
        if (-not (Test-Path $shellDir)) { New-Item -Path $shellDir -ItemType Directory -Force | Out-Null }
        Set-Content -Path (Join-Path $shellDir "LayoutModification.xml") -Value $xml -Encoding UTF8 -Force
    }

    $script:_LayoutPath = $layoutPath
    Use-UserHive -Sid $DispSid -NtUserDat $DispNtUser -Body {
        param($root)
        # NOTE: StartLayoutFile + LockedStartLayout can blank/break the Win11 shell
        # on 24H2/25H2 (and stop Run-key apps like Chrome from launching), so we do
        # NOT set them. Make sure any from an earlier run are cleared.
        $exp = "$root\Software\Policies\Microsoft\Windows\Explorer"
        Remove-ItemProperty -Path $exp -Name "StartLayoutFile"   -ErrorAction SilentlyContinue
        Remove-ItemProperty -Path $exp -Name "LockedStartLayout" -ErrorAction SilentlyContinue
        # Force the taskbar to rebuild from the layout
        $tb = "$root\Software\Microsoft\Windows\CurrentVersion\Explorer\Taskband"
        Remove-ItemProperty -Path $tb -Name "Favorites"        -ErrorAction SilentlyContinue
        Remove-ItemProperty -Path $tb -Name "FavoritesResolve" -ErrorAction SilentlyContinue
    }

    "taskbar layout written (apps also auto-start): " + (($links | ForEach-Object { Split-Path $_ -Leaf }) -join ", ")
}

Invoke-Step "Block config/escape apps for the dispatcher (DisallowRun)" {
    if (-not $DispSid) { throw "dispatcher SID not found" }
    $script:_BlockedExes = @($DispatcherBlockedExes | Where-Object { $_ } | Sort-Object -Unique)

    Use-UserHive -Sid $DispSid -NtUserDat $DispNtUser -Body {
        param($root)
        $exp = "$root\Software\Microsoft\Windows\CurrentVersion\Policies\Explorer"

        # IMPORTANT: remove any old allowlist (RestrictRun) -- that one breaks the
        # Win11 shell (dead volume flyout, "Restrictions" popup at login).
        Remove-ItemProperty -Path $exp -Name "RestrictRun" -ErrorAction SilentlyContinue
        Remove-Item -Path "$exp\RestrictRun" -Recurse -Force -ErrorAction SilentlyContinue

        # Blocklist mode -- everything works EXCEPT the listed apps
        Set-RegValue $exp "DisallowRun" DWord 1
        $dr = "$exp\DisallowRun"
        Remove-Item -Path $dr -Recurse -Force -ErrorAction SilentlyContinue
        New-Item -Path $dr -Force | Out-Null
        $i = 1
        foreach ($exe in $script:_BlockedExes) { Set-RegValue $dr "$i" String $exe; $i++ }
    }

    "blocked: " + ($script:_BlockedExes -join ", ")
}

# -----------------------------------------------------------------------------
# 12. Sonaline: policy, per-user copies, auto-launch
# -----------------------------------------------------------------------------
Write-Banner "7. Sonaline (phone)"
Invoke-Step "Sonaline policy" {
    if (-not (Get-SonalineExe)) { Skip-Step "Sonaline not installed yet" }

    # Template for gpedit -- only so the settings can be seen and edited there
    $src = Join-Path $env:ProgramFiles "Sonaline\resources\policies"
    $dst = Join-Path $env:SystemRoot "PolicyDefinitions"
    if (Test-Path "$src\Sonaline.admx") {
        Copy-Item "$src\Sonaline.admx" $dst -Force
        if (-not (Test-Path "$dst\en-US")) { New-Item -Path "$dst\en-US" -ItemType Directory -Force | Out-Null }
        Copy-Item "$src\en-US\Sonaline.adml" "$dst\en-US" -Force
    }

    # A machine value wins over a user value, so Start with Windows goes in the
    # dispatcher's hive only: the admin does not need the phone coming up.
    $set = @()
    function Set-SonalinePolicy {
        param([string]$Root, [string]$Name, $Value)
        $k = "$Root\SOFTWARE\Policies\Sonaline\Desktop"
        if ($null -eq $Value) {
            if (Test-Path $k) { Remove-ItemProperty -Path $k -Name $Name -ErrorAction SilentlyContinue }
        } else { Set-RegValue $k $Name DWord ([int][bool]$Value) }
    }
    Set-SonalinePolicy "HKLM:" "AutoUpdate"         $SonalineAutoUpdate
    Set-SonalinePolicy "HKLM:" "CrashReports"       $SonalineCrashReports
    Set-SonalinePolicy "HKLM:" "TerminalServerMode" $SonalineLeanMode
    if (-not $DispSid) { throw "dispatcher SID not found" }
    Use-UserHive -Sid $DispSid -NtUserDat $DispNtUser -Body {
        param($root)
        Set-SonalinePolicy $root "StartWithWindows" $SonalineStartWithWindows
    }
    foreach ($p in @(@("updates",$SonalineAutoUpdate), @("start with Windows",$SonalineStartWithWindows),
                     @("crash reports",$SonalineCrashReports), @("lean mode",$SonalineLeanMode))) {
        $set += "$($p[0])=" + $(if ($null -eq $p[1]) { "not set" } elseif ($p[1]) { "on" } else { "off" })
    }
    $set -join ", "
}

Invoke-Step "Register Sonaline logon task for $DispatcherUser" {
    $exe = Get-SonalineExe
    if (-not $exe) { Skip-Step "Sonaline not installed yet" }

    # Runs AS the dispatcher, because a copy installed for one user can only be
    # uninstalled properly by that user. Removes such a copy if there is one (two
    # copies compete for phone links), then starts the copy for everyone.
    # Processes are created directly, not through the shell, so the dispatcher's
    # blocked-apps list does not get in the way of the uninstaller.
    $helper = Join-Path $LogDir "Start-Sonaline.ps1"
    $body = @'
# KJ EMS kiosk -- runs at logon. See Provision-KJEMSKiosk.ps1.
param([Parameter(Mandatory=$true)][string]$Path, [switch]$RemoveOnly)
$ErrorActionPreference = 'SilentlyContinue'
function Start-Direct([string]$Exe, [string]$Arguments) {
    $psi = New-Object Diagnostics.ProcessStartInfo
    $psi.FileName = $Exe; $psi.Arguments = $Arguments; $psi.UseShellExecute = $false
    $psi.WorkingDirectory = Split-Path $Exe
    return [Diagnostics.Process]::Start($psi)
}
function Get-OwnCopy {
    Get-ItemProperty 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*' |
        Where-Object { $_.DisplayName -like 'Sonaline*' -and $_.UninstallString }
}
foreach ($e in @(Get-OwnCopy)) {
    $cmd = if ($e.QuietUninstallString) { $e.QuietUninstallString } else { $e.UninstallString }
    if ($cmd -match '(\{[0-9A-Fa-f\-]{36}\})') {
        $exe = "$env:SystemRoot\System32\msiexec.exe"; $a = "/x $($Matches[1]) /qn /norestart"
    }
    elseif ($cmd -match '^"([^"]+)"\s*(.*)$' -or $cmd -match '^(.+?\.exe)\s*(.*)$') {
        $exe = $Matches[1]; $a = $Matches[2]
        if ($a -notmatch '(^|\s)/S(\s|$)') { $a = "$a /S".Trim() }
    }
    else { continue }
    Get-Process Sonaline | Where-Object { $_.Path -and $_.Path -ne $Path } | Stop-Process -Force
    $p = Start-Direct $exe $a
    if ($p) { [void]$p.WaitForExit(60000) }
    # The uninstaller hands over to a copy of itself, so wait for the entry to go
    for ($i = 0; $i -lt 30 -and (Get-OwnCopy); $i++) { Start-Sleep -Seconds 1 }
}
if ($RemoveOnly) { exit [int][bool](Get-OwnCopy) }
[void](Start-Direct $Path '')
exit 0
'@
    Set-Content -Path $helper -Value $body -Encoding UTF8 -Force

    $psExe = Join-Path $PSHOME "powershell.exe"
    $arg   = '-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File "{0}" -Path "{1}"' -f $helper, $exe

    # Same, right now, for the admin running this script
    & $psExe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $helper -Path $exe -RemoveOnly | Out-Null
    $left = ($LASTEXITCODE -ne 0)

    $action  = New-ScheduledTaskAction -Execute $psExe -Argument $arg
    $trigger = New-ScheduledTaskTrigger -AtLogOn -User $DispatcherUser
    $trigger.Delay = "PT15S"
    $principal = New-ScheduledTaskPrincipal -UserId $DispatcherUser -LogonType Interactive -RunLevel Limited
    # Priority 5 = normal. The default (7) would run the phone below every other
    # program, and calls would break up on a busy PC.
    $settings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
                    -StartWhenAvailable -Priority 5
    Register-ScheduledTask -TaskName "KJEMS Sonaline" -Action $action -Trigger $trigger `
        -Principal $principal -Settings $settings -Force | Out-Null

    if ($left) { throw "logon task registered, but your own per-user copy of Sonaline did not uninstall -- remove it in Settings > Apps" }
    "starts at logon: $exe"
}

# -----------------------------------------------------------------------------
# 12b. Jabra Direct -- starts as a BACKGROUND / SYSTEM TRAY app
# -----------------------------------------------------------------------------
Write-Banner "7b. Background (system tray) apps"

# Strips a vendor's own foreground autostart (Run keys + Startup shortcuts) so the
# tray task below is the only thing that launches the app.
function Remove-VendorAutostart {
    param([string]$Match)
    $script:_VendorMatch = $Match
    foreach ($k in @(
        "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run",
        "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run",
        "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run")) {
        if (-not (Test-Path $k)) { continue }
        $props = Get-ItemProperty -Path $k
        foreach ($p in ($props.PSObject.Properties | Where-Object { $_.Name -notlike "PS*" })) {
            if ($p.Name -like "*$Match*" -or "$($p.Value)" -like "*$Match*") {
                Remove-ItemProperty -Path $k -Name $p.Name -ErrorAction SilentlyContinue
            }
        }
    }
    foreach ($d in @((Join-Path $env:ProgramData "Microsoft\Windows\Start Menu\Programs\StartUp"), $DispStartup)) {
        if ($d -and (Test-Path $d)) {
            Get-ChildItem -Path $d -Filter "*.lnk" -ErrorAction SilentlyContinue |
                Where-Object { $_.Name -like "*$Match*" } |
                ForEach-Object { Remove-Item $_.FullName -Force -ErrorAction SilentlyContinue }
        }
    }
    if ($DispSid) {
        Use-UserHive -Sid $DispSid -NtUserDat $DispNtUser -Body {
            param($root)
            $run = "$root\Software\Microsoft\Windows\CurrentVersion\Run"
            if (Test-Path $run) {
                $props = Get-ItemProperty -Path $run
                foreach ($p in ($props.PSObject.Properties | Where-Object { $_.Name -notlike "PS*" })) {
                    if ($p.Name -like "*$($script:_VendorMatch)*" -or "$($p.Value)" -like "*$($script:_VendorMatch)*") {
                        Remove-ItemProperty -Path $run -Name $p.Name -ErrorAction SilentlyContinue
                    }
                }
            }
        }
    }
}

# Logon task that runs the tray launcher. A scheduled task is used (not the Run
# key) because the Task Scheduler service is not subject to the dispatcher's
# DisallowRun policy, and because it can run completely hidden.
function Register-TrayAppTask {
    param([string]$TaskName, [string]$Exe, [string]$Arguments = "", [string]$Delay = "PT25S")
    $helper = Join-Path $LogDir "Start-TrayApp.ps1"
    $psExe  = Join-Path $PSHOME "powershell.exe"
    $a = '-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File "{0}" -Path "{1}"' -f $helper, $Exe
    if ($Arguments) { $a += (' -Arguments "{0}"' -f $Arguments) }

    $action    = New-ScheduledTaskAction -Execute $psExe -Argument $a
    $trigger   = New-ScheduledTaskTrigger -AtLogOn -User $DispatcherUser
    $trigger.Delay = $Delay
    $principal = New-ScheduledTaskPrincipal -UserId $DispatcherUser -LogonType Interactive -RunLevel Limited
    $settings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
                    -StartWhenAvailable -Hidden -ExecutionTimeLimit (New-TimeSpan -Minutes 10)
    Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger `
        -Principal $principal -Settings $settings -Force | Out-Null
}

Invoke-Step "Install the system-tray launcher helper" {
    $helper = Join-Path $LogDir "Start-TrayApp.ps1"
    $body = @'
<#
  Start-TrayApp.ps1 -- KJ EMS kiosk

  Starts an application as a background / system-tray app for the dispatcher.

  It is launched through ShellExecute with SW_HIDE so the process never inherits
  (or opens) a visible console, and then every top-level window the app puts on
  screen is hidden -- including a console window owned by a conhost.exe child,
  which is how Jabra Direct's Electron log ends up on the desktop. Each window is
  hidden only once, so anything the dispatcher opens later from the tray icon
  stays open.
#>
param(
    [Parameter(Mandatory=$true)][string]$Path,
    [string]$Arguments = "",
    [int]$WatchSec = 90
)
if (-not (Test-Path $Path)) { exit 1 }

Add-Type -TypeDefinition @"
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
public class KJWin {
    public delegate bool EnumProc(IntPtr hWnd, IntPtr lParam);
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr lParam);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);

    public static IntPtr[] VisibleWindows(int[] pids) {
        HashSet<uint> want = new HashSet<uint>();
        foreach (int p in pids) { want.Add((uint)p); }
        List<IntPtr> hits = new List<IntPtr>();
        EnumWindows(delegate(IntPtr h, IntPtr l) {
            if (IsWindowVisible(h)) {
                uint pid;
                GetWindowThreadProcessId(h, out pid);
                if (want.Contains(pid)) { hits.Add(h); }
            }
            return true;
        }, IntPtr.Zero);
        return hits.ToArray();
    }
}
"@

$SW_HIDE = 0
$name    = [IO.Path]::GetFileNameWithoutExtension($Path)

# ShellExecute + SW_HIDE: no inherited console, no window on screen
$psi = New-Object Diagnostics.ProcessStartInfo
$psi.FileName         = $Path
$psi.Arguments        = $Arguments
$psi.WorkingDirectory = Split-Path $Path
$psi.UseShellExecute  = $true
$psi.WindowStyle      = [Diagnostics.ProcessWindowStyle]::Hidden
try { $null = [Diagnostics.Process]::Start($psi) } catch { exit 1 }

# The app's own processes, plus any console host (conhost.exe) they spawn -- a
# console window belongs to conhost, not to the app itself.
function Get-AppPids {
    $ids = New-Object System.Collections.Generic.List[int]
    Get-Process -Name $name -ErrorAction SilentlyContinue | ForEach-Object { $ids.Add($_.Id) }
    if ($ids.Count -gt 0) {
        Get-CimInstance Win32_Process -Filter "Name='conhost.exe'" -ErrorAction SilentlyContinue |
            Where-Object { $ids -contains [int]$_.ParentProcessId } |
            ForEach-Object { $ids.Add([int]$_.ProcessId) }
    }
    return $ids.ToArray()
}

# Keep watching for a while: these apps open their main window and their
# first-run / onboarding window many seconds apart.
$seen  = New-Object System.Collections.Generic.HashSet[int64]
$clock = [Diagnostics.Stopwatch]::StartNew()
while ($clock.Elapsed.TotalSeconds -lt $WatchSec) {
    $ids = Get-AppPids
    if ($ids.Length -gt 0) {
        foreach ($h in [KJWin]::VisibleWindows($ids)) {
            if ($seen.Add([int64]$h)) { [void][KJWin]::ShowWindow($h, $SW_HIDE) }
        }
    }
    Start-Sleep -Milliseconds 1000
}
exit 0
'@
    Set-Content -Path $helper -Value $body -Encoding UTF8 -Force
    "helper: $helper"
}

Invoke-Step "Jabra Direct: start in the system tray at logon" {
    $jabra = Get-JabraExe
    if (-not $jabra) { Skip-Step "Jabra Direct not installed yet" }

    Remove-VendorAutostart -Match "jabra"
    Register-TrayAppTask -TaskName "KJEMS Jabra Direct (tray)" -Exe $jabra -Delay "PT25S"
    "tray launch: $jabra"
}

Invoke-Step "Take accessory apps away from $DispatcherUser only" {
    if (-not $DispatcherBlockedAppx -or $DispatcherBlockedAppx.Count -eq 0) { Skip-Step "none configured" }

    # Remove-AppxPackage run AS the dispatcher de-registers the app for that
    # account alone; every other account (the admin) keeps it. It has to run in
    # the dispatcher's own session, hence a logon task. It re-runs at every logon
    # so an app that Windows re-registers after an update goes away again.
    $helper = Join-Path $LogDir "Remove-DispatcherApps.ps1"
    $list   = ($DispatcherBlockedAppx | ForEach-Object { "'" + ($_ -replace "'", "''") + "'" }) -join ","
    $body   = @"
# KJ EMS kiosk -- runs as the dispatcher at logon.
# Removes these Store apps for THIS USER ONLY. Nothing is uninstalled
# machine-wide, so the admin account keeps all of them.
`$ErrorActionPreference = 'SilentlyContinue'
foreach (`$p in @($list)) {
    Get-AppxPackage -Name `$p | ForEach-Object { Remove-AppxPackage -Package `$_.PackageFullName }
}
exit 0
"@
    Set-Content -Path $helper -Value $body -Encoding UTF8 -Force

    $psExe = Join-Path $PSHOME "powershell.exe"
    $arg   = '-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File "{0}"' -f $helper

    $action    = New-ScheduledTaskAction -Execute $psExe -Argument $arg
    $trigger   = New-ScheduledTaskTrigger -AtLogOn -User $DispatcherUser
    $trigger.Delay = "PT10S"
    $principal = New-ScheduledTaskPrincipal -UserId $DispatcherUser -LogonType Interactive -RunLevel Limited
    $settings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
                    -StartWhenAvailable -Hidden -ExecutionTimeLimit (New-TimeSpan -Minutes 15)
    Register-ScheduledTask -TaskName "KJEMS Dispatcher app cleanup" -Action $action -Trigger $trigger `
        -Principal $principal -Settings $settings -Force | Out-Null

    "{0} app(s) removed at {1}'s logon -- admin keeps them" -f $DispatcherBlockedAppx.Count, $DispatcherUser
}

# -----------------------------------------------------------------------------
# 13. Retire the programs that were replaced
# -----------------------------------------------------------------------------
Write-Banner "8b. Replaced programs"

# Logon task, processes, the program itself and its Start menu shortcut
function Remove-ReplacedApp {
    param([string]$NamePattern, [string]$TaskName, [string[]]$Processes, [string]$Shortcut)
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue
    foreach ($n in $Processes) { Get-Process -Name $n -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue }
    $gone = @(Uninstall-Program $NamePattern)
    Remove-Item (Join-Path $env:ProgramData "Microsoft\Windows\Start Menu\Programs\$Shortcut.lnk") -Force -ErrorAction SilentlyContinue
    if (-not $gone.Count) { Skip-Step "not installed" }
    "uninstalled: " + ($gone -join ", ")
}

Invoke-Step "Retire Bria (replaced by Sonaline)" {
    if (-not $RemoveReplacedApps) { Skip-Step "disabled in config" }
    if (-not (Get-SonalineExe))   { Skip-Step "Sonaline is not installed -- keeping Bria" }
    Remove-ReplacedApp -NamePattern "Bria Enterprise" -TaskName "Launch Bria for Dispatcher" `
        -Processes @('BriaEnterprise','Bria') -Shortcut "Bria Enterprise"
}

Invoke-Step "Retire Lexip (replaced by PTT Side Buttons)" {
    if (-not $RemoveReplacedApps) { Skip-Step "disabled in config" }
    # While Lexip runs it turns the side buttons into joystick buttons, which the
    # extension cannot see -- but without a working extension it is the only way
    # to talk from the mouse, so it stays until ours can really be installed.
    if (-not ((Test-ChromeEnrolled) -and (Test-PttFiles))) { Skip-Step "PTT extension cannot be installed yet -- keeping Lexip" }
    Remove-ReplacedApp -NamePattern "Lexip Control Software" -TaskName "KJEMS Lexip Control (tray)" `
        -Processes @('lcp','LexipControlSoftware','Lexip') -Shortcut "Lexip Control"
}

# =============================================================================
#  SUMMARY
# =============================================================================
$ok   = @($script:Results | Where-Object { $_.Status -eq "OK"   }).Count
$skip = @($script:Results | Where-Object { $_.Status -eq "SKIP" }).Count
$fail = @($script:Results | Where-Object { $_.Status -eq "FAIL" }).Count

Write-Banner "SUMMARY   |   OK: $ok   SKIP: $skip   FAIL: $fail"
foreach ($r in $script:Results) {
    switch ($r.Status) {
        "OK"   { $c="Green";  $tag="[ OK ]" }
        "SKIP" { $c="Yellow"; $tag="[SKIP]" }
        "FAIL" { $c="Red";    $tag="[FAIL]" }
    }
    $line = "  {0}  {1,-52}" -f $tag, $r.Step
    if ($r.Detail -and $r.Status -ne "OK") { $line += "  -- " + $r.Detail }
    Write-Host $line -ForegroundColor $c
}
Write-Host ""
if ($fail -gt 0) {
    Write-Host "  $fail step(s) FAILED. See details above and the log:" -ForegroundColor Red
    Write-Host "  $LogFile" -ForegroundColor Red
} else {
    Write-Host "  All steps completed with no failures. Reboot recommended." -ForegroundColor Green
}
Write-Host ""

# CSV summary alongside the log
$script:Results | Export-Csv -Path (Join-Path $LogDir "Provision_$stamp.csv") -NoTypeInformation -Encoding UTF8

Stop-Transcript | Out-Null
if ($fail -gt 0) { exit 1 } else { exit 0 }
