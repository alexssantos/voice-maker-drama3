# Instala (ou confere) o que o Drama 3 precisa fora deste repositório: o motor audio.cpp e o modelo GGUF.
# Nada disso é versionado no git (motor: zips anexados ao release motor-v<versão> deste repositório ou do audio.cpp; modelo: 23 GB sob a Fish Audio Community License).
# O motor fica DENTRO deste repositório, na pasta motor\ (ignorada pelo git); o modelo, fora, em AI_TOOLS.
#
#   .\instalar.ps1 -Verificar            confere motor, modelo, GPU e RAM; não baixa nada
#   .\instalar.ps1                       baixa o que faltar (retoma download interrompido) e confere o SHA-256
#   .\instalar.ps1 -AiTools E:\ia        outra raiz (padrão: $env:AI_TOOLS ou D:\workspace\ai-tools)
#   .\instalar.ps1 -Origem oficial      motor direto do GitHub do audio.cpp (padrão "auto": release deste repo, senão o oficial)
#   .\instalar.ps1 -SemModelo            só o motor;  -SemMotor: só o modelo;  -ConferirSha: SHA-256 do modelo também no -Verificar (~1 min)
#
# Layout (o mesmo que drama3-tts.ps1 e drama3-fila.ps1 esperam):
#   <este repositório>\motor\audiocpp-<versão>\audiocpp_cli.exe, audiocpp_server.exe, DLLs   (DRAMA3_MOTOR muda a pasta)
#   <AI_TOOLS>\modelos\drama3\drama-3-backbone-8bit-experts-Q4_K_S.gguf
param(
  [string]$AiTools = "",
  [string]$Versao = "0.9.6",
  [switch]$Verificar,
  [switch]$SemMotor,
  [switch]$SemModelo,
  [switch]$ConferirSha,
  # De onde vem o motor: "release" = zips anexados ao release motor-v<versão> deste repositório (precisa do gh logado), "oficial" = GitHub do audio.cpp,
  # "auto" (padrão) = tenta o release e, se não der, o oficial. Os dois são o mesmo zip: o SHA-256 confere igual.
  [ValidateSet("auto", "release", "oficial")] [string]$Origem = "auto"
)
$ErrorActionPreference = "Stop"
try { [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false) } catch { }
$AI = if ($AiTools) { $AiTools } elseif ($env:AI_TOOLS) { $env:AI_TOOLS } else { "D:\workspace\ai-tools" }

# Versões do motor conhecidas (zips do GitHub Releases de 0xShug0/audio.cpp, build Windows x64 com CUDA 13.3). Outra versão baixa sem conferir o hash.
$motorHashes = @{
  "0.9.6" = @{
    "audio-v0.9.6-bin-windows-x64-cuda13.3.zip"    = "05e3f7ac7753992e57caeeb223af45669a85e4cd56a539f16453cdb3e78ef494"
    "audio-v0.9.6-cudart-windows-x64-cuda13.3.zip" = "79cb17e005b0f614b2938dc3294c98e80ee9aafd696492ccefb0247faef4aac2"
  }
  "0.9.4" = @{
    "audio-v0.9.4-bin-windows-x64-cuda13.3.zip"    = "b05eceb8aa0a29e618b3af87e0c2fd0fb665034d181096eb868ed856bf656b8b"
    "audio-v0.9.4-cudart-windows-x64-cuda13.3.zip" = "b93fa9b9cb875ccea1aa81cb09fd6b02c9afda133de73bd119a73ff5d8db6d96"
  }
}
$modeloNome = "drama-3-backbone-8bit-experts-Q4_K_S.gguf"
$modeloTam = 24603394560
$modeloSha = "4ffc1028e0133497a551c5661a6b709639c4ac0da38b8d421ee51f52ab4b0574"
$modeloUrl = "https://huggingface.co/Jmica/Drama-3-GGUF/resolve/main/$modeloNome"

$motorDir = if ($env:DRAMA3_MOTOR) { $env:DRAMA3_MOTOR } else { Join-Path $PSScriptRoot "motor\audiocpp-$Versao" }
$modeloDir = Join-Path $AI "modelos\drama3"
$modeloArq = Join-Path $modeloDir $modeloNome
$problemas = New-Object System.Collections.Generic.List[string]

function Ok([string]$m) { Write-Host "  [ok] $m" }
function Falta([string]$m) { Write-Host "  [!!] $m" -ForegroundColor Yellow; $script:problemas.Add($m) }
function Sha([string]$arq) { (Get-FileHash $arq -Algorithm SHA256).Hash.ToLowerInvariant() }

function Baixar([string]$url, [string]$destino) {
  New-Item -ItemType Directory -Force (Split-Path -Parent $destino) | Out-Null
  Write-Host "  baixando $url"
  & curl.exe -L --fail --retry 5 -C - -o $destino $url
  if ($LASTEXITCODE -ne 0) { throw "o download falhou (curl, código $LASTEXITCODE): $url" }
}

# ---- motor -----------------------------------------------------------------------------------------------------------------
if (-not $SemMotor) {
  Write-Host "Motor audio.cpp $Versao em $motorDir"
  $exes = "audiocpp_cli.exe", "audiocpp_server.exe", "ggml-cuda.dll", "cudart64_13.dll"
  $faltam = @($exes | Where-Object { -not (Test-Path (Join-Path $motorDir $_)) })
  if ($faltam.Count -eq 0) { Ok "audiocpp_cli.exe, audiocpp_server.exe e as DLLs do CUDA estão lá" }
  elseif ($Verificar) { Falta "motor incompleto (faltam: $($faltam -join ', ')). Rode .\instalar.ps1 sem -Verificar." }
  else {
    $tmp = Join-Path $PSScriptRoot "motor\_downloads"
    $base = "https://github.com/0xShug0/audio.cpp/releases/download/v$Versao"
    foreach ($z in @("audio-v$Versao-bin-windows-x64-cuda13.3.zip", "audio-v$Versao-cudart-windows-x64-cuda13.3.zip")) {
      $zip = Join-Path $tmp $z
      $baixou = $false
      if ($Origem -ne "oficial" -and (Get-Command gh -ErrorAction SilentlyContinue)) {
        Write-Host "  tentando o release motor-v$Versao deste repositório"
        New-Item -ItemType Directory -Force $tmp | Out-Null
        & gh release download "motor-v$Versao" --repo alexssantos/voice-maker-drama3 --pattern $z --dir $tmp --clobber 2>$null
        $baixou = ($LASTEXITCODE -eq 0 -and (Test-Path $zip))
      }
      if (-not $baixou) {
        if ($Origem -eq "release") { throw "não consegui baixar $z do release do voice-maker-drama3 (gh instalado e logado? o release motor-v$Versao existe?)." }
        Baixar "$base/$z" $zip
      }
      $esperado = if ($motorHashes.ContainsKey($Versao)) { $motorHashes[$Versao][$z] } else { $null }
      if ($esperado) {
        if ((Sha $zip) -ne $esperado) { throw "SHA-256 de $z não confere (apague $zip e rode de novo)." }
        Ok "$z conferido"
      } else { Write-Host "  (versão $Versao sem hash fixado aqui: $z não foi conferido)" }
      Expand-Archive -Path $zip -DestinationPath $motorDir -Force
    }
    Ok "motor extraído em $motorDir (os zips ficam em $tmp; pode apagar)"
  }
  if (Test-Path (Join-Path $motorDir "LICENSE")) { Ok "LICENSE do audio.cpp (Apache 2.0) acompanha o motor" }
}

# ---- modelo ----------------------------------------------------------------------------------------------------------------
if (-not $SemModelo) {
  Write-Host "Modelo Drama 3 (GGUF Q4_K_S, ~23 GiB) em $modeloArq"
  $tem = Test-Path $modeloArq
  if ($tem -and (Get-Item $modeloArq).Length -eq $modeloTam) { Ok "arquivo presente, tamanho certo ($modeloTam bytes)" }
  elseif ($Verificar) { Falta $(if ($tem) { "o arquivo existe mas está incompleto ($((Get-Item $modeloArq).Length) de $modeloTam bytes)" } else { "modelo ausente" }) }
  else {
    Write-Host "  Fish Audio Community License: ao baixar você aceita os termos (https://huggingface.co/Jmica/Drama-3-GGUF)."
    Baixar $modeloUrl $modeloArq
    if ((Get-Item $modeloArq).Length -ne $modeloTam) { throw "tamanho do modelo não confere; rode de novo para retomar o download." }
    $tem = $true
  }
  if ($tem -and (-not $Verificar -or $ConferirSha) -and (Get-Item $modeloArq).Length -eq $modeloTam) {
    Write-Host "  conferindo o SHA-256 (cerca de 1 min)..."
    if ((Sha $modeloArq) -eq $modeloSha) { Ok "SHA-256 do modelo confere" } else { Falta "SHA-256 do modelo não confere: baixe de novo" }
  }
  foreach ($f in "LICENSE", "NOTICE") {
    if (-not (Test-Path (Join-Path $modeloDir $f)) -and -not $Verificar) {
      try { Baixar "https://huggingface.co/Jmica/Drama-3-GGUF/resolve/main/$f" (Join-Path $modeloDir $f) } catch { Write-Host "  (não consegui baixar $f; copie do repositório do modelo)" }
    }
  }
}

# ---- máquina ---------------------------------------------------------------------------------------------------------------
Write-Host "Máquina"
try {
  $gpu = (& nvidia-smi --query-gpu=name,memory.total --format=csv,noheader 2>$null | Select-Object -First 1)
  if ($gpu) {
    $mem = [int](($gpu -split ',')[1] -replace '[^0-9]', '')
    if ($mem -ge 8000) { Ok "GPU: $gpu" } else { Falta "GPU: $gpu (a config rápida pede ~7,5 GB de VRAM livres; abaixo de 8 GB só no modo -Economia, se couber)" }
  } else { Falta "nvidia-smi não respondeu: sem GPU NVIDIA o motor CUDA não roda" }
} catch { Falta "nvidia-smi não encontrado: instale o driver NVIDIA" }
$ram = [math]::Round((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB, 1)
if ($ram -ge 32) { Ok "RAM: $ram GB" } else { Falta "RAM: $ram GB (a config rápida pina ~17 GB e pede 19 GB livres; com 16 GB só o -Economia, bem mais lento)" }
if (Get-Command ffmpeg -ErrorAction SilentlyContinue) { Ok "ffmpeg no PATH (aplica a velocidade 1,10×)" } else { Falta "ffmpeg não está no PATH (a velocidade 1,10× usa atempo)" }
$pf = Get-CimInstance Win32_PageFileSetting -ErrorAction SilentlyContinue | Select-Object -First 1
if ($pf -and $pf.MaximumSize -gt 0 -and $pf.MaximumSize -lt 32000) { Falta "arquivo de paginação com máximo de $($pf.MaximumSize) MB: o motor chega a ~40 GB de memória virtual; use 32000 MB ou mais (ou 'gerenciado pelo sistema')" }

Write-Host ""
if ($problemas.Count -eq 0) { Write-Host "Tudo pronto." ; exit 0 }
Write-Host "$($problemas.Count) ponto(s) a resolver." -ForegroundColor Yellow
exit 1
