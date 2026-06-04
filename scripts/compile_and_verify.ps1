$ErrorActionPreference='Stop'
$root=Join-Path $env:LOCALAPPDATA 'HermesUltimateRefresh'
$src=Join-Path $root 'UltimatePerformanceRefreshProgress.cs'
$exe=Join-Path $root 'UltimatePerformanceRefresh.exe'
$csc="$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
if(-not (Test-Path $csc)){ $csc="$env:WINDIR\Microsoft.NET\Framework\v4.0.30319\csc.exe" }
& $csc /nologo /target:winexe /optimize+ /platform:anycpu /out:$exe /reference:System.Windows.Forms.dll /reference:System.Drawing.dll $src
if($LASTEXITCODE -ne 0){ throw "csc failed $LASTEXITCODE" }
$p=Start-Process -FilePath $exe -ArgumentList '--verify' -Wait -PassThru -RedirectStandardOutput (Join-Path $root 'verify-50x-output.txt') -RedirectStandardError (Join-Path $root 'verify-50x-error.txt')
$out=Get-Content -LiteralPath (Join-Path $root 'verify-50x-output.txt') -Raw -ErrorAction SilentlyContinue
$err=Get-Content -LiteralPath (Join-Path $root 'verify-50x-error.txt') -Raw -ErrorAction SilentlyContinue
$hash=(Get-FileHash -Algorithm SHA256 -LiteralPath $exe).Hash.ToLowerInvariant()
[pscustomobject]@{Exe=$exe; Exists=(Test-Path $exe); Size=(Get-Item $exe).Length; SHA256=$hash; VerifyExit=$p.ExitCode; Output=$out; Error=$err} | Format-List | Out-String -Width 4096
