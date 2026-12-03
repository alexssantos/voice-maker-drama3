param([string]$Pasta)
$ErrorActionPreference="SilentlyContinue"
$ci=[Globalization.CultureInfo]::InvariantCulture
$cc=New-Object Diagnostics.PerformanceCounter("Memory","Committed Bytes")
$cl=New-Object Diagnostics.PerformanceCounter("Memory","Commit Limit")
$av=New-Object Diagnostics.PerformanceCounter("Memory","Available MBytes")
$cpu=New-Object Diagnostics.PerformanceCounter("Processor Information","% Processor Utility","_Total")
$null=$cpu.NextValue()
$csv=Join-Path $Pasta "recursos.csv"
"t_s,fase,ram_total_gb,ram_livre_gb,ram_disp_gb,commit_gb,commit_limite_gb,virt_disp_gb,vram_usada_mb,vram_total_mb,gpu_util,motor_ws_gb,motor_priv_gb,motor_cpu_pct,cpu_sis_pct" | Out-File $csv -Encoding ascii
$t0=Get-Date; $prevCpu=$null;$prevT=$null
while(-not (Test-Path (Join-Path $Pasta "parar"))){
  $t=(Get-Date); $fase=(Get-Content (Join-Path $Pasta "fase.txt") -ErrorAction SilentlyContinue | Select -First 1)
  $os=Get-CimInstance Win32_OperatingSystem
  $g=(& nvidia-smi --query-gpu=memory.used,memory.total,utilization.gpu --format=csv,noheader,nounits) -split ',\s*'
  $p=Get-Process audiocpp_cli,audiocpp_server -ErrorAction SilentlyContinue | Select -First 1
  $ws=0;$pv=0;$cp=0
  if($p){ $ws=$p.WorkingSet64/1GB; $pv=$p.PrivateMemorySize64/1GB; $c=$p.TotalProcessorTime.TotalSeconds
    if($prevCpu -ne $null -and $t -gt $prevT){ $cp=100*($c-$prevCpu)/(($t-$prevT).TotalSeconds) }; $prevCpu=$c;$prevT=$t } else {$prevCpu=$null}
  $row=@([math]::Round(($t-$t0).TotalSeconds,1),$fase,
   [math]::Round($os.TotalVisibleMemorySize/1MB,2),[math]::Round($os.FreePhysicalMemory/1MB,2),[math]::Round($av.NextValue()/1024,2),
   [math]::Round($cc.NextValue()/1GB,2),[math]::Round($cl.NextValue()/1GB,2),[math]::Round(($cl.NextValue()-$cc.NextValue())/1GB,2),
   $g[0],$g[1],$g[2],[math]::Round($ws,2),[math]::Round($pv,2),[math]::Round($cp,0),[math]::Round($cpu.NextValue(),0))
  ($row | % { if($_ -is [double]){$_.ToString($ci)}else{"$_"} }) -join "," | Out-File $csv -Append -Encoding ascii
  Start-Sleep -Milliseconds 1500
}
