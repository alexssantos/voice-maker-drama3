# Anfitrião da fila de voz do Drama 3 (audio.cpp em modo servidor, GGUF Q4): carrega o modelo UMA vez e gera todos os pedidos da fila
# antes de descarregar e liberar a GPU. Pedido do Alex (1/dez/2026): "se há N áudios em fila e o audio.cpp já está carregado, processar
# os demais itens antes de descarregar".
#
# Quem pede (Estúdio: etapa de voz de episódio e testes do Vozes Lab) grava um bilhete em apps\estudio\.voz-fila\<id>.json e sobe este
# script se não houver um anfitrião vivo. O anfitrião:
#  1. espera a RAM livre, pega a trava da GPU (o mesmo .gpu.lock do Estúdio: render e Whisper esperam a vez como sempre) e sobe o
#     audiocpp_server com a config rápida do drama3-tts.ps1 (experts na GPU, banco pinado, cache de 12 slots, codec na CPU, CUDA graphs);
#  2. gera os bilhetes em ordem de chegada, um por requisição ao servidor (mesma seed e mesmos parâmetros, mesma tomada do CLI);
#     bilhete que chegou com o modelo já carregado entra na mesma sessão. Só muda de motor quando o próximo bilhete pede outra
#     config de motor (-CpuExperts, -Contexto);
#  3. fila vazia por -GracaSeg segundos: para o servidor, solta a GPU e a janela de RAM e sai.
# O resultado de cada bilhete fica em <id>.estado, o log em <id>.log (quem pediu mostra no log da etapa) e os eventos (entrou na fila,
# começou, modelo carregado, concluiu, falhou) em eventos.jsonl, que o painel transforma em notificações.
#
# O drama3-tts.ps1 continua valendo para rodar uma amostra à mão e é o caminho de reserva do Estúdio (estudio.json: "vozFila": false).
param(
  # Pasta da fila (padrão: DRAMA3_FILA ou .estado\voz-fila neste módulo; o Estúdio passa apps\estudio\.voz-fila).
  [string]$Fila = "",
  # Caminho do audiocpp_server.exe (vazio = motor\audiocpp-0.9.6 dentro deste módulo; DRAMA3_MOTOR aponta para outra pasta de motor).
  [string]$Motor = "",
  [int]$Porta = 0,
  [int]$Threads = 8,
  # Slots de expert por camada na VRAM e o resto da config rápida (ver drama3-tts.ps1).
  [int]$CacheExperts = 12,
  [switch]$Economia,
  [string]$Codec = "cpu",
  [int]$LoteCodec = 16,
  [bool]$CudaGraphs = $true,
  [int]$PrefillCacheMb = 0,
  # RAM disponível mínima (-1 = 19 GB pinado, 8 GB no modo economia) e quanto espera por ela e pela VRAM antes de falhar o bilhete.
  [double]$RamMinGb = -1,
  [int]$VramMinMb = 5600,
  [int]$EsperaMin = 20,
  # Commit (RAM + arquivo de paginação) que o motor chega a usar. 0 desliga o pré-aquecimento.
  [double]$CommitGb = -1,
  [int]$Tentativas = 2,
  # Quanto espera por um pedido novo, com o modelo carregado, antes de descarregar.
  [int]$GracaSeg = 10,
  [switch]$SemPreflight
)
$ErrorActionPreference = "Stop"
$AI = if ($env:AI_TOOLS) { $env:AI_TOOLS } else { "D:\workspace\ai-tools" }
if (-not $Fila) { $Fila = if ($env:DRAMA3_FILA) { $env:DRAMA3_FILA } else { Join-Path $PSScriptRoot ".estado\voz-fila" } }
# Pasta das marcas compartilhadas (.ram.reserva, .gpu.lock, .gpu.dono): DRAMA3_ESTADO ou a pasta-mãe da fila (no Estúdio, apps\estudio).
$estudioDir = if ($env:DRAMA3_ESTADO) { $env:DRAMA3_ESTADO } else { Split-Path -Parent $Fila }
$motorDir = if ($env:DRAMA3_MOTOR) { $env:DRAMA3_MOTOR } else { Join-Path $PSScriptRoot "motor\audiocpp-0.9.6" }
$srvExe = if ($Motor) { $Motor } else { Join-Path $motorDir "audiocpp_server.exe" }
$modelo = Join-Path $AI "modelos\drama3\drama-3-backbone-8bit-experts-Q4_K_S.gguf"
# DRAMA3_REFERENCIAS / DRAMA3_PRONUNCIAS: pastas do chamador (ver drama3-tts.ps1). Sem elas, valem as deste módulo.
$refDir = if ($env:DRAMA3_REFERENCIAS) { $env:DRAMA3_REFERENCIAS } else { Join-Path $PSScriptRoot "referencias" }
if ($RamMinGb -lt 0) { $RamMinGb = if ($Economia) { 8 } else { 19 } }
if ($CommitGb -lt 0) { $CommitGb = if ($Economia) { 14 } else { 30 } }
$utf8 = New-Object Text.UTF8Encoding($false)
$ci = [cultureinfo]::InvariantCulture
New-Item -ItemType Directory -Force $Fila | Out-Null
$hostLog = Join-Path $Fila "host.log"
$eventosArq = Join-Path $Fila "eventos.jsonl"
$servidorArq = Join-Path $Fila "servidor.json"

# ---- pequenas ferramentas --------------------------------------------------------------------------------------------------
function Agora { (Get-Date).ToString("o") }
function EscreverArq([string]$arq, [string]$linha) {
  for ($i = 0; $i -lt 4; $i++) {
    try { [IO.File]::AppendAllText($arq, $linha + "`n", $utf8); return } catch [IO.IOException] { Start-Sleep -Milliseconds 80 }
  }
}
function LogHost([string]$m) { EscreverArq $hostLog ("{0} {1}" -f (Get-Date).ToString("HH:mm:ss"), $m) }
# Grava de forma atômica (arquivo temporário + troca): quem lê nunca vê o JSON pela metade.
function GravarJson([string]$arq, $obj) {
  $tmp = "$arq.$PID.tmp"
  [IO.File]::WriteAllText($tmp, ($obj | ConvertTo-Json -Depth 6 -Compress), $utf8)
  for ($i = 0; $i -lt 5; $i++) { try { Move-Item $tmp $arq -Force; return } catch { Start-Sleep -Milliseconds 80 } }
  Remove-Item $tmp -Force -ErrorAction SilentlyContinue
}
function LerJson([string]$arq) {
  try { if (Test-Path $arq) { return (Get-Content $arq -Raw -Encoding UTF8 | ConvertFrom-Json) } } catch { }
  return $null
}
function Tempo([double]$seg) {
  if ($seg -lt 0) { $seg = 0 }
  $t = [TimeSpan]::FromSeconds([math]::Round($seg))
  if ($t.TotalHours -ge 1) { "{0}h{1:00}min" -f [int][math]::Floor($t.TotalHours), $t.Minutes }
  elseif ($t.TotalMinutes -ge 1) { "{0}min{1:00}s" -f $t.Minutes, $t.Seconds }
  else { "{0}s" -f $t.Seconds }
}
function Barra([double]$f) {
  $f = [math]::Max(0.0, [math]::Min(1.0, [double]$f)); $c = [int][math]::Round($f * 20)
  "[" + ([string][char]0x2588 * $c) + ([string][char]0x2591 * (20 - $c)) + "] " + ("{0,3:N0}%" -f ($f * 100))
}
function Vivo([int]$p) { if ($p -le 0) { return $false }; return [bool](Get-Process -Id $p -ErrorAction SilentlyContinue) }

# ---- anfitrião único -------------------------------------------------------------------------------------------------------
# Só um anfitrião por vez: trava exclusiva em host.lock. Quem perde sai em silêncio (o outro atende a fila).
$hostTrava = $null
for ($i = 0; $i -lt 16 -and -not $hostTrava; $i++) {
  try { $hostTrava = New-Object IO.FileStream((Join-Path $Fila "host.lock"), [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None) }
  catch [IO.IOException] { Start-Sleep -Milliseconds 500 }
}
if (-not $hostTrava) { LogHost "já existe outro anfitrião da fila; saindo."; exit 0 }
$desdeHost = Agora

# ---- eventos e bilhetes ----------------------------------------------------------------------------------------------------
# Evento (uma linha JSON por fato): o Estúdio lê eventos.jsonl e o painel manda a notificação. chave = bilhete:evento (nunca repete).
function Evento([string]$ev, $t, [string]$msg = "", $extra = @{}) {
  $o = [ordered]@{ t = (Agora); chave = "$($t.id):$ev"; id = $t.id; ev = $ev; quem = $t.quem; origem = $t.origem; ep = $t.ep; msg = $msg }
  foreach ($k in $extra.Keys) { $o[$k] = $extra[$k] }
  EscreverArq $eventosArq ($o | ConvertTo-Json -Compress -Depth 4)
}
function EstadoDe([string]$id) { LerJson (Join-Path $Fila "$id.estado") }
function Terminal($e) { return ($e -and $e.estado -in @("ok", "erro", "cancelado")) }
function Marcar($t, [string]$estado, [string]$erro = "", $extra = @{}) {
  $ant = EstadoDe $t.id
  $o = [ordered]@{ estado = $estado; inicio = $(if ($ant) { $ant.inicio } else { $null }); fim = $null; erro = $null; tentativas = $(if ($ant) { $ant.tentativas } else { 0 }) }
  if ($estado -in @("ok", "erro", "cancelado")) { $o.fim = Agora }
  if ($erro) { $o.erro = $erro }
  foreach ($k in $extra.Keys) { $o[$k] = $extra[$k] }
  GravarJson (Join-Path $Fila "$($t.id).estado") $o
}
function LogT($t, [string]$m) { EscreverArq (Join-Path $Fila "$($t.id).log") "[drama3] $m" }

# Bilhetes ainda não terminados, do mais antigo para o mais novo. Dono morto ou pedido de cancelamento viram "cancelado".
function Pendentes {
  $r = @()
  foreach ($f in (Get-ChildItem $Fila -Filter "*.json" -File -ErrorAction SilentlyContinue)) {
    if ($f.Name -in @("servidor.json")) { continue }
    $t = LerJson $f.FullName
    if (-not $t -or -not $t.id -or -not $t.args) { continue }
    if (Terminal (EstadoDe $t.id)) { continue }
    if ((Test-Path (Join-Path $Fila "$($t.id).cancelar")) -or -not (Vivo ([int]$t.pid))) {
      Marcar $t "cancelado" "o pedido foi cancelado ou quem pediu parou"; Evento "cancelado" $t "Pedido cancelado."; continue
    }
    $r += $t
  }
  return @($r | Sort-Object { [datetime]$_.criado })
}

# "-Texto x -Saida y -SemMarcacoes" -> @{ texto = x; saida = y; semmarcacoes = $true }
function LerArgs($a) {
  $h = @{}; $a = @($a)
  for ($i = 0; $i -lt $a.Count; $i++) {
    $s = [string]$a[$i]
    if ($s -match '^-([A-Za-z]+)$') {
      $k = $Matches[1].ToLowerInvariant()
      if ($i + 1 -lt $a.Count -and ([string]$a[$i + 1]) -notmatch '^-[A-Za-z]+$') { $h[$k] = [string]$a[$i + 1]; $i++ } else { $h[$k] = $true }
    }
  }
  return $h
}
function Num($h, [string]$k, $padrao) {
  if ($h.ContainsKey($k)) { $v = 0.0; if ([double]::TryParse([string]$h[$k], [Globalization.NumberStyles]::Float, $ci, [ref]$v)) { return $v } }
  return $padrao
}
# Tudo que um pedido pode mudar. Texto/Saida/Ref obrigatórios; o resto cai no padrão do drama3-tts.ps1.
function ResolverJob($t) {
  $h = LerArgs $t.args
  $j = [ordered]@{
    texto = [string]$h["texto"]; saida = [string]$h["saida"]; ref = $(if ($h["ref"]) { [string]$h["ref"] } else { "ref" })
    seed = [int](Num $h "seed" 7); velocidade = [double](Num $h "velocidade" 1.10)
    temperatura = [double](Num $h "temperatura" -1); topp = [double](Num $h "topp" -1); topk = [int](Num $h "topk" -1)
    modotrecho = $(if ($h["modotrecho"] -in @("endline", "tag_aware", "word_budget")) { [string]$h["modotrecho"] } else { "endline" })
    tamanhotrecho = [int](Num $h "tamanhotrecho" 400); maxtokens = [int](Num $h "maxtokens" 1536)
    semmarcacoes = [bool]$h["semmarcacoes"]
    semcacheref = [bool]$h["semcacheref"]
    idioma = $(if ($h["idioma"]) { ([string]$h["idioma"]).ToLowerInvariant() } else { "pt" })
    cpuexperts = [int](Num $h "cpuexperts" 0); contexto = [int](Num $h "contexto" 8192)
    agruparlinhas = [int](Num $h "agruparlinhas" 0)
  }
  return $j
}
# O que o servidor carregado precisa ter em comum com o pedido para atendê-lo sem recarregar.
function ChaveMotor($j) { "cpu=$($j.cpuexperts);ctx=$($j.contexto);pin=$($script:pin);cache=$($script:cache);codec=$($script:codecAtual)" }

# ---- quem ocupa a memória --------------------------------------------------------------------------------------------------
$nomesApps = @{
  "chrome" = "Google Chrome"; "msedge" = "Microsoft Edge"; "msedgewebview2" = "Edge WebView (WhatsApp, Teams e outros apps)"
  "Code" = "VS Code"; "chrome-headless-shell" = "Chromium sem janela (preview do HyperFrames/Remotion)"; "firefox" = "Firefox"
  "ms-teams" = "Teams"; "Teams" = "Teams"; "Discord" = "Discord"; "Spotify" = "Spotify"; "WhatsApp.Root" = "WhatsApp"; "WhatsApp" = "WhatsApp"
  "Obsidian" = "Obsidian"; "slack" = "Slack"; "vmmemWSL" = "WSL (Linux)"; "Docker Desktop" = "Docker"; "TickTick" = "TickTick"
  "LM Studio" = "LM Studio"; "Photoshop" = "Photoshop"; "obs64" = "OBS"; "Notion" = "Notion"
}
$naoSugerir = '^(System|Idle|Registry|Memory Compression|Secure System|audiocpp_cli|audiocpp_server|svchost|csrss|wininit|winlogon|services|lsass|LsaIso|smss|dwm|fontdrvhost|MsMpEng|NisSrv|Estudio\.Server|estudio|powershell|pwsh|conhost|OpenConsole|WindowsTerminal|explorer|ffmpeg|ffprobe|python|bash|SearchHost|SearchIndexer|StartMenuExperienceHost|ShellExperienceHost|ShellHost|RuntimeBroker|sihost|taskhostw|ctfmon|audiodg|WmiPrvSE|spoolsv|dllhost|SecurityHealthService|SecurityHealthSystray|TextInputHost|vmmem|vmwp|vmcompute|claude|Taskmgr|nvcontainer|NVDisplay\.Container|MpDefenderCoreService)$'
function AppsPesados([int]$max = 6) {
  $agora = Get-Date
  $cmdNode = @{}
  try { Get-CimInstance Win32_Process -Filter "Name='node.exe'" | ForEach-Object { $cmdNode[[int]$_.ProcessId] = "$($_.CommandLine)" } } catch { }
  $grupos = @{}
  foreach ($p in (Get-Process -ErrorAction SilentlyContinue)) {
    if ($p.ProcessName -match $naoSugerir) { continue }
    $nome = $p.ProcessName
    if ($nome -eq "node") {
      $c = $cmdNode[[int]$p.Id]
      $nome = if ($c -match "remotion") { "Remotion Studio" } elseif ($c -match "hyperframes") { "preview do HyperFrames" } else { "Node (MCPs e ferramentas)" }
    } elseif ($nomesApps.ContainsKey($nome)) { $nome = $nomesApps[$nome] }
    if (-not $grupos.ContainsKey($nome)) { $grupos[$nome] = [pscustomobject]@{ Nome = $nome; Bytes = [double]0; N = 0; Desde = $agora } }
    $g = $grupos[$nome]; $g.Bytes += $p.WorkingSet64; $g.N++
    try { if ($p.StartTime -lt $g.Desde) { $g.Desde = $p.StartTime } } catch { }
  }
  @($grupos.Values | Where-Object { $_.Bytes -ge 0.25GB } | Sort-Object Bytes -Descending | Select-Object -First $max | ForEach-Object {
    $dias = ($agora - $_.Desde).TotalDays
    "{0} — {1:N1} GB{2}{3}" -f $_.Nome, ($_.Bytes / 1GB), $(if ($_.N -gt 1) { " ($($_.N) processos)" } else { "" }),
      $(if ($dias -ge 1) { " · aberto há $([int][math]::Floor($dias)) dia(s), talvez esquecido" } else { "" })
  })
}
function SugerirApps($t) {
  $l = @(try { AppsPesados } catch { @() })
  if ($l.Count -eq 0) { return }
  LogT $t "  Para liberar memória, feche (maiores primeiro):"
  foreach ($x in $l) { LogT $t "    · $x" }
}

# ---- memória livre ---------------------------------------------------------------------------------------------------------
function Medir {
  $o = Get-CimInstance Win32_OperatingSystem
  $ram = try { (Get-CimInstance Win32_PerfRawData_PerfOS_Memory).AvailableBytes / 1GB } catch { $o.FreePhysicalMemory / 1MB }
  $vram = $null
  try { $l = & nvidia-smi --query-gpu=memory.free --format=csv,noheader,nounits 2>$null | Select-Object -First 1; if ($l) { $vram = [int]([string]$l).Trim() } } catch { }
  [pscustomobject]@{ Ram = [math]::Round($ram, 1); Virtual = [math]::Round($o.FreeVirtualMemory / 1MB, 1); Vram = $vram }
}
function Resumo($m) { "RAM livre {0:N1} GB · memória virtual livre {1:N1} GB · VRAM livre {2}" -f $m.Ram, $m.Virtual, $(if ($null -ne $m.Vram) { "$($m.Vram) MiB" } else { "?" }) }
function Faltando($m, [switch]$SoRam) {
  $f = @()
  if ($m.Ram -lt $RamMinGb) { $f += "RAM livre {0:N1} GB, precisa de {1:N0} (faltam {2:N1} GB)" -f $m.Ram, $RamMinGb, ($RamMinGb - $m.Ram) }
  if (-not $SoRam -and $null -ne $m.Vram -and $m.Vram -lt $VramMinMb) { $f += "VRAM livre $($m.Vram) MiB, precisa de $VramMinMb (outro programa está usando a GPU)" }
  $f
}
# Espera a memória chegar aos mínimos, uma linha por minuto no log do bilhete. Devolve o que ainda falta (vazio = pode começar).
function EsperarMemoria($t, [switch]$SoRam) {
  $ini = Get-Date; $fim = $ini.AddMinutes($EsperaMin); $proximo = $ini; $primeira = $true
  while ($true) {
    $m = Medir; $script:ultimaMedida = $m
    $f = @(Faltando $m -SoRam:$SoRam)
    if ($f.Count -eq 0) {
      LogT $t ("✓ Memória ok para o Drama 3 · " + (Resumo $m) + $(if (-not $primeira) { " · esperou " + (Tempo ((Get-Date) - $ini).TotalSeconds) } else { "" }))
      return @()
    }
    $agora = Get-Date
    if ($agora -ge $fim) { return $f }
    if ($agora -ge $proximo) {
      $passou = ($agora - $ini).TotalSeconds
      LogT $t ("⏳ Esperando memória " + (Barra ($passou / ($EsperaMin * 60))) + " · " + (Tempo $passou) + " de $EsperaMin min · " + ($f -join '; '))
      if ($primeira) { SugerirApps $t }
      $primeira = $false
      $proximo = $agora.AddMinutes(1)
    }
    Bater "aguardando-memoria" $t
    Start-Sleep -Seconds 10
  }
}

if (-not ('Drama3Mem' -as [type])) {
  Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class Drama3Mem {
  [DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr VirtualAlloc(IntPtr a, UIntPtr size, uint type, uint prot);
  [DllImport("kernel32.dll", SetLastError = true)] static extern bool VirtualFree(IntPtr a, UIntPtr size, uint type);
  // Commit sem tocar nas páginas (não gasta RAM): 0 = o Windows garante o lastro; 1455 = RAM + arquivo de paginação não chegam.
  public static int TestarCommit(ulong bytes) {
    IntPtr p = VirtualAlloc(IntPtr.Zero, (UIntPtr)bytes, 0x3000, 4);
    if (p == IntPtr.Zero) return Marshal.GetLastWin32Error();
    VirtualFree(p, UIntPtr.Zero, 0x8000);
    return 0;
  }
}
"@
}
# Pede ao Windows $CommitGb de commit e solta: o arquivo de paginação cresce ANTES do motor e não no meio da geração. Devolve "" ou a causa.
function PreAquecerCommit($t) {
  if ($CommitGb -le 0) { return "" }
  $bytes = [uint64]($CommitGb * 1GB)
  $fim = (Get-Date).AddSeconds(180)
  $avisou = $false
  while ($true) {
    $e = [Drama3Mem]::TestarCommit($bytes)
    if ($e -eq 0) { LogT $t ("✓ Windows garantiu {0:N0} GB de memória virtual para o motor (RAM + arquivo de paginação)." -f $CommitGb); return "" }
    if ((Get-Date) -ge $fim) {
      return ("o Windows não garante {0:N0} GB de memória virtual (RAM + arquivo de paginação) para o motor, mesmo esperando 3 min o arquivo de paginação crescer (erro {1}). Feche programas pesados ou aumente o máximo do arquivo de paginação em C: (32 GB ou mais)." -f $CommitGb, $e)
    }
    if (-not $avisou) { LogT $t ("⏳ Windows recusou {0:N0} GB de memória virtual (erro {1}); dando até 3 min para o arquivo de paginação crescer…" -f $CommitGb, $e); $avisou = $true }
    Bater "aguardando-memoria" $t
    Start-Sleep -Seconds 5
  }
}

# ---- janela de RAM (.ram.reserva) e trava da GPU (.gpu.lock) -------------------------------------------------------------
# Mesmos arquivos do Estúdio (Escalonador.cs): render e thumbs esperam enquanto a voz local segura a memória; a GPU é uma etapa por vez.
$marcaArq = Join-Path $estudioDir ".ram.reserva"
$script:marcaMinha = $false
function MarcarJanela {
  try {
    if (Test-Path $marcaArq) {
      $d = Get-Content $marcaArq -Raw -Encoding UTF8 | ConvertFrom-Json
      if ($d.pid -and $d.pid -ne $PID -and (Get-Process -Id $d.pid -ErrorAction SilentlyContinue)) { return }
    }
    $j = [ordered]@{ quem = "fila de voz do Drama 3"; pid = $PID; gb = $CommitGb; desde = (Agora) } | ConvertTo-Json -Compress
    [IO.File]::WriteAllText($marcaArq, $j, $utf8); $script:marcaMinha = $true
  } catch { }
}
function LiberarMarca { if ($script:marcaMinha) { Remove-Item $marcaArq -Force -ErrorAction SilentlyContinue; $script:marcaMinha = $false } }

$script:gpu = $null
function DonoGpu([string]$quem) {
  try { [IO.File]::WriteAllText((Join-Path $estudioDir ".gpu.dono"), ([ordered]@{ quem = $quem; pid = $PID; desde = (Agora) } | ConvertTo-Json -Compress), $utf8) } catch { }
}
function QuemTemAGpu {
  try { $d = Get-Content (Join-Path $estudioDir ".gpu.dono") -Raw -Encoding UTF8 | ConvertFrom-Json; if ($d.pid -and (Get-Process -Id $d.pid -ErrorAction SilentlyContinue)) { return [string]$d.quem } } catch { }
  return "outra etapa"
}
# Uma tentativa de pegar a GPU. Sem espera: o laço de quem chama continua a tocar o coração e a olhar o cancelamento.
function TentarGpu([string]$quem) {
  try {
    $f = New-Object IO.FileStream((Join-Path $estudioDir ".gpu.lock"), [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
    $script:gpu = $f; DonoGpu $quem; return $true
  } catch [IO.IOException] { return $false }
}
function SoltarGpu {
  if ($script:gpu) {
    try { Remove-Item (Join-Path $estudioDir ".gpu.dono") -Force -ErrorAction SilentlyContinue } catch { }
    $script:gpu.Dispose(); $script:gpu = $null
  }
}

# ---- coração (o Estúdio e os pedidos leem servidor.json) -----------------------------------------------------------------
$script:fase = "iniciando"; $script:modeloCarregado = $false; $script:chaveSrv = ""; $script:srvPid = 0; $script:ultimoCoracao = [datetime]::MinValue
function Bater([string]$fase, $t = $null, [switch]$Forcar) {
  $script:fase = $fase
  if (-not $Forcar -and ((Get-Date) - $script:ultimoCoracao).TotalSeconds -lt 2) { return }
  $script:ultimoCoracao = Get-Date
  GravarJson $servidorArq ([ordered]@{ pid = $PID; desde = $desdeHost; fase = $fase; modelo = $script:modeloCarregado; chave = $script:chaveSrv; srvPid = $script:srvPid;
      porta = $script:porta; atual = $(if ($t) { $t.id } else { $null }); gpuDono = $(if ($fase -eq "aguardando-gpu") { (QuemTemAGpu) } else { $null }); atualizado = (Agora) })
}

# ---- servidor audio.cpp ----------------------------------------------------------------------------------------------------
$script:srv = $null; $script:porta = 0; $script:logProg = ""; $script:pin = -not $Economia; $script:cache = $CacheExperts; $script:codecAtual = $Codec
function PortaLivre {
  $l = New-Object Net.Sockets.TcpListener([Net.IPAddress]::Loopback, 0); $l.Start(); $p = $l.LocalEndpoint.Port; $l.Stop(); return $p
}
function MatarServidorVelho {
  # servidor que sobrou de um anfitrião que caiu: segura a VRAM e a RAM; só mata o processo que o coração anterior registrou
  $d = LerJson $servidorArq
  if ($d -and $d.srvPid -and [int]$d.srvPid -gt 0 -and [int]$d.pid -ne $PID) {
    $p = Get-Process -Id ([int]$d.srvPid) -ErrorAction SilentlyContinue
    if ($p -and $p.ProcessName -eq "audiocpp_server") { try { $p.Kill(); LogHost "servidor órfão $($p.Id) encerrado." } catch { } }
  }
}
function PararServidor {
  if ($script:srv) {
    try { if (-not $script:srv.HasExited) { $script:srv.Kill() } } catch { }
    try { $script:srv.WaitForExit(15000) | Out-Null } catch { }
    $script:srv.Dispose(); $script:srv = $null
  }
  $script:modeloCarregado = $false; $script:srvPid = 0; $script:chaveSrv = ""
}
# Lê o que o servidor acrescentou ao --log-file e atualiza o estado do progresso ($p).
function LerProgresso($p) {
  $arq = $script:logProg
  if (-not $arq -or -not (Test-Path $arq)) { return }
  try {
    $fs = [IO.File]::Open($arq, 'Open', 'Read', 'ReadWrite')
    try {
      if ($fs.Length -gt $p.Pos) {
        [void]$fs.Seek($p.Pos, 'Begin'); $buf = New-Object byte[] ([int]($fs.Length - $p.Pos)); $lidos = $fs.Read($buf, 0, $buf.Length)
        $p.Pos += $lidos; $p.Resto += [Text.Encoding]::UTF8.GetString($buf, 0, $lidos)
      }
    } finally { $fs.Dispose() }
    $linhas = $p.Resto -split "`n"; $p.Resto = $linhas[$linhas.Count - 1]
    for ($i = 0; $i -lt $linhas.Count - 1; $i++) {
      $l = $linhas[$i]
      if ($l -match 'upload_progress ([0-9.eE+-]+)') { $p.Carga = [double]::Parse($matches[1], $ci) }
      elseif ($l -match 'drama3\.history\.generated_turns (\d+)') { $p.Fase = "gerando"; $p.TTrecho = Get-Date; if (-not $p.TGerar) { $p.TGerar = $p.TTrecho } }
      elseif ($l -match 'drama3\.generated_frames (\d+)') {
        $p.Feitos++; $p.Frames += [int]$matches[1]
        if ($p.TGerar) { $p.TFeitos = ((Get-Date) - $p.TGerar).TotalSeconds }
      }
    }
  } catch { }
}
function NovoProgresso([long]$pos = 0) { @{ Pos = $pos; Resto = ""; Carga = 0.0; Fase = "iniciando"; Feitos = 0; Frames = 0; TGerar = $null; TTrecho = $null; TFeitos = 0.0 } }

# Sobe o servidor com a config rápida e espera ele ficar saudável. Devolve "" ou o motivo da falha (com $script:falhaVram/$script:falhaHost).
function SubirServidor($t, $j) {
  PararServidor
  $script:falhaVram = $false; $script:falhaHost = $false
  if (-not (Test-Path $srvExe)) { return "o audiocpp_server.exe não existe em $srvExe." }
  if (-not (Test-Path $modelo)) { return "o modelo do Drama 3 não existe em $modelo." }
  $script:porta = if ($Porta -gt 0) { $Porta } else { PortaLivre }
  $so = [ordered]@{
    "moe_cpu_expert_layers" = "$($j.cpuexperts)"; "moe_disk_experts" = "true"; "moe_pin_experts" = $(if ($script:pin) { "true" } else { "false" })
    "moe_expert_cache_size" = "$($script:cache)"; "fish_drama3.codec_batch_frames" = "$LoteCodec"; "fish_drama3.context_length" = "$($j.contexto)"
    "fish_drama3.codec_backend" = $script:codecAtual
  }
  if ($PrefillCacheMb -ge 0) { $so["fish_drama3.backbone_prefill_cache_mb"] = "$PrefillCacheMb"; $so["fish_drama3.tower_prefill_cache_mb"] = "$PrefillCacheMb" }
  $cfg = [ordered]@{ host = "127.0.0.1"; port = $script:porta; backend = "cuda"; threads = $Threads; lazy_load = $false
    models = @([ordered]@{ id = "drama3"; family = "fish_drama3"; path = ($modelo -replace '\\', '/'); task = "tts"; mode = "streaming"; session_options = $so }) }
  $cfgArq = Join-Path $Fila "servidor-config.json"
  [IO.File]::WriteAllText($cfgArq, ($cfg | ConvertTo-Json -Depth 6), $utf8)
  $script:logProg = Join-Path $Fila "motor-progresso.log"
  $saidaMotor = Join-Path $Fila "motor-saida.log"
  Remove-Item $script:logProg, $saidaMotor -Force -ErrorAction SilentlyContinue
  if ($CudaGraphs) { Remove-Item Env:\GGML_CUDA_DISABLE_GRAPHS -ErrorAction SilentlyContinue } else { $env:GGML_CUDA_DISABLE_GRAPHS = "1" }
  $script:srv = Start-Process -FilePath $srvExe -ArgumentList @("--config", "`"$cfgArq`"", "--no-ui", "--log", "--log-file", "`"$($script:logProg)`"", "--load-progress", "1") `
    -RedirectStandardOutput $saidaMotor -RedirectStandardError (Join-Path $Fila "motor-erro.log") -PassThru -WindowStyle Hidden
  $script:srvPid = $script:srv.Id
  $script:chaveSrv = ChaveMotor $j
  $t0 = Get-Date; $ultimaLinha = $t0; $p = NovoProgresso
  while ($true) {
    Start-Sleep -Seconds 2
    LerProgresso $p
    Bater "carregando" $t
    if ($script:srv.HasExited) {
      $fim = (@(Get-Content $saidaMotor -Tail 40 -Encoding UTF8 -ErrorAction SilentlyContinue) + @(Get-Content (Join-Path $Fila "motor-erro.log") -Tail 20 -Encoding UTF8 -ErrorAction SilentlyContinue)) -join "`n"
      $script:falhaVram = $fim -match 'cudaMalloc failed|out of memory|CUDA error'
      $script:falhaHost = $fim -match 'mem_buffer|bad_alloc|not enough memory|ggml_aligned_malloc|failed to allocate' -or $script:srv.ExitCode -eq -1073740791
      $causa = if ($script:falhaVram) { "faltou VRAM na placa de vídeo (cudaMalloc falhou) ao carregar o modelo" } elseif ($script:falhaHost) { "faltou memória do Windows (RAM ou memória virtual) ao carregar o modelo" } else { "o motor (audio.cpp) parou com código $($script:srv.ExitCode) ao carregar o modelo" }
      $ult = @($fim -split "`n" | Where-Object { $_ -and $_ -notmatch '^(family|task|mode|audio_out|artifacts?|custom_schema_output)=' } | Select-Object -Last 4)
      $script:srv.Dispose(); $script:srv = $null; $script:srvPid = 0
      return ($causa + $(if ($ult.Count) { ". Últimas linhas do motor: " + ($ult -join " | ") } else { "" }))
    }
    try { $null = Invoke-WebRequest "http://127.0.0.1:$($script:porta)/health" -UseBasicParsing -TimeoutSec 3; break } catch { }
    if (((Get-Date) - $ultimaLinha).TotalSeconds -ge 30) {
      LogT $t ("▶ Carregando o modelo " + (Barra $p.Carga) + " · " + (Tempo ((Get-Date) - $t0).TotalSeconds)); $ultimaLinha = Get-Date
    }
    if (((Get-Date) - $t0).TotalMinutes -gt 20) { PararServidor; return "o motor não terminou de carregar o modelo em 20 min." }
  }
  $script:modeloCarregado = $true
  return ""
}

# ---- cache da referência de voz ---------------------------------------------------------------------------------------------
# Preparar a referência (60 s de áudio -> códigos acústicos VQ) custa ~40 s e o motor repetia isso em TODA requisição, mesmo com o modelo
# carregado. Aqui a preparação roda uma vez (encode_reference_only), os códigos ficam em disco e as próximas requisições mandam os códigos
# prontos (multi_reference_cond com vq_codes) em vez do áudio. Mesma seed e mesmos parâmetros => o áudio sai idêntico byte a byte
# (conferido por MD5 contra o caminho com voice_ref + reference_text). A chave do arquivo inclui o áudio e o texto da referência, o modelo
# e a versão do motor: trocou qualquer um, prepara de novo. Devolve o texto JSON de multi_reference_cond, ou "" para usar o caminho antigo.
function RefCondicionada($t, $j, [string]$refWav, [string]$refTxt) {
  try {
    $md5 = [Security.Cryptography.MD5]::Create()
    # MD5 do áudio da referência pelo .NET e não pelo Get-FileHash: o powershell.exe que o Estúdio abre herda o PSModulePath do PowerShell 7 e
    # perde o Get-FileHash ("não é reconhecido"), o que desligava este cache em silêncio e repetia ~1 min de preparo em todo pedido (EP23 a EP85).
    $hashWav = [BitConverter]::ToString($md5.ComputeHash([IO.File]::ReadAllBytes($refWav))).Replace("-", "")
    $chave = "{0}|{1}|{2}|{3}|{4}" -f $hashWav, $refTxt, (Get-Item $modelo).Length, (Get-Item $modelo).LastWriteTimeUtc.Ticks, (Split-Path $motorDir -Leaf)
    $h = ($md5.ComputeHash($utf8.GetBytes($chave)) | ForEach-Object { $_.ToString("x2") }) -join ""
    $pasta = if ($env:DRAMA3_CACHE_REF) { $env:DRAMA3_CACHE_REF } else { Join-Path $refDir ".vq" }
    New-Item -ItemType Directory -Force $pasta | Out-Null
    $arq = Join-Path $pasta ("{0}-{1}.json" -f $j.ref, $h.Substring(0, 12))
    if (Test-Path $arq) { LogT $t "✓ Referência '$($j.ref)' já preparada (cache em disco): pulo ~40 s de preparação."; return [IO.File]::ReadAllText($arq, $utf8) }
    LogT $t "▶ Preparando a referência de voz '$($j.ref)' uma vez (fica em cache para os próximos pedidos)."
    $t0 = Get-Date
    $corpo = [ordered]@{ model = "drama3"; include_artifacts = $true; request = [ordered]@{ text = "x"; voice_ref = $refWav; reference_text = $refTxt; seed = $j.seed; options = [ordered]@{ encode_reference_only = "true" } } }
    $bytes = $utf8.GetBytes(($corpo | ConvertTo-Json -Depth 6 -Compress))
    Bater "gerando" $t
    $resp = Invoke-WebRequest -Uri "http://127.0.0.1:$($script:porta)/v1/tasks/run" -Method Post -Body $bytes -ContentType "application/json; charset=utf-8" -UseBasicParsing -TimeoutSec 1800
    $art = ($resp.Content | ConvertFrom-Json).artifacts | Where-Object { $_.meta.schema -eq "drama3_reference_v1" } | Select-Object -First 1
    Bater "gerando" $t
    if (-not $art -or -not $art.payload) { throw "o motor não devolveu o artefato drama3_reference_v1" }
    $payload = $utf8.GetString([Convert]::FromBase64String([string]$art.payload))   # {"text":..., "vq_codes":[[...]]}
    if ($payload -notmatch '"vq_codes"') { throw "o artefato não traz vq_codes" }
    $cond = "[" + $payload + "]"
    [IO.File]::WriteAllText($arq + ".tmp", $cond, $utf8); Move-Item ($arq + ".tmp") $arq -Force
    LogT $t ("✓ Referência preparada em {0} e guardada em {1}." -f (Tempo ((Get-Date) - $t0).TotalSeconds), $arq)
    return $cond
  } catch {
    LogT $t "⚠ Cache da referência indisponível ($($_.Exception.Message)); sigo com a referência em áudio, como antes."
    return ""
  }
}

# ---- uma requisição ao servidor --------------------------------------------------------------------------------------------
# Devolve @{ ok; motivo; cancelado; vram; host; frames; trechos }.
function GerarRequisicao($t, $j, [string]$texto, [double[]]$pesos, [string]$bruta) {
  $r = @{ ok = $false; motivo = ""; cancelado = $false; vram = $false; host = $false; frames = 0; trechos = 0 }
  $refWav = Join-Path $refDir "$($j.ref).wav"; $refTxtArq = Join-Path $refDir "$($j.ref).txt"
  if (-not (Test-Path $refWav) -or -not (Test-Path $refTxtArq)) { $r.motivo = "a voz de referência '$($j.ref)' não existe em $refDir (precisa de .wav e .txt)."; return $r }
  $refTxt = (Get-Content $refTxtArq -Raw -Encoding UTF8).Trim()
  $cond = if ($j.semcacheref) { "" } else { RefCondicionada $t $j $refWav $refTxt }
  $op = [ordered]@{ text_chunk_mode = $j.modotrecho; text_chunk_size = "$($j.tamanhotrecho)"; max_tokens = "$($j.maxtokens)"; skip_empty_chunks = "true" }
  if ($cond) { $op["multi_reference_cond"] = $cond } else { $op["reference_text"] = $refTxt }
  if ($j.temperatura -ge 0) { $op["temperature"] = $j.temperatura.ToString($ci) }
  if ($j.topp -gt 0) { $op["top_p"] = $j.topp.ToString($ci) }
  if ($j.topk -gt 0) { $op["top_k"] = "$($j.topk)" }
  $corpo = [ordered]@{ model = "drama3"; input = $texto; seed = $j.seed; response_format = "wav"; options = $op }
  if (-not $cond) { $corpo["voice_ref"] = $refWav }
  $bytes = $utf8.GetBytes(($corpo | ConvertTo-Json -Depth 5 -Compress))
  $req = [Net.HttpWebRequest]::Create("http://127.0.0.1:$($script:porta)/v1/audio/speech")
  $req.Method = "POST"; $req.ContentType = "application/json; charset=utf-8"; $req.Timeout = 6 * 3600 * 1000; $req.ReadWriteTimeout = 6 * 3600 * 1000
  $req.KeepAlive = $false; $req.Proxy = $null; $req.ContentLength = $bytes.Length
  $p = NovoProgresso ($(if (Test-Path $script:logProg) { (Get-Item $script:logProg).Length } else { 0 }))
  $p.Fase = "gerando"
  $n = $pesos.Count; $total = 0.0; foreach ($x in $pesos) { $total += $x }
  $t0 = Get-Date; $ultimaLinha = $t0
  try {
    $s = $req.GetRequestStream(); $s.Write($bytes, 0, $bytes.Length); $s.Dispose()
    $tarefa = $req.GetResponseAsync()
    while (-not $tarefa.Wait(1000)) {
      LerProgresso $p
      Bater "gerando" $t
      if ((Test-Path (Join-Path $Fila "$($t.id).cancelar")) -or -not (Vivo ([int]$t.pid))) {
        $req.Abort(); $r.cancelado = $true; $r.motivo = "o pedido foi cancelado"; return $r
      }
      if ($script:srv.HasExited) { throw "o servidor do motor parou (código $($script:srv.ExitCode)) durante a geração" }
      if (((Get-Date) - $ultimaLinha).TotalSeconds -ge 60) {
        $ultimaLinha = Get-Date
        try {
          $m = Medir; $srvp = Get-Process -Id $script:srvPid -ErrorAction SilentlyContinue
          $mem = "motor {0:N1} GB · RAM livre {1:N1} GB · VRAM livre {2} MiB" -f $(if ($srvp) { $srvp.WorkingSet64 / 1GB } else { 0 }), $m.Ram, $m.Vram
          $script:ultimaMedidaMotor = "RAM livre {0:N1} GB · memória virtual livre {1:N1} GB · VRAM livre {2} MiB" -f $m.Ram, $m.Virtual, $m.Vram
          $exec = Tempo ((Get-Date) - $t0).TotalSeconds
          if (-not $p.TGerar) { LogT $t ("▶ Preparando a referência de voz · $exec de execução · $mem") }
          else {
            $feitos = [int]$p.Feitos
            $pesoFeito = 0.0; for ($i = 0; $i -lt [math]::Min($feitos, $n); $i++) { $pesoFeito += $pesos[$i] }
            $ritmo = if ($feitos -gt 0 -and $pesoFeito -gt 0) { $p.TFeitos / $pesoFeito } else { 1.0 }
            $parcial = 0.0
            if ($feitos -lt $n -and $p.TTrecho) { $parcial = [math]::Min(0.95, ((Get-Date) - $p.TTrecho).TotalSeconds / ($pesos[$feitos] * $ritmo)) * $pesos[$feitos] }
            $frac = ($pesoFeito + $parcial) / $total
            $faltam = ($total - $pesoFeito - $parcial) * $ritmo
            LogT $t ("▶ " + (Barra $frac) + " · trecho $([math]::Min($feitos + 1, $n)) de $n · $exec de execução · faltam ~$(Tempo $faltam) · áudio $(Tempo ($p.Frames / 21.53)) · $mem")
          }
        } catch { }
      }
    }
    $resp = $tarefa.Result   # lança se a requisição falhou
    try {
      $tmp = "$bruta.parcial"
      $fs = [IO.File]::Create($tmp)
      try { $resp.GetResponseStream().CopyTo($fs) } finally { $fs.Dispose(); $resp.Close() }
      if ((Get-Item $tmp).Length -lt 1000) { Remove-Item $tmp -Force; throw "o servidor devolveu um áudio vazio" }
      Move-Item $tmp $bruta -Force
    } catch { throw }
    LerProgresso $p
    $r.ok = $true; $r.frames = $p.Frames; $r.trechos = $p.Feitos
  } catch {
    $msg = "$($_.Exception.Message)"
    $ie = $_.Exception
    while ($ie.InnerException) { $ie = $ie.InnerException }
    if ($ie -is [Net.WebException] -and $ie.Response) {
      try { $sr = New-Object IO.StreamReader($ie.Response.GetResponseStream(), $utf8); $msg = "o servidor respondeu: " + $sr.ReadToEnd(); $sr.Dispose() } catch { }
    } elseif ($ie.Message) { $msg = $ie.Message }
    $fim = (@(Get-Content (Join-Path $Fila "motor-saida.log") -Tail 60 -Encoding UTF8 -ErrorAction SilentlyContinue) + @(Get-Content (Join-Path $Fila "motor-erro.log") -Tail 30 -Encoding UTF8 -ErrorAction SilentlyContinue)) -join "`n"
    $r.vram = ($fim + " " + $msg) -match 'cudaMalloc failed|out of memory|CUDA error'
    $r.host = ($fim + " " + $msg) -match 'mem_buffer|bad_alloc|not enough memory|ggml_aligned_malloc|failed to allocate' -or ($script:srv -and $script:srv.HasExited -and $script:srv.ExitCode -eq -1073740791)
    $onde = if (-not $p.TGerar) { "ainda preparando a referência de voz" } else { "no trecho $([math]::Min([int]$p.Feitos + 1, $n)) de $n" }
    $r.motivo = if ($r.vram) { "faltou VRAM na placa de vídeo (cudaMalloc falhou), $onde" } elseif ($r.host) { "faltou memória do Windows (RAM ou memória virtual) para o motor, $onde" } else { "o motor (audio.cpp) falhou $onde`: $msg" }
    $r.motivo += ", depois de $(Tempo ((Get-Date) - $t0).TotalSeconds)"
    $r.frames = $p.Frames; $r.trechos = $p.Feitos
  }
  return $r
}

# ---- um bilhete, do começo ao fim --------------------------------------------------------------------------------------------
# Peso (s) de cada trecho = parte fixa + geração. Medido em 29/dez/2026 no motor-progresso.log do EP84 e do EP85 (ref de 60 s, ~110 trechos):
# a geração custa ~0,085 s por caractere (~88 ms por quadro, 0,94 quadro por caractere), mas quase TODO trecho refaz o prefill da referência mais as
# 2 tomadas anteriores (~2,7 mil linhas de prompt): o motor só reaproveitou o prefill nos trechos 2 e 3; depois a janela de histórico desliza e o
# prefixo não casa mais. Esse prefill levou ~8,7 s por trecho no modo economia (~60% do tempo da voz); com o resto da parte fixa dá ~9,5 s no
# economia e ~6,5 s no pinado (estimado das vozes EP18 a EP22). Por isso o tempo cresce com o NÚMERO de trechos (linhas), não só com os caracteres.
# A fórmula antiga (2,5 s fixos) dava menos da metade do tempo real em 19 de 19 vozes do modo economia (docs/tempo-por-trecho.md).
function PesosDoTexto([string]$text) {
  $fixo = if ($script:pin) { 6.5 } else { 9.5 }
  [double[]]@($text -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ } | ForEach-Object {
    $len = $_.Length; $k = [math]::Max(1, [int][math]::Ceiling($len / 400))
    for ($i = 0; $i -lt $k; $i++) { $fixo + 0.085 * $len / $k }
  })
}
# Agrupa linhas curtas em trechos de até $max caracteres (uma tomada do motor por grupo). Cada trecho refaz o prefill da referência (~9 s no modo
# economia), então 118 linhas de ~54 caracteres viram 26 trechos e a voz cai de 30 para 20 min (medido no EP84, docs/tempo-por-trecho.md). Uma linha com
# marca de pausa ([long pause], [pause], [pausa]) sempre abre grupo novo, para a pausa continuar caindo no começo de uma tomada. $max <= 0 não mexe no texto.
# O áudio muda: cada grupo é uma tomada só. Chamar depois da pronúncia e antes de tirar as marcações.
function AgruparLinhasTexto([string]$text, [int]$max) {
  if ($max -le 0) { return $text }
  $grupos = New-Object System.Collections.Generic.List[string]
  $atual = ""
  foreach ($l in @($text -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ })) {
    $pausa = $l -match '\[[^\]]*\b(long pause|pause|pausa)\b[^\]]*\]'
    if ($atual -and ($pausa -or ($atual.Length + 1 + $l.Length) -gt $max)) { $grupos.Add($atual); $atual = "" }
    $atual = if ($atual) { "$atual $l" } else { $l }
  }
  if ($atual) { $grupos.Add($atual) }
  return ($grupos -join "`n")
}
function TextoDoJob($j) {
  $text = (Get-Content $j.texto -Raw -Encoding UTF8).Trim()
  # Pronúncia (pedido do Alex, 29/nov/2026): a voz lê a grafia fonética de pronuncias.json; o script.txt e a legenda seguem com a grafia normal.
  $pronArq = if ($env:DRAMA3_PRONUNCIAS) { $env:DRAMA3_PRONUNCIAS } else { Join-Path $PSScriptRoot "pronuncias.json" }
  if ((Test-Path $pronArq) -and $j.idioma -eq "pt") {
    $pron = Get-Content $pronArq -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($pp in ($pron.PSObject.Properties | Where-Object { $_.Name -notlike '_*' -and $_.Value } | Sort-Object { $_.Name.Length } -Descending)) {
      $fala = [string]$pp.Value
      $text = [regex]::Replace($text, '(?<!\w)' + [regex]::Escape($pp.Name) + '(?!\w)', { param($m) if ($m.Value.Substring(0, 1) -cmatch '\p{Lu}') { $fala.Substring(0, 1).ToUpper() + $fala.Substring(1) } else { $fala } }, 'IgnoreCase')
    }
  }
  $text = AgruparLinhasTexto $text ([int]$j.agruparlinhas)
  if ($j.semmarcacoes) { $text = (($text -replace '\[[^\]]*\]', ' ') -replace '<[^>]+>', '' -replace ' {2,}', ' ').Trim() }
  return $text
}

# Gera o bilhete (com as novas tentativas por falta de memória). Devolve $true se o áudio ficou em $j.saida.
function AtenderBilhete($t) {
  $inicio = Get-Date
  $j = ResolverJob $t
  Marcar $t "gerando" "" @{ inicio = (Agora) }
  Evento "inicio" $t "Começou a gerar."
  $falha = ""; $detalhes = @()
  try {
    if (-not $j.texto -or -not (Test-Path $j.texto)) { throw "o texto do pedido não existe ($($j.texto))." }
    if (-not $j.saida) { throw "o pedido não diz onde gravar o áudio (-Saida)." }
    # falha logo, sem carregar 23 GB, se a voz de referência não existe
    if (-not (Test-Path (Join-Path $refDir "$($j.ref).wav")) -or -not (Test-Path (Join-Path $refDir "$($j.ref).txt"))) { throw "a voz de referência '$($j.ref)' não existe em $refDir (precisa de .wav e .txt)." }
    $text = TextoDoJob $j
    $pesos = PesosDoTexto $text
    $caracteres = ($text -replace "\s+", " ").Length
    $estimativa = ($pesos | Measure-Object -Sum).Sum + 60   # + preparo da referência e 1º trecho (o 1º faz o prefill sem reaproveitar nada)
    $bruta = [IO.Path]::ChangeExtension($j.saida, $null).TrimEnd('.') + "-bruta.wav"
    Remove-Item $bruta -Force -ErrorAction SilentlyContinue
    LogT $t ("▶ Drama 3: {0} trechos ({1:N0} caracteres) · previsão ~{2} na RTX 5050 (sem contar a carga do modelo) · uma linha de progresso por minuto." -f $pesos.Count, $caracteres, (Tempo $estimativa))
    if ($j.cpuexperts -gt 0) { LogT $t ("⚠ {0} de 40 camadas de experts calculadas na CPU (parâmetro do perfil): a GPU fica quase parada e a voz sai bem mais lenta. Use 0 para calcular tudo na GPU." -f $j.cpuexperts) }
    $r = $null
    for ($n = 1; $n -le [math]::Max(1, $Tentativas); $n++) {
      if ($n -gt 1) { LogT $t "▶ Tentativa $n de $Tentativas (codec na $(if ($script:codecAtual -eq 'cpu') { 'CPU' } else { 'GPU' }))." }
      # servidor de pé com a config certa? senão (re)sobe
      if (-not $script:modeloCarregado -or $script:chaveSrv -ne (ChaveMotor $j) -or ($script:srv -and $script:srv.HasExited)) {
        if (-not $SemPreflight) {
          $falta = @(EsperarMemoria $t)
          if ($falta.Count -gt 0) { throw ("faltou memória para começar: " + ($falta -join '; ') + ". Esperei $EsperaMin min e não liberou.") }
        }
        $c = PreAquecerCommit $t
        if ($c) { throw $c }
        MarcarJanela
        $tc = Get-Date
        LogT $t ("✓ Experts calculados na GPU: banco de experts na RAM{0}, {1} slots por camada na VRAM, codec na {2}." -f $(if ($script:pin) { " (pinado)" } else { " (lido do arquivo, modo economia)" }), $script:cache, $(if ($script:codecAtual -eq 'cpu') { 'CPU' } else { 'GPU' }))
        $causa = SubirServidor $t $j
        if ($causa) {
          $r = @{ ok = $false; motivo = $causa; vram = $script:falhaVram; host = $script:falhaHost; cancelado = $false }
        } else {
          $seg = ((Get-Date) - $tc).TotalSeconds
          LogT $t ("✓ Modelo carregado em {0} (o próximo pedido da fila usa o mesmo modelo, sem recarregar)." -f (Tempo $seg))
          Evento "modelo" $t ("Modelo carregado em {0}." -f (Tempo $seg)) @{ seg = [math]::Round($seg, 1); naFila = (@(Pendentes).Count - 1) }
          $r = $null
        }
      } else { $r = $null; LogT $t "✓ Modelo já carregado: sem recarregar." }
      if (-not $r) {
        $r = GerarRequisicao $t $j $text $pesos $bruta
      }
      if ($r.ok) { break }
      if ($r.cancelado) { break }
      $falha = $r.motivo
      LogT $t "⚠ Tentativa $n de $Tentativas falhou: $($r.motivo)."
      if ($script:ultimaMedidaMotor) { LogT $t "  Na última medida: $($script:ultimaMedidaMotor)" }
      if ($r.vram) { LogT $t "  Precisava: ~5,5 GB de VRAM livres para o motor (nada mais pesado usando a GPU: Remotion, stills, outro modelo)." }
      elseif ($r.host) { LogT $t "  Precisava: ~18 GB de RAM e ~29 GB de memória virtual livres (ou modo economia: ~8 GB e ~12 GB)." }
      PararServidor   # o servidor que falhou não serve mais; a próxima tentativa sobe outro
      if (-not ($r.vram -or $r.host)) { break }   # erro que não é de memória não melhora repetindo
      if ($n -lt $Tentativas) {
        if ($r.vram -and $script:codecAtual -ne "cpu") { $script:codecAtual = "cpu"; LogT $t "  Próxima tentativa com o codec na CPU (devolve ~850 MiB de VRAM)." }
        elseif ($r.vram -and $script:cache -gt 8) { $script:cache = 8; LogT $t "  Próxima tentativa com 8 slots de expert por camada (devolve ~270 MiB de VRAM)." }
        if ($r.host -and $script:pin) { $script:pin = $false; LogT $t "  Próxima tentativa no modo economia (experts lidos do arquivo, sem pinar ~17 GB de RAM)." }
        if ($r.host) { SugerirApps $t }
      }
    }
    if ($r.cancelado) {
      PararServidor   # a geração cancelada ainda roda dentro do servidor: recomeça limpo no próximo pedido
      Marcar $t "cancelado" "o pedido foi cancelado"; Evento "cancelado" $t "Pedido cancelado."
      return $false
    }
    if (-not $r.ok) { throw $r.motivo }
    LogT $t ("✓ Áudio gerado: {0} trechos em {1} · áudio bruto {2}." -f $r.trechos, (Tempo ((Get-Date) - $inicio).TotalSeconds), (Tempo ($r.frames / 21.53)))
    $v = $j.velocidade.ToString($ci)
    if ($j.velocidade -eq 1.0) { Copy-Item $bruta $j.saida -Force }
    else {
      & ffmpeg -y -v error -i $bruta -filter:a "atempo=$v" $j.saida
      if ($LASTEXITCODE -ne 0) { throw "o ffmpeg não aplicou a velocidade $v× (código $LASTEXITCODE). O áudio bruto ficou em $bruta." }
      LogT $t "✓ Velocidade $v× aplicada · total $(Tempo ((Get-Date) - $inicio).TotalSeconds)."
    }
    $seg = [math]::Round(((Get-Date) - $inicio).TotalSeconds, 1)
    Marcar $t "ok" "" @{ seg = $seg; audioSeg = [math]::Round($r.frames / 21.53, 1) }
    Evento "ok" $t ("Áudio pronto em {0}." -f (Tempo $seg)) @{ seg = $seg; audioSeg = [math]::Round($r.frames / 21.53, 1) }
    return $true
  } catch {
    $m = "$($_.Exception.Message)"
    LogT $t "✗ FALHOU: $m"
    LogT $t ("  Tempo total até a falha: " + (Tempo ((Get-Date) - $inicio).TotalSeconds) + ".")
    Marcar $t "erro" $m
    Evento "erro" $t $m @{ seg = [math]::Round(((Get-Date) - $inicio).TotalSeconds, 1) }
    return $false
  }
}

# ---- laço principal -------------------------------------------------------------------------------------------------------
function Limpeza {
  # bilhetes terminados há mais de 1 dia (quem pediu sumiu sem apagar) e eventos velhos
  $velho = (Get-Date).AddDays(-1)
  foreach ($f in (Get-ChildItem $Fila -File -ErrorAction SilentlyContinue)) {
    if ($f.Name -in @("host.lock", "host.log", "eventos.jsonl") -or $f.Name -like "servidor*" -or $f.Name -like "motor-*" -or $f.LastWriteTime -gt $velho) { continue }
    Remove-Item $f.FullName -Force -ErrorAction SilentlyContinue
  }
  try {
    if ((Test-Path $eventosArq) -and (Get-Item $eventosArq).Length -gt 400KB) {
      $l = @(Get-Content $eventosArq -Tail 600 -Encoding UTF8); [IO.File]::WriteAllText($eventosArq, (($l -join "`n") + "`n"), $utf8)
    }
    if ((Test-Path $hostLog) -and (Get-Item $hostLog).Length -gt 200KB) { $l = @(Get-Content $hostLog -Tail 300 -Encoding UTF8); [IO.File]::WriteAllText($hostLog, (($l -join "`n") + "`n"), $utf8) }
  } catch { }
}

LogHost "anfitrião da fila de voz iniciado (pid $PID)."
Limpeza
MatarServidorVelho
Bater "iniciando" -Forcar
$ociosoDesde = Get-Date
$script:ultimaMedida = $null; $script:ultimaMedidaMotor = ""
try {
  while ($true) {
    $pend = @(Pendentes)
    if ($pend.Count -eq 0) {
      $espera = ((Get-Date) - $ociosoDesde).TotalSeconds
      if ($script:gpu -and $script:modeloCarregado -and $espera -lt $GracaSeg) { Bater "ocioso"; Start-Sleep -Milliseconds 700; continue }
      if ($script:gpu) {
        LogHost "fila vazia: descarregando o modelo e liberando a GPU."
        PararServidor; LiberarMarca; SoltarGpu
        Bater "ocioso" -Forcar; $ociosoDesde = Get-Date
        continue
      }
      if ($espera -lt 4) { Bater "ocioso"; Start-Sleep -Milliseconds 700; continue }
      break   # nada na fila e a GPU está solta: o anfitrião sai (o próximo pedido sobe outro)
    }
    # próximo: o mais antigo que cabe no modelo carregado; se nenhum cabe, o mais antigo de todos (e troca a config do motor)
    $t = $null
    if ($script:modeloCarregado) { foreach ($c in $pend) { if ((ChaveMotor (ResolverJob $c)) -eq $script:chaveSrv) { $t = $c; break } } }
    if (-not $t) { $t = $pend[0] }
    $j = ResolverJob $t
    if ($script:gpu -and $script:modeloCarregado -and (ChaveMotor $j) -ne $script:chaveSrv) { LogT $t "▶ Este pedido usa outra config do motor: recarregando o modelo."; PararServidor }
    # memória e GPU, só quando o modelo ainda não está carregado
    if (-not $script:gpu) {
      if (-not $SemPreflight) {
        $falta = @(EsperarMemoria $t -SoRam)
        if ($falta.Count -gt 0) {
          $m = "faltou memória para começar: " + ($falta -join '; ') + ". Esperei $EsperaMin min e não liberou."
          LogT $t "✗ FALHOU: $m"; LogT $t ("  Tinha:     " + (Resumo $script:ultimaMedida)); LogT $t "  Precisava: RAM livre ≥ $([math]::Round($RamMinGb)) GB · VRAM livre ≥ $VramMinMb MiB"
          SugerirApps $t
          Marcar $t "erro" $m; Evento "erro" $t $m; continue
        }
      }
      $esperouGpu = $false; $ult = Get-Date
      while (-not (TentarGpu ("voz de {0}{1}" -f $(if ($t.quem) { $t.quem } else { "um pedido" }), $(if ($pend.Count -gt 1) { " (+$($pend.Count - 1) na fila)" } else { "" })))) {
        $dono = QuemTemAGpu
        if (-not $esperouGpu -or ((Get-Date) - $ult).TotalMinutes -ge 5) { LogT $t "A GPU está ocupada com $dono. A fila de voz espera a vez (isso é normal, não é erro)…"; $esperouGpu = $true; $ult = Get-Date }
        Bater "aguardando-gpu" $t
        Start-Sleep -Seconds 2
        if ((Test-Path (Join-Path $Fila "$($t.id).cancelar")) -or -not (Vivo ([int]$t.pid))) { break }
      }
      if (-not $script:gpu) { continue }   # o bilhete foi cancelado esperando: o laço o marca
      if ($esperouGpu) { LogT $t "A GPU ficou livre. Seguindo com a voz." }
    } else { DonoGpu ("voz de {0}{1}" -f $t.quem, $(if ($pend.Count -gt 1) { " (+$($pend.Count - 1) na fila)" } else { "" })) }
    Bater "gerando" $t -Forcar
    [void](AtenderBilhete $t)
    $ociosoDesde = Get-Date
    Limpeza
  }
} finally {
  PararServidor; LiberarMarca; SoltarGpu
  LogHost "anfitrião da fila de voz encerrado."
  try { Remove-Item $servidorArq -Force -ErrorAction SilentlyContinue } catch { }
  if ($hostTrava) { $hostTrava.Dispose() }
}
