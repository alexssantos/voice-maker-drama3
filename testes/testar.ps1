# Testes que não precisam de GPU: sintaxe dos scripts, bilhete da fila e conferência de instalação.
#   .\testes\testar.ps1
$ErrorActionPreference = "Stop"
$raiz = Split-Path -Parent $PSScriptRoot
$falhas = 0
function Confere([string]$nome, [bool]$ok, [string]$detalhe = "") {
  if ($ok) { Write-Host "  ok   $nome" } else { Write-Host "  FALHA $nome $detalhe" -ForegroundColor Red; $script:falhas++ }
}

Write-Host "Sintaxe"
foreach ($f in Get-ChildItem $raiz -Filter *.ps1 -Recurse | Where-Object { $_.FullName -notlike "*.estado*" }) {
  $erros = $null
  [void][System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$null, [ref]$erros)
  Confere $f.Name ($erros.Count -eq 0) ($erros | Select-Object -First 1 | Out-String)
  $bytes = [IO.File]::ReadAllBytes($f.FullName)
  Confere "$($f.Name) tem BOM UTF-8 (o Windows PowerShell 5.1 precisa)" ($bytes.Length -gt 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
}

Write-Host "Bilhete da fila (pedir.ps1 -SoEnfileirar)"
$fila = Join-Path ([IO.Path]::GetTempPath()) ("drama3-teste-" + [guid]::NewGuid().ToString("N"))
try {
  $txt = Join-Path $fila "fala.txt"; New-Item -ItemType Directory -Force $fila | Out-Null
  [IO.File]::WriteAllText($txt, "[calm] Olá, mundo.", (New-Object Text.UTF8Encoding($false)))
  $id = (& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $raiz "pedir.ps1") -Texto $txt -Saida (Join-Path $fila "saida\fala.wav") -Ref minha-voz -Seed 11 -Temperatura 0.7 -TopP 1 -Idioma en -Fila $fila -DonoPid $PID -SoEnfileirar | Select-Object -Last 1)
  Confere "devolveu o id do bilhete" ($id -match '^\d{8}-\d{6}-[0-9a-f]{4}$') $id
  $b = Get-Content (Join-Path $fila "$id.json") -Raw -Encoding UTF8 | ConvertFrom-Json
  Confere "campos do bilhete" ($b.id -eq $id -and $b.origem -eq "cli" -and $b.pid -eq $PID -and $b.saida -like "*saida\fala.wav" -and $b.criado)
  $h = @{}; $a = @($b.args)
  for ($i = 0; $i -lt $a.Count; $i++) { if ($a[$i] -match '^-([A-Za-z]+)$') { $h[$Matches[1].ToLower()] = $a[$i + 1]; $i++ } }
  Confere "args: ref, seed, idioma, temperatura, topp" ($h.ref -eq "minha-voz" -and $h.seed -eq "11" -and $h.idioma -eq "en" -and $h.temperatura -eq "0.7" -and $h.topp -eq "1")
  Confere "args: velocidade com ponto decimal" ($h.velocidade -eq "1.1")
  $ev = Get-Content (Join-Path $fila "eventos.jsonl") -Encoding UTF8 | ForEach-Object { $_ | ConvertFrom-Json } | Select-Object -First 1
  Confere "evento fila gravado" ($ev.ev -eq "fila" -and $ev.chave -eq "${id}:fila")
} finally { Remove-Item $fila -Recurse -Force -ErrorAction SilentlyContinue }

Write-Host "Instalação"
$AI = if ($env:AI_TOOLS) { $env:AI_TOOLS } else { "D:\workspace\ai-tools" }
& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $raiz "instalar.ps1") -Verificar -AiTools $AI | Out-Host
Write-Host "  (a conferência acima é informativa: depende da máquina)"

if ($falhas -gt 0) { Write-Host "$falhas falha(s)." -ForegroundColor Red; exit 1 }
Write-Host "Tudo certo."
