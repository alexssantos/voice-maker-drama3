# CLI da fila de voz: grava um bilhete na fila, sobe o anfitrião se não houver um vivo e espera o áudio ficar pronto.
# É o mesmo protocolo que o Estúdio usa (docs/protocolo-fila.md), então um pedido daqui e um do Estúdio dividem a mesma sessão de motor
# (o modelo carrega uma vez e atende todo mundo antes de descarregar).
#
#   .\pedir.ps1 -Texto fala.txt -Saida fala.wav -Ref minha-voz
#   .\pedir.ps1 -Texto a.txt -Saida a.wav -Ref minha-voz -Seed 11 -Temperatura 0.7 -TopP 1 -Idioma en
#   .\pedir.ps1 -Texto a.txt -Saida a.wav -SoEnfileirar      # grava o bilhete e sai (o anfitrião cancela se -DonoPid morrer)
#
# Código de saída: 0 áudio pronto, 1 erro na geração, 2 cancelado, 4 não subiu o anfitrião, 5 passou de -EsperaMaxMin.
# Ctrl+C pede o cancelamento do bilhete (arquivo <id>.cancelar).
param(
  [Parameter(Mandatory)] [string]$Texto,
  [Parameter(Mandatory)] [string]$Saida,
  [string]$Ref = "ref",
  [int]$Seed = 7,
  [double]$Velocidade = 1.10,
  [string]$Idioma = "pt",
  [double]$Temperatura = -1,
  [double]$TopP = -1,
  [int]$TopK = -1,
  [string]$ModoTrecho = "endline",
  [int]$TamanhoTrecho = 400,
  [int]$MaxTokens = 1536,
  # Agrupa linhas curtas em trechos de até N caracteres (0 = uma tomada por linha). Mais rápido (EP84: 30 para 20 min); o áudio muda.
  [int]$AgruparLinhas = 0,
  [int]$Contexto = 8192,
  [int]$CpuExperts = 0,
  [switch]$SemMarcacoes,
  # Manda a referência em áudio a cada pedido (caminho antigo) em vez dos códigos VQ guardados em cache. O áudio sai idêntico; só gasta ~40 s a mais por pedido.
  [switch]$SemCacheRef,
  # Pasta da fila (padrão: DRAMA3_FILA ou .estado\voz-fila neste módulo).
  [string]$Fila = "",
  # Quem aparece nos eventos e no log.
  [string]$Quem = "pedir.ps1",
  # Grava o bilhete e sai, sem esperar nem subir o anfitrião (teste e uso assíncrono).
  [switch]$SoEnfileirar,
  # Não sobe o anfitrião: só espera que outro (por exemplo o do Estúdio) atenda.
  [switch]$SemAnfitriao,
  # Processo que "é dono" do bilhete: o anfitrião cancela o bilhete se ele morrer (padrão: este script).
  [int]$DonoPid = 0,
  # 0 = espera sem limite.
  [int]$EsperaMaxMin = 0
)
$ErrorActionPreference = "Stop"
try { [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false) } catch { }
$utf8 = New-Object Text.UTF8Encoding($false)
if (-not $Fila) { $Fila = if ($env:DRAMA3_FILA) { $env:DRAMA3_FILA } else { Join-Path $PSScriptRoot ".estado\voz-fila" } }
if ($DonoPid -le 0) { $DonoPid = $PID }
New-Item -ItemType Directory -Force $Fila | Out-Null
if (-not (Test-Path $Texto)) { throw "o texto '$Texto' não existe." }
$texto = (Resolve-Path $Texto).Path
$saida = [IO.Path]::GetFullPath($(if ([IO.Path]::IsPathRooted($Saida)) { $Saida } else { Join-Path (Get-Location).Path $Saida }))
New-Item -ItemType Directory -Force (Split-Path -Parent $saida) | Out-Null

# Argumentos do drama3-tts.ps1; o anfitrião lê os mesmos nomes (ResolverJob em drama3-fila.ps1).
$ci = [cultureinfo]::InvariantCulture
$a = @("-Texto", $texto, "-Saida", $saida, "-Ref", $Ref, "-Seed", "$Seed", "-Velocidade", $Velocidade.ToString($ci), "-Idioma", $Idioma,
  "-ModoTrecho", $ModoTrecho, "-TamanhoTrecho", "$TamanhoTrecho", "-MaxTokens", "$MaxTokens", "-Contexto", "$Contexto", "-CpuExperts", "$CpuExperts")
if ($Temperatura -ge 0) { $a += @("-Temperatura", $Temperatura.ToString($ci)) }
if ($TopP -ge 0) { $a += @("-TopP", $TopP.ToString($ci)) }
if ($TopK -ge 0) { $a += @("-TopK", "$TopK") }
if ($AgruparLinhas -gt 0) { $a += @("-AgruparLinhas", "$AgruparLinhas") }
if ($SemMarcacoes) { $a += "-SemMarcacoes" }
if ($SemCacheRef) { $a += "-SemCacheRef" }

$id = "{0}-{1}" -f (Get-Date).ToString("yyyyMMdd-HHmmss"), ([guid]::NewGuid().ToString("N").Substring(0, 4))
$bilhete = [ordered]@{ id = $id; quem = $Quem; origem = "cli"; ep = $null; pid = $DonoPid; criado = (Get-Date).ToString("o"); saida = $saida; args = $a }
$arq = Join-Path $Fila "$id.json"
$tmp = "$arq.$PID.tmp"
[IO.File]::WriteAllText($tmp, ($bilhete | ConvertTo-Json -Depth 4 -Compress), $utf8)
Move-Item $tmp $arq -Force
# evento "fila" (o anfitrião escreve os outros)
$ev = [ordered]@{ t = (Get-Date).ToString("o"); chave = "${id}:fila"; id = $id; ev = "fila"; quem = $Quem; origem = "cli"; msg = "Entrou na fila de voz." }
[IO.File]::AppendAllText((Join-Path $Fila "eventos.jsonl"), ($ev | ConvertTo-Json -Compress) + "`n", $utf8)
Write-Host "[pedir] bilhete $id na fila ($Fila)"
if ($SoEnfileirar) { Write-Output $id; exit 0 }

function LerJson([string]$f) { try { if (Test-Path $f) { return (Get-Content $f -Raw -Encoding UTF8 | ConvertFrom-Json) } } catch { }; return $null }
function AnfitriaoVivo {
  $s = LerJson (Join-Path $Fila "servidor.json")
  if (-not $s) { return $false }
  try { $idade = ((Get-Date) - [datetime]$s.atualizado).TotalSeconds } catch { return $false }
  return ($idade -lt 30 -and [bool](Get-Process -Id ([int]$s.pid) -ErrorAction SilentlyContinue))
}
function SubirAnfitriao {
  $ps = if (Get-Command pwsh -ErrorAction SilentlyContinue) { "pwsh" } else { "powershell.exe" }
  Start-Process $ps -WindowStyle Hidden -ArgumentList @("-NoProfile", "-ExecutionPolicy", "Bypass", "-File", "`"$PSScriptRoot\drama3-fila.ps1`"", "-Fila", "`"$Fila`"") | Out-Null
}
if (-not $SemAnfitriao -and -not (AnfitriaoVivo)) {
  Write-Host "[pedir] nenhum anfitrião vivo: subindo drama3-fila.ps1 (ele sai sozinho quando a fila esvazia)"
  SubirAnfitriao
}

$limite = if ($EsperaMaxMin -gt 0) { (Get-Date).AddMinutes($EsperaMaxMin) } else { [datetime]::MaxValue }
$logArq = Join-Path $Fila "$id.log"; $lidas = 0; $ultimoSobe = Get-Date
try {
  while ($true) {
    if (Test-Path $logArq) {
      $l = @(Get-Content $logArq -Encoding UTF8 -ErrorAction SilentlyContinue)
      if ($l.Count -gt $lidas) { $l[$lidas..($l.Count - 1)] | ForEach-Object { Write-Host $_ }; $lidas = $l.Count }
    }
    $e = LerJson (Join-Path $Fila "$id.estado")
    if ($e -and $e.estado -in @("ok", "erro", "cancelado")) {
      switch ($e.estado) {
        "ok" { Write-Host "[pedir] pronto: $saida"; exit 0 }
        "erro" { Write-Host "[pedir] ERRO: $($e.erro)" -ForegroundColor Red; exit 1 }
        default { Write-Host "[pedir] cancelado: $($e.erro)" -ForegroundColor Yellow; exit 2 }
      }
    }
    if ((Get-Date) -gt $limite) { Write-Host "[pedir] passou de $EsperaMaxMin min; o bilhete $id continua na fila."; exit 5 }
    # o anfitrião saiu antes de atender (por exemplo, a fila esvaziou na hora errada): sobe de novo
    if (-not $SemAnfitriao -and ((Get-Date) - $ultimoSobe).TotalSeconds -gt 45 -and -not (AnfitriaoVivo)) {
      Write-Host "[pedir] o anfitrião não está de pé; subindo de novo"; SubirAnfitriao; $ultimoSobe = Get-Date
    }
    Start-Sleep -Seconds 2
  }
} finally {
  # saída por Ctrl+C no meio do pedido: cancela o bilhete (se já terminou, o arquivo é inofensivo)
  $e = LerJson (Join-Path $Fila "$id.estado")
  if (-not ($e -and $e.estado -in @("ok", "erro", "cancelado"))) { try { [IO.File]::WriteAllText((Join-Path $Fila "$id.cancelar"), (Get-Date).ToString("o"), $utf8) } catch { } }
}
