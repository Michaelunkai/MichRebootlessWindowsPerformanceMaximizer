param([switch]$NoPause)
$ErrorActionPreference = 'SilentlyContinue'
$script:Root = Split-Path -Path $PSCommandPath -Parent
$script:Log = Join-Path $script:Root 'last-run.log'
function Log([string]$m){ Add-Content -LiteralPath $script:Log -Value ('{0:yyyy-MM-dd HH:mm:ss.fff} {1}' -f (Get-Date),$m) -Encoding UTF8 }
function Step([string]$name){ Log ('STEP '+$name) }
function Invoke-Safe([string]$name,[scriptblock]$block){ Step $name; try{ & $block; Log ('DONE '+$name) }catch{ Log ('ERR '+$name+' '+$_.Exception.Message) } }
function RunNative([string]$file,[string[]]$argv,[int]$timeoutMs){
  try{
    if(-not (Test-Path -LiteralPath $file)){ Log ('SKIP missing '+$file); return }
    $argText=''; if($argv){ $argText=($argv|Where-Object{$_ -ne $null -and $_ -ne ''}) -join ' ' }
    if([string]::IsNullOrWhiteSpace($argText)){ $p=Start-Process -FilePath $file -WindowStyle Hidden -PassThru -ErrorAction SilentlyContinue } else { $p=Start-Process -FilePath $file -ArgumentList $argText -WindowStyle Hidden -PassThru -ErrorAction SilentlyContinue }
    if($p){ if(-not $p.WaitForExit($timeoutMs)){ try{$p.Kill()}catch{}; Log ('TIMEOUT '+$file+' '+$argText) } elseif($p.ExitCode -eq 0){ Log ('OK '+$file+' '+$p.ExitCode+' '+$argText) } else { Log ('EXIT '+$file+' '+$p.ExitCode+' '+$argText) } }
  }catch{ Log ('ERR '+$file+' '+$_.Exception.Message) }
}
function Get-MemLine([string]$prefix){ try{ $os=Get-CimInstance Win32_OperatingSystem; $free=[math]::Round($os.FreePhysicalMemory/1024,1); $total=[math]::Round($os.TotalVisibleMemorySize/1024,1); Log ("$prefix memory-free-mb=$free memory-total-mb=$total processes=$((Get-Process).Count)") }catch{} }
Set-Content -LiteralPath $script:Log -Value ('START {0:yyyy-MM-dd HH:mm:ss.fff}' -f (Get-Date)) -Encoding UTF8
Get-MemLine 'BEFORE'
Invoke-Safe 'deep native memory trim, standby purge, low-priority purge, pressure flush' {
$code = @"
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.InteropServices;
public static class RefreshNativeUltra {
 [StructLayout(LayoutKind.Sequential)] public class MEMORYSTATUSEX { public uint dwLength; public uint dwMemoryLoad; public ulong ullTotalPhys; public ulong ullAvailPhys; public ulong ullTotalPageFile; public ulong ullAvailPageFile; public ulong ullTotalVirtual; public ulong ullAvailVirtual; public ulong ullAvailExtendedVirtual; public MEMORYSTATUSEX(){dwLength=(uint)Marshal.SizeOf(typeof(MEMORYSTATUSEX));} }
 [DllImport("kernel32.dll", SetLastError=true)] static extern bool GlobalMemoryStatusEx([In,Out] MEMORYSTATUSEX lpBuffer);
 [DllImport("kernel32.dll", SetLastError=true)] static extern IntPtr OpenProcess(UInt32 access, bool inherit, UInt32 pid);
 [DllImport("kernel32.dll", SetLastError=true)] static extern bool SetProcessWorkingSetSize(IntPtr h, IntPtr min, IntPtr max);
 [DllImport("kernel32.dll", SetLastError=true)] static extern bool CloseHandle(IntPtr h);
 [DllImport("ntdll.dll")] static extern int NtSetSystemInformation(int cls, ref int info, int len);
 [DllImport("ntdll.dll")] static extern int RtlAdjustPrivilege(int priv, bool enable, bool currentThread, out bool enabled);
 [DllImport("kernel32.dll", SetLastError=true)] static extern bool SetSystemFileCacheSize(IntPtr minFileCacheSize, IntPtr maxFileCacheSize, int flags);
 const UInt32 PROCESS_SET_QUOTA = 0x0100; const UInt32 PROCESS_QUERY_LIMITED_INFORMATION = 0x1000;
 public static string TrimWorkingSets(){ int ok=0, fail=0; foreach(Process p in Process.GetProcesses()){ try{ IntPtr h=OpenProcess(PROCESS_SET_QUOTA|PROCESS_QUERY_LIMITED_INFORMATION,false,(UInt32)p.Id); if(h!=IntPtr.Zero){ if(SetProcessWorkingSetSize(h,new IntPtr(-1),new IntPtr(-1))) ok++; else fail++; CloseHandle(h);} else fail++; }catch{ fail++; } } return "trim-ok="+ok+" trim-skip="+fail; }
 public static string PurgeList(int v){ try{ bool en; RtlAdjustPrivilege(13,true,false,out en); int x=v; int s=NtSetSystemInformation(80, ref x, 4); return "memory-list-"+v+"-status="+s; } catch(Exception e){ return "memory-list-"+v+"-error="+e.GetType().Name; } }
 public static string TrimFileCache(){ try{ bool en; RtlAdjustPrivilege(5,true,false,out en); bool ok=SetSystemFileCacheSize(new IntPtr(-1), new IntPtr(-1), 0); return "file-cache-trim="+ok; } catch(Exception e){ return "file-cache-error="+e.GetType().Name; } }
 public static string PressureFlush(int maxGb){ try{ MEMORYSTATUSEX m=new MEMORYSTATUSEX(); GlobalMemoryStatusEx(m); ulong avail=m.ullAvailPhys; long target=(long)Math.Min((ulong)maxGb*1024UL*1024UL*1024UL, avail/2); if(target < 512L*1024L*1024L) return "pressure-skip-low-free"; List<byte[]> blocks=new List<byte[]>(); long done=0; const int chunk=64*1024*1024; while(done+chunk<target){ byte[] b=new byte[chunk]; for(int i=0;i<b.Length;i+=1024*1024){ b[i]=1; } blocks.Add(b); done+=chunk; } blocks.Clear(); GC.Collect(); GC.WaitForPendingFinalizers(); GC.Collect(); return "pressure-flush-touched-mb="+(done/1024/1024); }catch(Exception e){ return "pressure-error="+e.GetType().Name; } }
}
"@
Add-Type -TypeDefinition $code -ErrorAction SilentlyContinue | Out-Null
Log ([RefreshNativeUltra]::TrimWorkingSets())
foreach($i in @(0,1,2,3,4,5)){ Log ([RefreshNativeUltra]::PurgeList($i)) }
Log ([RefreshNativeUltra]::TrimFileCache())
Log ([RefreshNativeUltra]::PressureFlush(8))
Log ([RefreshNativeUltra]::TrimWorkingSets())
foreach($i in @(4,5)){ Log ([RefreshNativeUltra]::PurgeList($i)) }
}
Invoke-Safe 'managed garbage collection double sweep' { [GC]::Collect(); [GC]::WaitForPendingFinalizers(); [GC]::Collect() }
Invoke-Safe 'DNS resolver and DNS client cache hard flush' { RunNative "$env:SystemRoot\System32\ipconfig.exe" @('/flushdns') 15000; try{ Clear-DnsClientCache -ErrorAction SilentlyContinue; Log 'OK Clear-DnsClientCache' }catch{} }
Invoke-Safe 'NetBIOS cache refresh and re-register' { RunNative "$env:SystemRoot\System32\nbtstat.exe" @('-R') 10000; RunNative "$env:SystemRoot\System32\nbtstat.exe" @('-RR') 10000 }
Invoke-Safe 'ARP and IP route/destination cache refresh' { RunNative "$env:SystemRoot\System32\arp.exe" @('-d','*') 10000; RunNative "$env:SystemRoot\System32\netsh.exe" @('interface','ip','delete','destinationcache') 15000; RunNative "$env:SystemRoot\System32\netsh.exe" @('interface','ipv6','delete','destinationcache') 15000 }
Invoke-Safe 'WinHTTP and proxy state touch' { RunNative "$env:SystemRoot\System32\netsh.exe" @('winhttp','show','proxy') 10000 }
Invoke-Safe 'environment, policy, shell, app-model broadcast refresh' {
$code2=@"
using System; using System.Runtime.InteropServices;
public static class ShellRefreshUltra { [DllImport("user32.dll", CharSet=CharSet.Auto, SetLastError=true)] static extern IntPtr SendMessageTimeout(IntPtr hWnd,uint Msg,UIntPtr wParam,string lParam,uint fuFlags,uint uTimeout,out UIntPtr r); [DllImport("shell32.dll")] static extern void SHChangeNotify(int wEventId,uint uFlags,IntPtr a,IntPtr b); public static void DoIt(){ UIntPtr r; SendMessageTimeout(new IntPtr(0xffff),0x001A,UIntPtr.Zero,"Environment",0x0002,3000,out r); SendMessageTimeout(new IntPtr(0xffff),0x001A,UIntPtr.Zero,"Policy",0x0002,3000,out r); SHChangeNotify(0x08000000,0,IntPtr.Zero,IntPtr.Zero); SHChangeNotify(0x00002000,0,IntPtr.Zero,IntPtr.Zero); SHChangeNotify(0x00001000,0,IntPtr.Zero,IntPtr.Zero); } }
"@
Add-Type -TypeDefinition $code2 -ErrorAction SilentlyContinue | Out-Null; [ShellRefreshUltra]::DoIt(); RunNative "$env:SystemRoot\System32\rundll32.exe" @('user32.dll,UpdatePerUserSystemParameters') 10000; try{ (New-Object -ComObject Shell.Application).Namespace(0).Self.InvokeVerb('Refresh'); Log 'OK shell com refresh' }catch{}
}
Invoke-Safe 'graphics driver/compositor nudge' { try{ $sh=New-Object -ComObject WScript.Shell; $sh.SendKeys('^+#{B}'); Start-Sleep -Milliseconds 700; Log 'OK sent Win+Ctrl+Shift+B' }catch{ Log ('ERR display key '+$_.Exception.Message) } }
Invoke-Safe 'Explorer icon thumbnail jump-list cache cleanup' {
$patterns=@("$env:LOCALAPPDATA\IconCache.db","$env:LOCALAPPDATA\Microsoft\Windows\Explorer\iconcache_*.db","$env:LOCALAPPDATA\Microsoft\Windows\Explorer\thumbcache_*.db","$env:APPDATA\Microsoft\Windows\Recent\AutomaticDestinations\*.automaticDestinations-ms")
$deleted=0;$skipped=0;$bytes=0
foreach($pat in $patterns){ Get-ChildItem -Path $pat -Force -ErrorAction SilentlyContinue | ForEach-Object { try{ if(-not $_.PSIsContainer){$bytes+=$_.Length}; Remove-Item -LiteralPath $_.FullName -Force -ErrorAction Stop; $deleted++ }catch{$skipped++} } }
Log "shell-cache-deleted=$deleted shell-cache-skipped=$skipped shell-cache-bytes=$bytes"
}
Invoke-Safe 'WER DeliveryOptimization DirectX shader stale queues cleanup' {
$dirs=@("$env:LOCALAPPDATA\Microsoft\Windows\WER\ReportArchive","$env:LOCALAPPDATA\Microsoft\Windows\WER\ReportQueue","$env:ProgramData\Microsoft\Windows\WER\ReportArchive","$env:ProgramData\Microsoft\Windows\WER\ReportQueue","$env:ProgramData\Microsoft\Windows\DeliveryOptimization\Cache","$env:LOCALAPPDATA\D3DSCache")
$deleted=0;$skipped=0;$bytes=0;$cut=(Get-Date).AddHours(-6)
foreach($d in $dirs){ if(Test-Path -LiteralPath $d){ Get-ChildItem -LiteralPath $d -Force -Recurse -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -lt $cut } | Select-Object -First 2500 | ForEach-Object { try{ if(-not $_.PSIsContainer){$bytes+=$_.Length}; Remove-Item -LiteralPath $_.FullName -Recurse -Force -ErrorAction Stop; $deleted++ }catch{$skipped++} } } }
Log "system-cache-deleted=$deleted system-cache-skipped=$skipped system-cache-bytes=$bytes"
}
Invoke-Safe 'browser GPU shader code caches aggressive stale cleanup without closing browsers' {
$roots=@("$env:LOCALAPPDATA\Google\Chrome\User Data","$env:LOCALAPPDATA\Microsoft\Edge\User Data","$env:APPDATA\Mozilla\Firefox\Profiles") | Where-Object { Test-Path -LiteralPath $_ }
$names=@('GPUCache','ShaderCache','DawnCache','GrShaderCache','Code Cache','Cache','Service Worker')
$deleted=0;$skipped=0;$bytes=0;$cut=(Get-Date).AddHours(-2)
foreach($r in $roots){ Get-ChildItem -LiteralPath $r -Directory -Recurse -Force -ErrorAction SilentlyContinue | Where-Object { $names -contains $_.Name } | Select-Object -First 160 | ForEach-Object { Get-ChildItem -LiteralPath $_.FullName -Force -Recurse -ErrorAction SilentlyContinue | Where-Object {$_.LastWriteTime -lt $cut} | Select-Object -First 3500 | ForEach-Object { try{ if(-not $_.PSIsContainer){$bytes+=$_.Length}; Remove-Item -LiteralPath $_.FullName -Recurse -Force -ErrorAction Stop; $deleted++ }catch{$skipped++} } } }
Log "browser-cache-deleted=$deleted browser-cache-skipped=$skipped browser-cache-bytes=$bytes"
}
Invoke-Safe 'temp cleanup bounded unlocked top-level trees' {
$dirs=@($env:TEMP,"$env:LOCALAPPDATA\Temp","$env:WINDIR\Temp") | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -Unique
$cut=(Get-Date).AddMinutes(-20); $deadline=(Get-Date).AddSeconds(25); $deleted=0;$skipped=0;$bytes=0
foreach($d in $dirs){
  if((Get-Date) -gt $deadline){ break }
  Get-ChildItem -LiteralPath $d -Force -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -lt $cut } | Select-Object -First 700 | ForEach-Object {
    if((Get-Date) -gt $deadline){ return }
    try{
      $target=$_.FullName; $len=0
      if($_.PSIsContainer){ Get-ChildItem -LiteralPath $target -File -Recurse -Force -ErrorAction SilentlyContinue | Select-Object -First 3000 | ForEach-Object { $script:__tempBytes += $_.Length } } else { $len=$_.Length; $script:__tempBytes += $len }
      Remove-Item -LiteralPath $target -Recurse -Force -ErrorAction Stop; $deleted++
    }catch{ $skipped++ }
  }
}
if($script:__tempBytes){ $bytes=$script:__tempBytes }
Log "temp-deleted=$deleted temp-skipped=$skipped temp-file-bytes=$bytes"
}
Invoke-Safe 'enable Ultimate Performance power mode immediately' {
try{
  $pc="$env:SystemRoot\System32\powercfg.exe"
  $dup = & $pc /duplicatescheme e9a42b02-d5df-448d-aa00-03f14749eb61 2>&1 | Out-String
  $guid = ([regex]::Match($dup,'[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}')).Value
  if($guid){ RunNative $pc @('/setactive',$guid) 10000 } else { Log 'SKIP duplicate-guid-not-found' }
}catch{ Log ('ERR duplicate ultimate '+$_.Exception.Message) }
RunNative "$env:SystemRoot\System32\powercfg.exe" @('/setacvalueindex','scheme_current','sub_processor','PROCTHROTTLEMIN','100') 10000
RunNative "$env:SystemRoot\System32\powercfg.exe" @('/setacvalueindex','scheme_current','sub_processor','PROCTHROTTLEMAX','100') 10000
RunNative "$env:SystemRoot\System32\powercfg.exe" @('/setacvalueindex','scheme_current','sub_processor','PERFINCPOL','2') 10000
RunNative "$env:SystemRoot\System32\powercfg.exe" @('/setacvalueindex','scheme_current','sub_disk','DISKIDLE','0') 10000
RunNative "$env:SystemRoot\System32\powercfg.exe" @('/setactive','scheme_current') 10000
RunNative "$env:SystemRoot\System32\powercfg.exe" @('/getactivescheme') 10000
}
Invoke-Safe 'active power scheme touch' { RunNative "$env:SystemRoot\System32\powercfg.exe" @('/getactivescheme') 10000 }
Invoke-Safe 'final trim after cleanup' {
try{ Log ([RefreshNativeUltra]::TrimWorkingSets()); Log ([RefreshNativeUltra]::TrimFileCache()) }catch{}
}
Get-MemLine 'AFTER'
Log ('END {0:yyyy-MM-dd HH:mm:ss.fff}' -f (Get-Date))
