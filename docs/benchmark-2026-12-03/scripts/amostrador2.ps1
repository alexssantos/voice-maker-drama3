param([string]$Pasta)
$ErrorActionPreference="SilentlyContinue"
$ci=[Globalization.CultureInfo]::InvariantCulture
$dr=New-Object Diagnostics.PerformanceCounter("PhysicalDisk","Disk Read Bytes/sec","_Total")
$pi=New-Object Diagnostics.PerformanceCounter("Memory","Pages Input/sec")
$pf=New-Object Diagnostics.PerformanceCounter("Paging File","% Usage","_Total")
$st=New-Object Diagnostics.PerformanceCounter("Memory","Standby Cache Normal Priority Bytes")
$mf=New-Object Diagnostics.PerformanceCounter("Memory","Modified Page List Bytes")
$csv=Join-Path $Pasta "disco.csv"
"hora,fase,disco_leit_mbs,paginas_entrada_s,pagefile_uso_pct,standby_gb,modificada_gb" | Out-File $csv -Encoding ascii
while(-not (Test-Path (Join-Path $Pasta "parar"))){
  $fase=(Get-Content (Join-Path $Pasta "fase.txt") -ErrorAction SilentlyContinue | Select -First 1)
  $r=@((Get-Date).ToString("HH:mm:ss"),$fase,[math]::Round($dr.NextValue()/1MB,1),[math]::Round($pi.NextValue(),0),[math]::Round($pf.NextValue(),1),[math]::Round($st.NextValue()/1GB,2),[math]::Round($mf.NextValue()/1GB,2))
  ($r | % { if($_ -is [double]){$_.ToString($ci)}else{"$_"} }) -join "," | Out-File $csv -Append -Encoding ascii
  Start-Sleep -Milliseconds 1500
}
