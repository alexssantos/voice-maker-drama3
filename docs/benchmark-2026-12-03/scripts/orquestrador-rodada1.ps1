$ErrorActionPreference="Stop"
$Pasta="C:\Users\arkan\AppData\Local\Temp\claude\s\545943008314\scratchpad\teste60"
$Repo="D:\workspace\claude-motion-videos"
$env:AI_TOOLS="D:/workspace/ai-tools"
$env:DRAMA3_REFERENCIAS="$Repo\pipeline\voz\referencias"
$env:DRAMA3_PRONUNCIAS="$Repo\pipeline\voz\pronuncias.json"
$env:DRAMA3_ESTADO="$Repo\apps\estudio"
$tts="$Repo\pipeline\voz\drama3\drama3-tts.ps1"
Remove-Item "$Pasta\parar" -ErrorAction SilentlyContinue
"inicio" | Set-Content "$Pasta\fase.txt"
$amost=Start-Process powershell -ArgumentList "-NoProfile","-File","$Pasta\amostrador.ps1","-Pasta","$Pasta" -PassThru -WindowStyle Hidden
function Pegar-Trava {
  while($true){
    try { $f=New-Object IO.FileStream("$Repo\apps\estudio\.gpu.lock",[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
      [IO.File]::WriteAllText("$Repo\apps\estudio\.gpu.dono",(@{quem="teste ref 60 s (pinado x economia)";pid=$PID;desde=(Get-Date).ToString("o")}|ConvertTo-Json -Compress))
      return $f } catch { Start-Sleep 20 }
  }
}
$res=@()
foreach($modo in "pinado","economia"){
  foreach($amo in "10s","30s","60s","300s"){
    $nome="$modo-$amo"; $wav="$Pasta\$nome.wav"
    $trava=Pegar-Trava
    $nome | Set-Content "$Pasta\fase.txt"
    $args=@("-NoProfile","-ExecutionPolicy","Bypass","-File",$tts,"-Texto","$Pasta\textos\$amo.txt","-Saida",$wav,"-Ref","alex-santos-original-60-s","-Seed","7","-Temperatura","0.7","-TopP","1","-Velocidade","1.10")
    if($modo -eq "economia"){ $args+="-Economia" }
    $ini=Get-Date
    $p=Start-Process powershell -ArgumentList $args -Wait -PassThru -NoNewWindow -RedirectStandardOutput "$Pasta\$nome.log" -RedirectStandardError "$Pasta\$nome.err"
    $dur=((Get-Date)-$ini).TotalSeconds
    "ocioso" | Set-Content "$Pasta\fase.txt"
    $trava.Dispose(); Remove-Item "$Repo\apps\estudio\.gpu.dono" -ErrorAction SilentlyContinue
    $res+=[pscustomobject]@{nome=$nome;rc=$p.ExitCode;parede_s=[math]::Round($dur,1)}
    $res | ConvertTo-Json | Set-Content "$Pasta\resumo-execucoes.json"
    Start-Sleep 15
  }
}
New-Item "$Pasta\parar" -ItemType File | Out-Null
"FIM" | Set-Content "$Pasta\fase.txt"
