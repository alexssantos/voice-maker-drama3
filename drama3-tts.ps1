# Narração com Fish Audio Drama 3 (audio.cpp, GGUF Q4) clonando a voz de referência.
# Uso: .\drama3-tts.ps1 -Texto <txt> -Saida <wav> [-Ref ref|ref-full] [-Seed 7] [-Velocidade 1.10] [-Economia]
# Config rápida, ligada no Estúdio pelo Alex em 27/nov/2026 (estudo: D:\workspace\drama3-otimizacao\RELATORIO.md):
#  - audio.cpp 0.9.6 (<este módulo>\motor\audiocpp-0.9.6, instalado por instalar.ps1) no lugar da 0.9.4: cache da referência de voz e motor MoE novo.
#    A 0.9.4 foi removida (2/dez/2026). Os parâmetros da config antiga seguem como opções: -CpuExperts 36 -Codec same -Modo offline -CudaGraphs $false
#  - todos os experts calculados na GPU (MoE "staged"): cache de -CacheExperts slots por camada na VRAM; o banco inteiro fica
#    pinado na RAM e só os experts que faltam sobem pela PCIe. O prefill passa a ser em lote (antes era linha a linha).
#  - codec DAC na CPU em modo streaming (lotes de 16 quadros), em paralelo com a geração na GPU.
#  - CUDA graphs ligados.
#  - -Economia: banco de experts lido do GGUF mapeado em vez de pinado (commit ~12 GB em vez de ~29 GB; mais lento).
# Bench (3 linhas, 31 s de áudio): 250 s -> 54 s de geração. Padrão aprovado pelo Alex (12/nov/2026): contexto 8192 e velocidade 1.10.
# A geração bruta fica ao lado como <saida>-bruta.wav; a velocidade é aplicada com ffmpeg atempo (mantém o tom).
#
# Antes de gerar, confere RAM, memória virtual e VRAM livres (espera até -EsperaMin e, se não chegar, para com a causa
# escrita em vez de cair 9 min depois com "GGML_ASSERT" ou "cudaMalloc failed"). Se a geração cair por falta de memória,
# tenta de novo (-Tentativas) depois de esperar a memória voltar; a nova tentativa passa o codec para a CPU quando a
# falta foi de VRAM. Saída: código 0 ok, 3 sem memória livre antes de começar, 1 falha na geração.
#
# Log (pedido do Alex, 25/nov/2026): barra de progresso por trecho e uma linha por minuto com tempo de execução e quanto falta.
# O progresso vem do --log-file do motor: cada linha do texto é um trecho ("drama3.history.generated_turns" abre, "generated_frames"
# fecha). A saída crua do motor (CUDA, chaves=valor) fica num arquivo à parte e só entra no log quando é erro ou quando a geração falha.
# Toda falha diz o que tinha, o que precisava e quais programas abertos mais ocupam memória.
#
# Reserva de memória (só para o motor local; a ElevenLabs roda na nuvem e não passa por aqui):
#  1. pré-aquece o commit: pede ao Windows -CommitGb de memória virtual e solta em seguida. Se o arquivo de paginação precisa crescer,
#     o Windows faz isso na primeira recusa; assim ele cresce ANTES do motor e não no meio da geração (GGML_ASSERT mem_buffer).
#  2. marca a janela da voz em <DRAMA3_ESTADO>\.ram.reserva (no Estúdio, apps\estudio): render e thumbs esperam enquanto a marca está viva.
#  3. depois que o audiocpp_cli sobe, tenta travar o working set mínimo dele em -RamReservaGb (o Windows não tira essa RAM do motor
#     para outros programas).
param(
  [Parameter(Mandatory)] [string]$Texto,
  [Parameter(Mandatory)] [string]$Saida,
  [string]$Ref = "ref",
  [int]$Seed = 7,
  [int]$CpuExperts = 0,
  [int]$Contexto = 8192,
  [string]$Codec = "cpu",
  # Caminho do audiocpp_cli.exe (vazio = motor\audiocpp-0.9.6 dentro deste módulo; DRAMA3_MOTOR aponta para outra pasta de motor).
  [string]$Motor = "",
  # Slots de expert por camada na VRAM (12 = ~0,8 GiB). 16 e 24 deram o mesmo tempo com mais VRAM.
  [int]$CacheExperts = 12,
  # Não pina o banco de experts na RAM (para quando faltar RAM: commit ~12 GB em vez de ~29 GB).
  [switch]$Economia,
  [ValidateSet("streaming", "offline")] [string]$Modo = "streaming",
  [int]$LoteCodec = 16,
  [double]$Velocidade = 1.10,
  # CUDA graphs do ggml: desligados por padrão (GGML_CUDA_DISABLE_GRAPHS=1). Ligados enchem o log (uma linha por passo) e seguram VRAM.
  [bool]$CudaGraphs = $true,
  # Cache de grafos de prefill (MiB; o motor usa 256 por padrão). 0 devolve até 256 MiB de VRAM ao codec (o EP14 caiu por 185 MiB); -1 não passa a opção.
  [int]$PrefillCacheMb = 0,
  [int]$Tentativas = 2,
  # RAM disponível mínima (inclui o cache de standby, mesma medida do Estúdio). O motor aloca ~15,2 GiB de experts de uma vez e
  # fica em ~17 GB no pico (EP10 v5/v6). 22 barrava a voz sem necessidade (EP16, 25/nov: 19,6 GB livres, falhou com código 3).
  [double]$RamMinGb = -1,
  # Memória virtual livre mínima. 0 (padrão) desliga: FreeVirtualMemory não conta o crescimento do arquivo de paginação; quem checa isso é o pré-aquecimento do commit (-CommitGb).
  [double]$VirtualMinGb = 0,
  [int]$VramMinMb = 5600,
  [int]$EsperaMin = 10,
  [switch]$SemPreflight,
  # Commit (RAM + arquivo de paginação) que o motor chega a usar: ~28 GB no EP10. 0 desliga o pré-aquecimento.
  [double]$CommitGb = -1,
  # RAM física que o motor mantém sem ser tirada pelo Windows. 0 desliga.
  [double]$RamReservaGb = 0,
  [switch]$SemReserva,
  # Parâmetros de amostragem e de trecho do perfil (laboratório de vozes). Vazio/negativo = padrão do motor (temperatura 1,0,
  # top_p 0,9, top_k 4097) ou o que a etapa de voz sempre usou (por linha, 400 caracteres, 1536 quadros).
  [double]$Temperatura = -1,
  [double]$TopP = -1,
  [int]$TopK = -1,
  [string]$ModoTrecho = "endline",
  [int]$TamanhoTrecho = 400,
  [int]$MaxTokens = 1536,
  # Agrupa linhas curtas em trechos de até N caracteres (0 = uma tomada por linha, como sempre). Corta o tempo: cada trecho refaz o prefill da referência. O áudio muda.
  [int]$AgruparLinhas = 0,
  # Tira as marcações ([direção], <emphasis>…) antes de narrar.
  [switch]$SemMarcacoes,
  # Idioma do texto (clone de idioma, dez/2026). O Drama 3 detecta sozinho; aqui só decide se vale pronuncias.json (grafias fonéticas em português).
  [string]$Idioma = "pt"
)
$ErrorActionPreference = "Stop"
# Windows PowerShell 5.1 lê .ps1 sem BOM como ANSI e escreve a saída em OEM: o erro saía com "nÃ£o" no log do Estúdio, que lê UTF-8.
# Este arquivo tem BOM (UTF-8) e a saída vai em UTF-8 também.
try { [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false); $OutputEncoding = [Console]::OutputEncoding } catch { }
$AI = if ($env:AI_TOOLS) { $env:AI_TOOLS } else { "D:\workspace\ai-tools" }
$motorDir = if ($env:DRAMA3_MOTOR) { $env:DRAMA3_MOTOR } else { Join-Path $PSScriptRoot "motor\audiocpp-0.9.6" }
$cli = if ($Motor) { $Motor } else { Join-Path $motorDir "audiocpp_cli.exe" }
# Padrões que dependem do modo: pinado segura ~17 GB de RAM física; economia lê do arquivo mapeado.
if ($RamMinGb -lt 0) { $RamMinGb = if ($Economia) { 8 } else { 19 } }
if ($CommitGb -lt 0) { $CommitGb = if ($Economia) { 14 } else { 30 } }
$script:pin = -not $Economia
$script:cache = $CacheExperts
$model = Join-Path $AI "modelos\drama3\drama-3-backbone-8bit-experts-Q4_K_S.gguf"
# Pastas do chamador (README, "Integração"): DRAMA3_REFERENCIAS = referências de voz (<nome>.wav + <nome>.txt), DRAMA3_PRONUNCIAS = dicionário de
# pronúncia, DRAMA3_ESTADO = onde ficam .ram.reserva e .gpu.lock (o Estúdio aponta para apps\estudio). Sem elas, valem as pastas deste módulo.
$refDir = if ($env:DRAMA3_REFERENCIAS) { $env:DRAMA3_REFERENCIAS } else { Join-Path $PSScriptRoot "referencias" }
$estadoDir = if ($env:DRAMA3_ESTADO) { $env:DRAMA3_ESTADO } else { Join-Path $PSScriptRoot ".estado" }
$refWav = Join-Path $refDir "$Ref.wav"
$refTxt = (Get-Content (Join-Path $refDir "$Ref.txt") -Raw -Encoding UTF8).Trim()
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
$text = (Get-Content $Texto -Raw -Encoding UTF8).Trim()
# Pronúncia (pedido do Alex, 29/nov/2026): a voz lê a grafia fonética de pronuncias.json ("Aang" -> "Êing"); o script.txt, a legenda e o words.json seguem com a grafia normal.
$pronArq = if ($env:DRAMA3_PRONUNCIAS) { $env:DRAMA3_PRONUNCIAS } else { Join-Path $PSScriptRoot "pronuncias.json" }
if ((Test-Path $pronArq) -and $Idioma -eq "pt") {
  $pron = Get-Content $pronArq -Raw -Encoding UTF8 | ConvertFrom-Json
  foreach ($pp in ($pron.PSObject.Properties | Where-Object { $_.Name -notlike '_*' -and $_.Value } | Sort-Object { $_.Name.Length } -Descending)) {
    $fala = [string]$pp.Value
    $text = [regex]::Replace($text, '(?<!\w)' + [regex]::Escape($pp.Name) + '(?!\w)', { param($m) if ($m.Value.Substring(0, 1) -cmatch '\p{Lu}') { $fala.Substring(0, 1).ToUpper() + $fala.Substring(1) } else { $fala } }, 'IgnoreCase')
  }
}
$text = AgruparLinhasTexto $text $AgruparLinhas
if ($SemMarcacoes) { $text = (($text -replace '\[[^\]]*\]', ' ') -replace '<[^>]+>', '' -replace ' {2,}', ' ').Trim() }
if ($ModoTrecho -notin @("endline", "tag_aware", "word_budget")) { $ModoTrecho = "endline" }
$bruta = [IO.Path]::ChangeExtension($Saida, $null).TrimEnd('.') + "-bruta.wav"
$inicioScript = Get-Date

# ---- escrita do log ------------------------------------------------------------------------------------------------------
function Escrever([string]$msg) { [Console]::Out.WriteLine("[drama3] $msg") }
# 75 → "1min15s"; 4000 → "1h06min"
function Tempo([double]$seg) {
  if ($seg -lt 0) { $seg = 0 }
  $t = [TimeSpan]::FromSeconds([math]::Round($seg))
  if ($t.TotalHours -ge 1) { "{0}h{1:00}min" -f [int][math]::Floor($t.TotalHours), $t.Minutes }
  elseif ($t.TotalMinutes -ge 1) { "{0}min{1:00}s" -f $t.Minutes, $t.Seconds }
  else { "{0}s" -f $t.Seconds }
}
# 0.42 → "[████████░░░░░░░░░░░░]  42%"
function Barra([double]$f) {
  $f = [math]::Max(0.0, [math]::Min(1.0, [double]$f)); $c = [int][math]::Round($f * 20)
  "[" + ([string][char]0x2588 * $c) + ([string][char]0x2591 * (20 - $c)) + "] " + ("{0,3:N0}%" -f ($f * 100))
}

# ---- quem ocupa a memória ------------------------------------------------------------------------------------------------
# Nomes legíveis; o app do Claude fica de fora da sugestão (o Estúdio e o orquestrador rodam nele).
$nomesApps = @{
  "chrome" = "Google Chrome"; "msedge" = "Microsoft Edge"; "msedgewebview2" = "Edge WebView (WhatsApp, Teams e outros apps)"
  "Code" = "VS Code"; "chrome-headless-shell" = "Chromium sem janela (preview do HyperFrames/Remotion)"; "firefox" = "Firefox"
  "ms-teams" = "Teams"; "Teams" = "Teams"; "Discord" = "Discord"; "Spotify" = "Spotify"; "WhatsApp.Root" = "WhatsApp"; "WhatsApp" = "WhatsApp"
  "Obsidian" = "Obsidian"; "slack" = "Slack"; "vmmemWSL" = "WSL (Linux)"; "Docker Desktop" = "Docker"; "TickTick" = "TickTick"
  "LM Studio" = "LM Studio"; "Photoshop" = "Photoshop"; "obs64" = "OBS"; "Notion" = "Notion"
}
$naoSugerir = '^(System|Idle|Registry|Memory Compression|Secure System|audiocpp_cli|svchost|csrss|wininit|winlogon|services|lsass|LsaIso|smss|dwm|fontdrvhost|MsMpEng|NisSrv|Estudio\.Server|estudio|powershell|pwsh|conhost|OpenConsole|WindowsTerminal|explorer|ffmpeg|ffprobe|python|bash|SearchHost|SearchIndexer|StartMenuExperienceHost|ShellExperienceHost|ShellHost|RuntimeBroker|sihost|taskhostw|ctfmon|audiodg|WmiPrvSE|spoolsv|dllhost|SecurityHealthService|SecurityHealthSystray|TextInputHost|vmmem|vmwp|vmcompute|claude|Taskmgr|nvcontainer|NVDisplay\.Container|MpDefenderCoreService)$'

# Os programas abertos que mais ocupam RAM, já agrupados ("Google Chrome — 3,2 GB (14 processos)"). Marca o que está aberto há dias.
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
  $linhas = @($grupos.Values | Where-Object { $_.Bytes -ge 0.25GB } | Sort-Object Bytes -Descending | Select-Object -First $max | ForEach-Object {
    $dias = ($agora - $_.Desde).TotalDays
    "{0} — {1:N1} GB{2}{3}" -f $_.Nome, ($_.Bytes / 1GB), $(if ($_.N -gt 1) { " ($($_.N) processos)" } else { "" }),
      $(if ($dias -ge 1) { " · aberto há $([int][math]::Floor($dias)) dia(s), talvez esquecido" } else { "" })
  })
  # VM do Hyper-V: a RAM dela não aparece no working set, só o tamanho reservado
  $vm = Get-Process vmmem -ErrorAction SilentlyContinue | Where-Object { $_.VirtualMemorySize64 -ge 1GB } | Select-Object -First 1
  if ($vm) { $linhas += "VM do Hyper-V (vmmem: Cowork do app Claude, Docker ou Sandbox) — reserva até {0:N0} GB" -f ($vm.VirtualMemorySize64 / 1GB) }
  $linhas
}
function SugerirApps {
  $l = @(AppsPesados)
  if ($l.Count -eq 0) { return }
  Escrever "  Para liberar memória, feche (maiores primeiro):"
  foreach ($x in $l) { Escrever "    · $x" }
}

# Falha com a causa numa linha só (é a que o painel mostra) e, embaixo, o que tinha, o que precisava e o que fechar.
function Falhar([string]$msg, [int]$codigo = 1, [string[]]$detalhes = @(), [switch]$Apps) {
  Escrever "✗ FALHOU: $msg"
  foreach ($d in $detalhes) { if ($d) { Escrever "  $d" } }
  if ($Apps) { try { SugerirApps } catch { } }
  Escrever ("  Tempo total até a falha: " + (Tempo ((Get-Date) - $inicioScript).TotalSeconds) + ".")
  if (Get-Command LiberarMarca -ErrorAction SilentlyContinue) { LiberarMarca }
  exit $codigo
}

# ---- memória livre -------------------------------------------------------------------------------------------------------
# RAM disponível (livre + standby, GlobalMemoryStatusEx como o Estúdio; FreePhysicalMemory do WMI dava 1,5 a 2 GB a menos),
# memória virtual (commit) livre em GB e VRAM livre em MiB (null sem nvidia-smi).
function Medir {
  $o = Get-CimInstance Win32_OperatingSystem
  $ram = try { (Get-CimInstance Win32_PerfRawData_PerfOS_Memory).AvailableBytes / 1GB } catch { $o.FreePhysicalMemory / 1MB }
  $vram = $null
  try {
    $l = & nvidia-smi --query-gpu=memory.free --format=csv,noheader,nounits 2>$null | Select-Object -First 1
    if ($l) { $vram = [int]([string]$l).Trim() }
  } catch { }
  [pscustomobject]@{ Ram = [math]::Round($ram, 1); Virtual = [math]::Round($o.FreeVirtualMemory / 1MB, 1); Vram = $vram }
}
function Resumo($m) {
  "RAM livre {0:N1} GB · memória virtual livre {1:N1} GB · VRAM livre {2}" -f $m.Ram, $m.Virtual, $(if ($null -ne $m.Vram) { "$($m.Vram) MiB" } else { "?" })
}
$precisa = "RAM livre ≥ {0:N0} GB (o motor usa ~18 GB pinado ou ~8 GB no modo economia) · VRAM livre ≥ {1} MiB{2}" -f $RamMinGb, $VramMinMb, $(if ($VirtualMinGb -gt 0) { " · memória virtual livre ≥ $VirtualMinGb GB" } else { "" })
function Faltando($m) {
  $f = @()
  if ($m.Ram -lt $RamMinGb) { $f += "RAM livre {0:N1} GB, precisa de {1:N0} (faltam {2:N1} GB)" -f $m.Ram, $RamMinGb, ($RamMinGb - $m.Ram) }
  if ($VirtualMinGb -gt 0 -and $m.Virtual -lt $VirtualMinGb) { $f += "memória virtual livre {0:N1} GB, precisa de {1:N0}" -f $m.Virtual, $VirtualMinGb }
  if ($null -ne $m.Vram -and $m.Vram -lt $VramMinMb) { $f += "VRAM livre $($m.Vram) MiB, precisa de $VramMinMb (outro programa está usando a GPU)" }
  $f
}
# Espera a memória chegar aos mínimos, com uma linha por minuto. Devolve a lista do que ainda falta (vazia = pode começar).
$script:ultimaMedida = $null
function EsperarMemoria {
  $ini = Get-Date; $fim = $ini.AddMinutes($EsperaMin); $proximo = $ini; $primeira = $true
  while ($true) {
    $m = Medir; $script:ultimaMedida = $m
    $f = @(Faltando $m)
    if ($f.Count -eq 0) {
      Escrever ("✓ Memória ok para o Drama 3 · " + (Resumo $m) + $(if (-not $primeira) { " · esperou " + (Tempo ((Get-Date) - $ini).TotalSeconds) } else { "" }))
      return @()
    }
    $agora = Get-Date
    if ($agora -ge $fim) { return $f }
    if ($agora -ge $proximo) {
      $passou = ($agora - $ini).TotalSeconds
      Escrever ("⏳ Esperando memória " + (Barra ($passou / ($EsperaMin * 60))) + " · " + (Tempo $passou) + " de $EsperaMin min · " + ($f -join '; '))
      if ($primeira) { SugerirApps }
      $primeira = $false
      $proximo = $agora.AddMinutes(1)
    }
    Start-Sleep -Seconds 15
  }
}

# ---- trechos e estimativa ------------------------------------------------------------------------------------------------
# O motor quebra o texto por linha (text_chunk_mode=endline, até 400 caracteres por trecho; a 0.9.6 junta linhas curtas, então
# pode haver menos trechos que linhas e a barra de progresso termina antes do fim). Cada trecho custa ~0,085 s por caractere de geração mais
# uma parte fixa, quase toda o prefill da referência e das 2 tomadas anteriores, que se repete em quase todo trecho: ~9,5 s no modo economia e
# ~6,5 s no pinado (medido em 29/dez/2026 com a ref de 60 s; ver docs/tempo-por-trecho.md). A fórmula antiga usava 2,5 s e dava menos da metade.
$fixo = if ($script:pin) { 6.5 } else { 9.5 }
$pesos = [double[]]@($text -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ } | ForEach-Object {
  $len = $_.Length; $k = [math]::Max(1, [int][math]::Ceiling($len / 400))
  for ($i = 0; $i -lt $k; $i++) { $fixo + 0.085 * $len / $k }
})
$caracteres = ($text -replace "\s+", " ").Length
$estimativa = ($pesos | Measure-Object -Sum).Sum + 40   # + carregamento do modelo

if (-not $SemPreflight) {
  $falta = @(EsperarMemoria)
  if ($falta.Count -gt 0) {
    Falhar ("faltou memória para começar: " + ($falta -join '; ') + ". Esperei $EsperaMin min e não liberou.") 3 @(
      ("Tinha:     " + (Resumo $script:ultimaMedida)),
      ("Precisava: " + $precisa),
      "Depois de fechar programas, gere a voz de novo.") -Apps
  }
}
try {
  $d = (Get-Item (Split-Path -Parent ([IO.Path]::GetFullPath($Saida)))).PSDrive
  if ($d.Free -lt 1GB) { Escrever ("⚠ Pouco espaço em {0}: ({1:N1} GB livres); o áudio, o log e o mp3 precisam de algumas centenas de MB." -f $d.Name, ($d.Free / 1GB)) }
} catch { }

# ---- reserva de memória -------------------------------------------------------------------------------------------------
if (-not ('Drama3Mem' -as [type])) {
  Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class Drama3Mem {
  [DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr VirtualAlloc(IntPtr a, UIntPtr size, uint type, uint prot);
  [DllImport("kernel32.dll", SetLastError = true)] static extern bool VirtualFree(IntPtr a, UIntPtr size, uint type);
  [DllImport("kernel32.dll", SetLastError = true)] static extern bool SetProcessWorkingSetSizeEx(IntPtr h, UIntPtr min, UIntPtr max, uint flags);
  // Commit sem tocar nas páginas (não gasta RAM): 0 = o Windows garante o lastro; 1455 = RAM + arquivo de paginação não chegam.
  public static int TestarCommit(ulong bytes) {
    IntPtr p = VirtualAlloc(IntPtr.Zero, (UIntPtr)bytes, 0x3000, 4);
    if (p == IntPtr.Zero) return Marshal.GetLastWin32Error();
    VirtualFree(p, UIntPtr.Zero, 0x8000);
    return 0;
  }
  // Working set mínimo travado (HARDWS_MIN_ENABLE) e máximo livre (HARDWS_MAX_DISABLE).
  public static int TravarWorkingSet(IntPtr h, ulong min, ulong max) {
    return SetProcessWorkingSetSizeEx(h, (UIntPtr)min, (UIntPtr)max, 0x1 | 0x8) ? 0 : Marshal.GetLastWin32Error();
  }
}
"@
}

# Marca da janela da voz (mesmo arquivo que o Estúdio usa em RamReserva): se o Estúdio já marcou, não mexe.
$marcaArq = Join-Path $estadoDir ".ram.reserva"
$marcaMinha = $false
function MarcarJanela {
  if ($SemReserva) { return }
  try {
    if (Test-Path $marcaArq) {
      $d = Get-Content $marcaArq -Raw -Encoding UTF8 | ConvertFrom-Json
      if ($d.pid -and (Get-Process -Id $d.pid -ErrorAction SilentlyContinue)) { return }   # o Estúdio já segura a janela
    }
    $j = [ordered]@{ quem = "drama3-tts.ps1"; pid = $PID; gb = $CommitGb; desde = (Get-Date).ToString("o") } | ConvertTo-Json -Compress
    New-Item -ItemType Directory -Force (Split-Path -Parent $marcaArq) | Out-Null
    [IO.File]::WriteAllText($marcaArq, $j, (New-Object Text.UTF8Encoding($false)))
    $script:marcaMinha = $true
  } catch { }
}
function LiberarMarca {
  if ($script:marcaMinha) { Remove-Item $marcaArq -Force -ErrorAction SilentlyContinue; $script:marcaMinha = $false }
}

# Pede ao Windows $CommitGb de commit e solta. A primeira recusa faz o arquivo de paginação crescer; repete até dar certo ou acabar o tempo.
function PreAquecerCommit {
  if ($SemReserva -or $CommitGb -le 0) { return }
  $bytes = [uint64]($CommitGb * 1GB)
  $fim = (Get-Date).AddSeconds(180)
  $avisou = $false
  while ($true) {
    $e = [Drama3Mem]::TestarCommit($bytes)
    if ($e -eq 0) { Escrever ("✓ Windows garantiu {0:N0} GB de memória virtual para o motor (RAM + arquivo de paginação)." -f $CommitGb); return }
    if ((Get-Date) -ge $fim) {
      Falhar ("o Windows não garante {0:N0} GB de memória virtual (RAM + arquivo de paginação) para o motor, mesmo esperando 3 min o arquivo de paginação crescer (erro {1})." -f $CommitGb, $e) 3 @(
        ("Tinha:     " + (Resumo (Medir))),
        ("Precisava: {0:N0} GB de memória virtual livre para o motor (ele chega a ~28 GB de commit)." -f $CommitGb),
        "Feche programas pesados ou aumente o máximo do arquivo de paginação em C: (Sistema > Sobre > Configurações avançadas > Desempenho > Memória virtual; 32 GB ou mais) e gere de novo.") -Apps
    }
    if (-not $avisou) { Escrever ("⏳ Windows recusou {0:N0} GB de memória virtual (erro {1}); dando até 3 min para o arquivo de paginação crescer…" -f $CommitGb, $e); $avisou = $true }
    Start-Sleep -Seconds 5
  }
}

# ---- vigia da geração (outro runspace) -----------------------------------------------------------------------------------
# Trava o working set mínimo do audiocpp_cli, lê o --log-file do motor para saber em que trecho está e escreve uma linha por minuto.
# O estado (trecho, memória na última medida) fica em $estado, que o script principal usa para explicar uma falha.
$vigia = {
  param($t0, [uint64]$min, [uint64]$max, [string]$arqProg, [double[]]$pesos, $estado)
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
  $n = $pesos.Count; $total = 0.0; foreach ($x in $pesos) { $total += $x }
  $inicio = Get-Date; $visto = $false; $ultimo = Get-Date; $pos = [long]0; $resto = ""
  $tGerar = $null; $tTrecho = $null; $tFeitos = 0.0
  $estado.Fase = "iniciando"; $estado.Carga = 0.0; $estado.Feitos = 0; $estado.Frames = 0; $estado.N = $n
  while ($true) {
    Start-Sleep -Seconds 2
    # o que o motor acrescentou ao log de progresso desde a última leitura
    if ($arqProg -and (Test-Path $arqProg)) {
      try {
        $fs = [IO.File]::Open($arqProg, 'Open', 'Read', 'ReadWrite')
        try {
          if ($fs.Length -gt $pos) {
            [void]$fs.Seek($pos, 'Begin'); $buf = New-Object byte[] ([int]($fs.Length - $pos)); $lidos = $fs.Read($buf, 0, $buf.Length)
            $pos += $lidos; $resto += [Text.Encoding]::UTF8.GetString($buf, 0, $lidos)
          }
        } finally { $fs.Dispose() }
        $linhas = $resto -split "`n"; $resto = $linhas[$linhas.Count - 1]
        for ($i = 0; $i -lt $linhas.Count - 1; $i++) {
          $l = $linhas[$i]
          if ($l -match 'upload_progress ([0-9.eE+-]+)') { $estado.Fase = "carregando"; $estado.Carga = [double]::Parse($matches[1], [cultureinfo]::InvariantCulture) }
          elseif ($l -match 'runtime\.load\.phase loaded') { $estado.Fase = "gerando"; $estado.Carga = 1.0 }
          elseif ($l -match 'drama3\.history\.generated_turns (\d+)') {
            $estado.Fase = "gerando"; $estado.Atual = [int]$matches[1] + 1; $tTrecho = Get-Date
            if (-not $tGerar) { $tGerar = $tTrecho }
          }
          elseif ($l -match 'drama3\.generated_frames (\d+)') {
            $estado.Feitos = $estado.Feitos + 1; $estado.Frames = $estado.Frames + [int]$matches[1]
            if ($tGerar) { $tFeitos = ((Get-Date) - $tGerar).TotalSeconds }
          }
          elseif ($l -match 'session\.wall_ms') { $estado.Fase = "fim" }
        }
      } catch { }
    }
    $p = Get-Process audiocpp_cli -ErrorAction SilentlyContinue | Where-Object { $_.StartTime -ge $t0 } | Select-Object -First 1
    if (-not $p) { if ($visto -or ((Get-Date) - $inicio).TotalMinutes -gt 15) { break } else { continue } }
    if (-not $visto) {
      $visto = $true
      if ($min -gt 0) {
        $e = [Drama3Mem]::TravarWorkingSet($p.Handle, $min, $max)
        if ($e -ne 0) { [Console]::Out.WriteLine("[drama3] ⚠ Não consegui reservar RAM para o motor (erro $e); a geração segue sem a reserva.") }
      }
    }
    if (((Get-Date) - $ultimo).TotalSeconds -lt 60) { continue }
    $ultimo = Get-Date
    try {
      $o = Get-CimInstance Win32_OperatingSystem
      $ram = try { (Get-CimInstance Win32_PerfRawData_PerfOS_Memory).AvailableBytes / 1GB } catch { $o.FreePhysicalMemory / 1MB }
      $v = "$(& nvidia-smi --query-gpu=memory.free --format=csv,noheader,nounits 2>$null | Select-Object -First 1)".Trim()
      $p.Refresh()
      $mem = "motor {0:N1} GB · RAM livre {1:N1} GB · VRAM livre {2} MiB" -f ($p.WorkingSet64 / 1GB), $ram, $v
      $estado.Medida = "RAM livre {0:N1} GB · memória virtual livre {1:N1} GB · VRAM livre {2} MiB · motor com {3:N1} GB de RAM e {4:N1} GB de commit" -f $ram, ($o.FreeVirtualMemory / 1MB), $v, ($p.WorkingSet64 / 1GB), ($p.PrivateMemorySize64 / 1GB)
      $exec = Tempo ((Get-Date) - $t0).TotalSeconds
      if ($estado.Fase -in @("iniciando", "carregando") -or -not $tGerar) {
        [Console]::Out.WriteLine("[drama3] ▶ Carregando o modelo " + (Barra $estado.Carga) + " · $exec de execução · $mem")
      } else {
        $feitos = [int]$estado.Feitos
        $pesoFeito = 0.0; for ($i = 0; $i -lt [math]::Min($feitos, $n); $i++) { $pesoFeito += $pesos[$i] }
        $ritmo = if ($feitos -gt 0 -and $pesoFeito -gt 0) { $tFeitos / $pesoFeito } else { 1.0 }   # tempo real ÷ estimado
        $parcial = 0.0
        if ($feitos -lt $n -and $tTrecho) { $parcial = [math]::Min(0.95, ((Get-Date) - $tTrecho).TotalSeconds / ($pesos[$feitos] * $ritmo)) * $pesos[$feitos] }
        $frac = ($pesoFeito + $parcial) / $total
        $faltam = ($total - $pesoFeito - $parcial) * $ritmo
        $audio = Tempo ($estado.Frames / 21.53)   # o codec do Drama 3 gera ~21,5 quadros por segundo de áudio
        [Console]::Out.WriteLine("[drama3] ▶ " + (Barra $frac) + " · trecho $([math]::Min($feitos + 1, $n)) de $n · $exec de execução · faltam ~$(Tempo $faltam) · áudio $audio · $mem")
      }
    } catch { }
  }
}

# Roda o audiocpp_cli uma vez. A saída crua vai para $arq (para achar a causa se falhar); no log do Estúdio só entram os erros.
function Gerar([string]$codec, [string]$arq, [string]$arqProg) {
  $args2 = @(
    "--task", "tts", "--family", "fish_drama3", "--backend", "cuda", "--mode", $Modo,
    "--model", $model, "--text", $text, "--voice-ref", $refWav,
    "--request-option", "reference_text=$refTxt",
    "--request-option", "text_chunk_mode=$ModoTrecho",
    "--request-option", "text_chunk_size=$TamanhoTrecho",
    "--request-option", "max_tokens=$MaxTokens",
    "--request-option", "skip_empty_chunks=true",
    "--seed", "$Seed", "--threads", "8",
    "--session-option", "moe_cpu_expert_layers=$CpuExperts",
    "--session-option", "moe_disk_experts=true",
    "--session-option", "moe_pin_experts=$(if ($script:pin) { 'true' } else { 'false' })",
    "--session-option", "moe_expert_cache_size=$($script:cache)",
    "--session-option", "fish_drama3.codec_batch_frames=$LoteCodec",
    "--session-option", "fish_drama3.context_length=$Contexto",
    "--session-option", "fish_drama3.codec_backend=$codec",
    "--log-file", $arqProg, "--load-progress", "1",
    "--out", $bruta
  )
  $ci = [cultureinfo]::InvariantCulture
  if ($Temperatura -ge 0) { $args2 += @("--request-option", "temperature=$($Temperatura.ToString($ci))") }
  if ($TopP -gt 0) { $args2 += @("--request-option", "top_p=$($TopP.ToString($ci))") }
  if ($TopK -gt 0) { $args2 += @("--request-option", "top_k=$TopK") }
  if ($PrefillCacheMb -ge 0) {
    $args2 += @("--session-option", "fish_drama3.backbone_prefill_cache_mb=$PrefillCacheMb", "--session-option", "fish_drama3.tower_prefill_cache_mb=$PrefillCacheMb")
  }
  if ($CudaGraphs) { Remove-Item Env:\GGML_CUDA_DISABLE_GRAPHS -ErrorAction SilentlyContinue } else { $env:GGML_CUDA_DISABLE_GRAPHS = "1" }
  Remove-Item $arqProg -Force -ErrorAction SilentlyContinue
  $w = New-Object IO.StreamWriter($arq, $false, (New-Object Text.UTF8Encoding($false)))
  $w.AutoFlush = $true
  $script:estado = [hashtable]::Synchronized(@{ Fase = "iniciando"; Feitos = 0; N = $pesos.Count; Frames = 0 })
  $ps = [powershell]::Create()
  [void]$ps.AddScript($vigia.ToString()).AddArgument([datetime](Get-Date)).AddArgument([uint64]($(if ($SemReserva) { 0 } else { $RamReservaGb }) * 1GB)).AddArgument([uint64](40GB)).AddArgument($arqProg).AddArgument($pesos).AddArgument($script:estado)
  [void]$ps.BeginInvoke()
  # com 2>&1 o PowerShell 5.1 transforma cada linha do stderr em erro: com "Stop" isso derrubaria o script na primeira linha
  $ErrorActionPreference = "Continue"
  try {
    & $cli @args2 2>&1 | ForEach-Object {
      $l = $_.ToString(); $w.WriteLine($l)
      if ($l -match '(?i)error|fail|assert|abort|exception|out of memory|bad_alloc|cannot|unable') { Escrever "motor: $l" }
    }
    $code = $LASTEXITCODE
  } finally {
    $ErrorActionPreference = "Stop"; $w.Dispose()
    try { $ps.Stop() } catch { }; $ps.Dispose()
  }
  return $code
}

# ---- geração --------------------------------------------------------------------------------------------------------------
MarcarJanela
$codecAtual = $Codec
$tmp = Join-Path ([IO.Path]::GetTempPath()) ("drama3-" + [guid]::NewGuid().ToString("N") + ".log")
$prog = [IO.Path]::ChangeExtension($tmp, ".progresso.log")
$ok = $false
$motivo = ""
$detalhesFalha = @()
Escrever ("▶ Drama 3: {0} trechos ({1:N0} caracteres) · previsão ~{2} na RTX 5050 · uma linha de progresso por minuto." -f $pesos.Count, $caracteres, (Tempo $estimativa))
# Onde o motor calcula: o modelo (22,9 GiB) não cabe nos 8 GB da placa, então o banco de experts fica na RAM de qualquer jeito;
# com -CpuExperts 0 a conta é toda na GPU. Um perfil antigo do laboratório ainda pode trazer 36 (padrão da 0.9.4): avisa no log.
if ($CpuExperts -gt 0) { Escrever ("⚠ {0} de 40 camadas de experts calculadas na CPU (parâmetro do perfil): a GPU fica quase parada e a voz sai bem mais lenta. Use 0 para calcular tudo na GPU." -f $CpuExperts) }
else { Escrever ("✓ Experts calculados na GPU: banco de experts na RAM{0}, {1} slots por camada na VRAM, codec na {2}." -f $(if ($script:pin) { " (pinado)" } else { " (lido do arquivo, modo economia)" }), $script:cache, $(if ($Codec -eq 'cpu') { 'CPU' } else { 'GPU' })) }
for ($n = 1; $n -le [math]::Max(1, $Tentativas); $n++) {
  if (Test-Path $bruta) { Remove-Item $bruta -Force }
  if ($n -gt 1) { Escrever "▶ Tentativa $n de $Tentativas (codec na $(if ($codecAtual -eq 'cpu') { 'CPU' } else { 'GPU' }))." }
  PreAquecerCommit
  $tIni = Get-Date
  $code = Gerar $codecAtual $tmp $prog
  $durou = ((Get-Date) - $tIni).TotalSeconds
  if ($code -eq 0 -and (Test-Path $bruta)) {
    $ok = $true
    # contado no arquivo inteiro: o vigia sai quando o motor fecha e pode perder as últimas linhas
    $quadros = 0; $trechosFeitos = 0
    foreach ($m in (Select-String -Path $prog -Pattern 'drama3\.generated_frames (\d+)' -ErrorAction SilentlyContinue)) { $quadros += [int]$m.Matches[0].Groups[1].Value; $trechosFeitos++ }
    Escrever ("✓ Áudio gerado: {0} trechos em {1} · áudio bruto {2}." -f $trechosFeitos, (Tempo $durou), (Tempo ($quadros / 21.53)))
    break
  }

  # a causa fica no fim da saída do motor
  $fimMotor = @(Get-Content $tmp -Tail 60 -Encoding UTF8 -ErrorAction SilentlyContinue)
  $fim = $fimMotor -join "`n"
  $vram = $fim -match 'cudaMalloc failed|out of memory|CUDA error'
  $host_ = $fim -match 'mem_buffer|bad_alloc|not enough memory|ggml_aligned_malloc|failed to allocate' -or $code -eq -1073740791
  $onde = if ($script:estado.Fase -in @("iniciando", "carregando")) { "ainda carregando o modelo" } else { "no trecho $([math]::Min([int]$script:estado.Feitos + 1, $pesos.Count)) de $($pesos.Count)" }
  if ($vram) { $motivo = "faltou VRAM na placa de vídeo (cudaMalloc falhou), $onde, depois de $(Tempo $durou)" }
  elseif ($host_) { $motivo = "faltou memória do Windows (RAM ou memória virtual) para o motor, $onde, depois de $(Tempo $durou)" }
  elseif (-not (Test-Path $bruta) -and $code -eq 0) { $motivo = "o motor terminou sem gravar o áudio, $onde" }
  else { $motivo = "o motor (audio.cpp) parou com código $code, $onde, depois de $(Tempo $durou)" }
  $detalhesFalha = @(
    $(if ($script:estado.Medida) { "Na última medida: $($script:estado.Medida)" } else { "Agora: " + (Resumo (Medir)) }),
    $(if ($vram) { "Precisava: ~5,5 GB de VRAM livres para o motor (nada mais pesado usando a GPU: Remotion, stills, outro modelo)." }
      elseif ($host_) { "Precisava: ~18 GB de RAM e ~29 GB de memória virtual livres (ou -Economia: ~8 GB e ~12 GB)." }
      else { "Últimas linhas do motor:" })
  ) + @($fimMotor | Where-Object { $_ -and $_ -notmatch '^(family|task|mode|audio_out|artifacts?|custom_schema_output)=' } | Select-Object -Last 6 | ForEach-Object { "  $_" })
  Escrever "⚠ Tentativa $n de $Tentativas falhou: $motivo."
  foreach ($d in $detalhesFalha) { if ($d) { Escrever "  $d" } }
  if (-not ($vram -or $host_)) { break }   # erro que não é de memória não melhora repetindo
  if ($n -lt $Tentativas) {
    if ($vram -and $codecAtual -ne "cpu") { $codecAtual = "cpu"; Escrever "  Próxima tentativa com o codec na CPU (devolve ~850 MiB de VRAM)." }
    elseif ($vram -and $script:cache -gt 8) { $script:cache = 8; Escrever "  Próxima tentativa com 8 slots de expert por camada (devolve ~270 MiB de VRAM)." }
    if ($host_ -and $script:pin) { $script:pin = $false; Escrever "  Próxima tentativa no modo economia (experts lidos do arquivo, sem pinar ~17 GB de RAM)." }
    if ($host_) { try { SugerirApps } catch { } }
    if (-not $SemPreflight) {
      $falta = @(EsperarMemoria)
      if ($falta.Count -gt 0) { Escrever ("  Ainda falta memória (" + ($falta -join '; ') + "); tento assim mesmo.") }
    } else { Start-Sleep -Seconds 20 }
  }
}
Remove-Item $tmp, $prog -Force -ErrorAction SilentlyContinue
LiberarMarca
if (-not $ok) { Falhar "Drama 3 não gerou o áudio: $motivo." 1 $detalhesFalha -Apps:($vram -or $host_) }

$v = $Velocidade.ToString([cultureinfo]::InvariantCulture)
if ($Velocidade -eq 1.0) { Copy-Item $bruta $Saida -Force }
else {
  & ffmpeg -y -v error -i $bruta -filter:a "atempo=$v" $Saida
  if ($LASTEXITCODE -ne 0) { Falhar "o ffmpeg não aplicou a velocidade $v× (código $LASTEXITCODE)." 1 @("O áudio bruto ficou em $bruta.") }
  Escrever "✓ Velocidade $v× aplicada · total $(Tempo ((Get-Date) - $inicioScript).TotalSeconds)."
}
