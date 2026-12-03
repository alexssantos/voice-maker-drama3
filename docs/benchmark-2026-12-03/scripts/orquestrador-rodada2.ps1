$ErrorActionPreference="Stop"
$Pasta="C:\Users\arkan\AppData\Local\Temp\claude\s\545943008314\scratchpad\r2"
$Repo="D:\workspace\claude-motion-videos"
$env:AI_TOOLS="D:/workspace/ai-tools"
$env:DRAMA3_REFERENCIAS="$Repo\pipeline\voz\referencias"
$env:DRAMA3_PRONUNCIAS="$Repo\pipeline\voz\pronuncias.json"
$env:DRAMA3_ESTADO="$Repo\apps\estudio"
$mod="$Repo\pipeline\voz\drama3"
$tts="$mod\drama3-tts.ps1"
Remove-Item "$Pasta\parar" -ErrorAction SilentlyContinue
"inicio" | Set-Content "$Pasta\fase.txt"
Start-Process powershell -ArgumentList "-NoProfile","-File","$Pasta\amostrador.ps1","-Pasta","$Pasta" -WindowStyle Hidden | Out-Null
Start-Process powershell -ArgumentList "-NoProfile","-File","$Pasta\amostrador2.ps1","-Pasta","$Pasta" -WindowStyle Hidden | Out-Null
function Pegar-Trava {
  while($true){
    try { $f=New-Object IO.FileStream("$Repo\apps\estudio\.gpu.lock",[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
      [IO.File]::WriteAllText("$Repo\apps\estudio\.gpu.dono",(@{quem="teste Drama 3 rodada 2";pid=$PID;desde=(Get-Date).ToString("o")}|ConvertTo-Json -Compress))
      return $f } catch { Start-Sleep 20 }
  }
}
$res=@()
function Salvar($n,$rc,$d){ $script:res+=[pscustomobject]@{nome=$n;rc=$rc;parede_s=[math]::Round($d,1)}; $script:res | ConvertTo-Json | Set-Content "$Pasta\resumo-execucoes.json" }
function Rodar-CLI($nome,$amo,$economia,$cache){
  $trava=Pegar-Trava
  $nome | Set-Content "$Pasta\fase.txt"
  $a=@("-NoProfile","-ExecutionPolicy","Bypass","-File",$tts,"-Texto","$Pasta\textos\$amo.txt","-Saida","$Pasta\$nome.wav","-Ref","alex-santos-original-60-s","-Seed","7","-Temperatura","0.7","-TopP","1","-Velocidade","1.10","-CacheExperts","$cache")
  if($economia){ $a+="-Economia" }
  $ini=Get-Date
  $p=Start-Process powershell -ArgumentList $a -Wait -PassThru -NoNewWindow -RedirectStandardOutput "$Pasta\$nome.log" -RedirectStandardError "$Pasta\$nome.err"
  $d=((Get-Date)-$ini).TotalSeconds
  "ocioso" | Set-Content "$Pasta\fase.txt"
  $trava.Dispose(); Remove-Item "$Repo\apps\estudio\.gpu.dono" -ErrorAction SilentlyContinue
  Salvar $nome $p.ExitCode $d
  Start-Sleep 15
}
# A: repeticao x3 (1 min), alternando os modos
foreach($i in 1,2,3){ Rodar-CLI "rep-pinado-$i" "60s" $false 12; Rodar-CLI "rep-economia-$i" "60s" $true 12 }
# B: cache de experts 8 e 16 (12 = baseline da repeticao)
foreach($c in 8,16){ Rodar-CLI "cache-pinado-$c" "60s" $false $c }
foreach($c in 8,16){ Rodar-CLI "cache-economia-$c" "60s" $true $c }
# C: fila (modelo carregado uma vez), 4 amostras em sequencia, por modo
foreach($modo in "pinado","economia"){
  $fdir="$Pasta\fila-$modo"; Remove-Item $fdir -Recurse -Force -ErrorAction SilentlyContinue; New-Item -ItemType Directory $fdir | Out-Null
  $ha=@("-NoProfile","-ExecutionPolicy","Bypass","-File","$mod\drama3-fila.ps1","-Fila",$fdir,"-GracaSeg","45")
  if($modo -eq "economia"){ $ha+="-Economia" }
  $host_=Start-Process powershell -ArgumentList $ha -PassThru -WindowStyle Hidden
  foreach($amo in "10s","30s","60s","300s"){
    $nome="fila-$modo-$amo"; $nome | Set-Content "$Pasta\fase.txt"
    $ini=Get-Date
    $p=Start-Process powershell -ArgumentList @("-NoProfile","-ExecutionPolicy","Bypass","-File","$mod\pedir.ps1","-Texto","$Pasta\textos\$amo.txt","-Saida","$Pasta\$nome.wav","-Ref","alex-santos-original-60-s","-Seed","7","-Temperatura","0.7","-TopP","1","-Velocidade","1.10","-Fila",$fdir,"-SemAnfitriao","-Quem","bench $nome") -Wait -PassThru -NoNewWindow -RedirectStandardOutput "$Pasta\$nome.log" -RedirectStandardError "$Pasta\$nome.err"
    Salvar $nome $p.ExitCode (((Get-Date)-$ini).TotalSeconds)
  }
  "ocioso" | Set-Content "$Pasta\fase.txt"
  $host_.WaitForExit(300000) | Out-Null
  Start-Sleep 20
}
New-Item "$Pasta\parar" -ItemType File | Out-Null
"FIM" | Set-Content "$Pasta\fase.txt"
