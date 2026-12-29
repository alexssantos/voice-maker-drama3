# voice-maker-drama3

Módulo de **produção de áudio com o Fish Audio Drama 3**: roda o modelo localmente (GPU NVIDIA, Windows) pelo motor
[audio.cpp](https://github.com/0xShug0/audio.cpp), clonando uma voz de referência, e atende vários pedidos com o **modelo carregado uma vez só**.
Saiu do repositório do Estúdio (`claude-motion-videos`) para poder ser usado, versionado e testado sozinho; o Estúdio é o primeiro consumidor.

> Repositório **privado**. Aqui ficam os scripts, a documentação e os testes. **Não há pesos do modelo (23 GB)**, e o **motor** não está no git: os zips dele (cópia idêntica do release
> oficial) ficam anexados ao [release `motor-v0.9.6`](https://github.com/alexssantos/voice-maker-drama3/releases/tag/motor-v0.9.6) deste repositório. `instalar.ps1` baixa o motor para a pasta `motor\` deste repositório (ignorada pelo git) e o modelo para `AI_TOOLS`.

## O que tem aqui

| Arquivo | Para quê |
|---|---|
| `drama3-tts.ps1` | CLI de **um** áudio: confere memória, sobe o `audiocpp_cli`, gera, aplica a velocidade e solta tudo. Cada chamada carrega o modelo (~1 min). |
| `drama3-fila.ps1` | **Anfitrião da fila**: carrega o modelo uma vez (`audiocpp_server`), gera todos os bilhetes da fila e só então descarrega e solta a GPU. |
| `pedir.ps1` | Cliente de linha de comando da fila: grava um bilhete, sobe o anfitrião se preciso e espera o `.wav`. |
| `instalar.ps1` | Baixa e confere o motor e o modelo; `-Verificar` só confere (motor, modelo, GPU, RAM, ffmpeg, paginação). |
| `testes/testar.ps1` | Testes sem GPU: sintaxe, protocolo do bilhete e conferência da instalação. |
| `docs/protocolo-fila.md` | Formato dos arquivos da fila (para quem escreve um cliente em outra linguagem). |
| `docs/calibracao.md` | O que se mediu sobre referência, temperatura, seed e tags (critério de "mesma voz"). |
| `docs/benchmark-pinado-x-economia.md` | Benchmark de 3/dez/2026: modo pinado × economia com a ref de 60 s (tempos, RAM, VRAM, memória virtual, fila e cache de experts). Dados e gráficos em `docs/benchmark-2026-12-03/`. |
| `docs/tempo-por-trecho.md` | Medido em 29/dez/2026 nas vozes do EP84 e EP85: o prefill da referência se repete em quase todo trecho (~9 s, ~60% do tempo), então a voz custa ~9,5 s por trecho (linha) mais 0,085 s por caractere; por que a previsão estava pela metade e o que dá para mudar. |
| `referencias/` | Onde ficam as vozes de referência (`.wav` + `.txt`; os `.wav` não entram no git). |
| `THIRD_PARTY.md` | Licenças do motor, do modelo e da voz. |

## O que é o quê (motor, modelo e dependências)

São três camadas, e só a primeira é código deste repositório:

1. **Scripts deste repositório** (`drama3-tts.ps1`, `drama3-fila.ps1`, `pedir.ps1`, `instalar.ps1`): preparam o texto, conferem memória, chamam o motor, aplicam a velocidade e organizam a fila.
2. **O motor: [audio.cpp](https://github.com/0xShug0/audio.cpp)** (ShugoAI LLC, Apache 2.0). É um programa em C++ sobre o `ggml` que **executa** modelos de áudio (voz, transcrição, música) no próprio
   computador, sem Python, lendo modelos no formato GGUF. Aqui usamos três executáveis do pacote: `audiocpp_cli.exe` (uma geração por execução; carrega o modelo, gera e sai),
   `audiocpp_server.exe` (fica de pé com o modelo carregado e atende pedidos HTTP: é o que a fila usa) e `audiocpp_gguf.exe` (ferramenta de conversão, não usada pelos scripts). O motor não "sabe" falar:
   ele só roda o modelo que você aponta. Pasta `model_specs/` lista as opções de cada modelo (para o Drama 3: `fish_drama3.json`).
3. **O modelo: Fish Audio Drama 3** ([`fishaudio/drama-3`](https://huggingface.co/fishaudio/drama-3), © 39 AI, Inc.). É um modelo de **texto para fala com clonagem de voz**: recebe o texto (com
   [tags de direção](#texto-tags-de-direção-e-pausas)) e uma **gravação de referência com a transcrição** e gera a fala com o timbre dela, em vários idiomas (o idioma é detectado pelo texto; o sotaque vem da
   referência). Por dentro é um modelo de **mistura de especialistas (MoE)**: um "backbone" de linguagem e 40 camadas com muitos "experts", dos quais poucos são usados por passo; gera *tokens* acústicos
   (~21,5 quadros por segundo) que um codec (DAC) transforma em áudio. Por isso o arquivo é grande (23 GB) mas cada passo calcula só uma parte dele, e por isso o motor consegue deixar os experts na RAM
   e subir só os necessários para a GPU (é o "MoE staged" da config rápida). O arquivo usado é a **conversão GGUF da comunidade** [`Jmica/Drama-3-GGUF`](https://huggingface.co/Jmica/Drama-3-GGUF), versão V2
   (checkpoint de 29/out/2026), perfil `drama-3-backbone-8bit-experts-Q4_K_S.gguf`: experts em Q4_K (4 bits), resto do backbone em Q8_0, codec em FP16. Não é o modelo original da Fish nem foi retreinado:
   só quantizado e empacotado para o audio.cpp. Existem perfis menores (Q2_K, 15,9 GiB; Q3_K_S, 18,9 GiB) e maiores (F32 nos routers, 23 GiB; BF16 na cabeça, 23,9 GiB); **só o Q4_K_S foi medido e calibrado aqui**.

### Tudo que vem de fora, e como baixar

Nada abaixo está no git deste repositório. O motor vai para `motor\` aqui dentro; o modelo usa `AI_TOOLS` (padrão `D:\workspace\ai-tools`).

| Dependência | Para quê | Tamanho | De onde vem | Como instalar | Fica em |
|---|---|---|---|---|---|
| **audio.cpp 0.9.6, zip `bin` (`windows-x64-cuda13.3`)** | o motor: `audiocpp_cli`, `audiocpp_server`, `ggml-*.dll`, `model_specs`, `LICENSE` | 283 MB | [release oficial `v0.9.6`](https://github.com/0xShug0/audio.cpp/releases/tag/v0.9.6) e cópia idêntica no release `motor-v0.9.6` deste repo | `instalar.ps1` (confere SHA-256) | `motor\audiocpp-0.9.6\` (neste repositório) |
| **audio.cpp 0.9.6, zip `cudart` (`cuda13.3`)** | DLLs de runtime do CUDA (`cublas`, `cudart`, `cufft`) para não depender do CUDA Toolkit instalado | 575 MB | idem (as DLLs são da NVIDIA) | `instalar.ps1` | `motor\audiocpp-0.9.6\` |
| **Modelo Drama 3 GGUF Q4_K_S (V2)** | os pesos da voz | 24,6 GB (22,9 GiB) | [`Jmica/Drama-3-GGUF`](https://huggingface.co/Jmica/Drama-3-GGUF), com `LICENSE` e `NOTICE` (Fish Audio Community License) | `instalar.ps1` (retoma download; SHA-256 conferido) | `AI_TOOLS\modelos\drama3\` |
| **Driver NVIDIA** (CUDA 13) e uma GPU NVIDIA | roda o motor; o `nvidia-smi` mede VRAM livre | — | [nvidia.com/drivers](https://www.nvidia.com/drivers) | à mão | sistema |
| **ffmpeg** | aplica a velocidade 1,10× (`atempo`) | ~100 MB | [ffmpeg.org](https://ffmpeg.org/download.html) ou `winget install ffmpeg` | à mão; precisa estar no PATH | sistema |
| **PowerShell 5.1+** e **curl.exe** | rodam os scripts e os downloads | — | já vêm no Windows 10/11 | — | sistema |
| **gh (GitHub CLI)** *(opcional)* | baixar o motor do release deste repo; sem ele o `instalar.ps1` usa o download oficial | — | [cli.github.com](https://cli.github.com) | à mão | sistema |
| **Voz de referência** `<nome>.wav` + `<nome>.txt` | o timbre a clonar; **é seu e não vem com nada** | 10–60 s | gravação própria, com consentimento de quem fala | à mão, em `referencias\` (ou `DRAMA3_REFERENCIAS`) | `referencias\` |

O que **não** é dependência do módulo: Whisper, Python e o Estúdio. O Estúdio usa o Whisper (no `pausas.py` e na conferência de texto) em volta deste módulo, mas gerar áudio aqui só precisa da tabela acima.
Arquivos que o módulo cria sozinho: `.estado\` (fila, travas, logs) e `AI_TOOLS\_downloads\` (zips do motor; pode apagar depois de instalar).

## Requisitos

| | Mínimo que o script exige | Onde foi medido |
|---|---|---|
| GPU | NVIDIA com **~5,6 GB de VRAM livres** (pico de 6,9 GB na config rápida); recomendado 8 GB sem outros apps na GPU | RTX 5050 Laptop, 8 GB |
| RAM | **19 GB livres** (banco de experts pinado, ~17 GB); recomendado **22 GB ou mais livres**. Modo `-Economia`: 8 GB livres | 39,5 GB no total |
| Memória virtual | o motor chega a **~40 GB** no pico (RAM + arquivo de paginação): deixe o pagefile com máximo de 32 GB ou mais | `pagefile.sys` até 32 GB |
| Disco | 23 GB do modelo + ~0,3 GB do motor (mais ~0,85 GB de zips na instalação) | |
| Software | Windows 10/11 x64, driver NVIDIA com CUDA 13, PowerShell 5.1+ e `ffmpeg` no PATH | |

Falta de memória não vira erro no meio da geração: o script espera até `-EsperaMin` (10 min; a fila 20 min), mostra **quais programas abertos mais ocupam
memória** e, se não chegar, sai com código 3 e a causa. Se a geração cair por memória, tenta de novo uma vez (codec na CPU quando faltou VRAM).

## Instalação

```powershell
git clone https://github.com/alexssantos/voice-maker-drama3.git
cd voice-maker-drama3
.\instalar.ps1 -Verificar     # o que já existe e o que falta
.\instalar.ps1                # baixa motor (0.9.6, ~850 MB) e modelo (23 GB), conferindo SHA-256
.\instalar.ps1 -Origem oficial # motor direto do GitHub do audio.cpp (padrão "auto": release deste repo, senão o oficial)
```

O **motor** fica dentro deste repositório, em `motor\audiocpp-0.9.6\` (pasta ignorada pelo git; `DRAMA3_MOTOR` aponta para outra). O **modelo**, que é grande, vai para `D:\workspace\ai-tools`
(ou `$env:AI_TOOLS`, ou `-AiTools <pasta>`):

```
<este repositório>\motor\audiocpp-0.9.6\audiocpp_cli.exe, audiocpp_server.exe e as DLLs
<AI_TOOLS>\modelos\drama3\drama-3-backbone-8bit-experts-Q4_K_S.gguf
```

O motor é o build `windows-x64-cuda13.3` mais o zip `cudart` do [audio.cpp](https://github.com/0xShug0/audio.cpp/releases), pegos do release `motor-v0.9.6` deste repositório (precisa do `gh` logado) ou, se não der, do oficial; o SHA-256 é o mesmo. O modelo é o
GGUF Q4_K_S de [`Jmica/Drama-3-GGUF`](https://huggingface.co/Jmica/Drama-3-GGUF) (conversão do `fishaudio/drama-3`). O download do modelo implica aceitar a
**Fish Audio Community License** (ver [Licenças](#licenças-e-consentimento)).

## Referência de voz

Uma voz = dois arquivos em `referencias/` com o mesmo nome: `<nome>.wav` (10 a 60 s, limpo) e `<nome>.txt` (a transcrição exata). Escolha com `-Ref <nome>`.
Veja `referencias/README.md`. Quanto maior e mais limpa a referência, mais a tomada parece com a pessoa (10–12 s: cosseno de locutor 0,960–0,966; 29 s: 0,973; 60 s: 0,976),
mas a de 60 s só roda no modo `-Economia` e leva ~150–185 s por tomada. O sotaque também vem da referência: para outro idioma, grave a referência nele.

## Uso

### Um áudio (sem fila)

```powershell
.\drama3-tts.ps1 -Texto roteiro.txt -Saida narracao.wav -Ref minha-voz
.\drama3-tts.ps1 -Texto roteiro.txt -Saida narracao.wav -Ref minha-voz -Seed 11 -Temperatura 0.7 -TopP 1 -Idioma en
```

`-Texto` é um arquivo UTF-8; **uma linha = uma tomada** (modo `endline`). A saída bruta fica ao lado como `<saida>-bruta.wav` e `<saida>` é a bruta
com a velocidade aplicada. Códigos de saída: `0` ok, `3` sem memória livre antes de começar, `1` falha na geração.

| Parâmetro | Padrão | O que faz |
|---|---|---|
| `-Ref` | `ref` | nome da referência de voz |
| `-Seed` | `7` | semente; muda leitura e ritmo (~10%) |
| `-Velocidade` | `1.10` | aplicada depois, com `ffmpeg atempo` (mantém o tom) |
| `-Temperatura`, `-TopP`, `-TopK` | motor (1,0 / 0,9 / 4097) | amostragem; 0,6–0,8 e top_p 1,0 deram os melhores resultados (ver `docs/calibracao.md`) |
| `-ModoTrecho`, `-TamanhoTrecho`, `-MaxTokens` | `endline`, 400, 1536 | divisão do texto e limite de quadros por trecho (~21,5 quadros/s) |
| `-AgruparLinhas` | 0 (desligado) | junta linhas curtas em trechos de até N caracteres (uma tomada por grupo; uma marca de pausa sempre abre grupo novo). Cada trecho refaz o prefill da referência (~9 s no economia), então 350 cortou a voz do EP84 de 30 para 20 min. **O áudio muda** (ver `docs/tempo-por-trecho.md`) |
| `-Contexto` | `8192` | janela do modelo |
| `-SemMarcacoes` | desligado | tira `[direções]` e `<emphasis>` antes de narrar |
| `-Idioma` | `pt` | só decide se o dicionário de pronúncia vale (só em `pt`); o modelo detecta o idioma sozinho |
| `-Economia` | desligado | banco de experts lido do arquivo mapeado (commit ~12 GB em vez de ~29 GB), ~2× mais lento; necessário para referências de 60 s |
| `-CpuExperts`, `-CacheExperts`, `-Codec`, `-Modo`, `-LoteCodec`, `-CudaGraphs`, `-PrefillCacheMb` | config rápida | ajustes do motor (ver abaixo) |
| `-RamMinGb`, `-VramMinMb`, `-EsperaMin`, `-Tentativas`, `-SemPreflight` | 19 GB, 5600 MiB, 10, 2 | regras de memória |
| `-Motor` | `motor\audiocpp-0.9.6\audiocpp_cli.exe` | caminho do `audiocpp_cli.exe` (para trocar de versão) |

### Fila com o modelo sempre carregado

```powershell
.\pedir.ps1 -Texto a.txt -Saida a.wav -Ref minha-voz      # sobe o anfitrião se não houver um e espera o áudio
.\pedir.ps1 -Texto b.txt -Saida b.wav -Ref minha-voz      # em outro terminal, ao mesmo tempo: entra na mesma sessão
```

O anfitrião (`drama3-fila.ps1`) é um processo único (trava `host.lock`):

1. espera a RAM livre, pega a **trava da GPU** (`.gpu.lock`, compartilhada com outros trabalhos de GPU) e sobe o `audiocpp_server` com a mesma config rápida do `drama3-tts.ps1`;
2. gera os bilhetes **em ordem de chegada**, um por requisição ao servidor (mesma seed e mesmos parâmetros do CLI: o arquivo sai **idêntico**, hash igual);
   bilhete que chega com o modelo já carregado entra na mesma sessão; o motor só recarrega se o próximo pedir outra config de motor (`-CpuExperts`, `-Contexto`);
3. com a fila vazia por `-GracaSeg` (10 s), para o servidor, solta a GPU e a janela de RAM e sai.

**Cache da referência (3/dez/2026).** Preparar a referência (60 s de áudio viram códigos acústicos VQ) custa ~40 s e o motor repetia isso em toda requisição, mesmo com o modelo carregado.
O anfitrião agora prepara a referência **uma vez** (`encode_reference_only` da API de tarefas), guarda os códigos em `<referencias>\.vq\<voz>-<hash>.json` (`DRAMA3_CACHE_REF` muda a pasta) e as
próximas requisições mandam os códigos prontos (`multi_reference_cond` com `vq_codes`) em vez do áudio. O áudio sai **idêntico byte a byte** (MD5 igual ao caminho antigo, conferido em 5 pedidos,
com tags, várias linhas e seeds diferentes) e cada pedido gasta ~40 s a menos (62 s → 22 s para 2 frases). A chave inclui o áudio e o texto da referência, o modelo e a versão do motor: trocou
qualquer um, prepara de novo. Falhou o cache, segue com o áudio como antes. `-SemCacheRef` (em `pedir.ps1`) força o caminho antigo.

`pedir.ps1` devolve `0` pronto, `1` erro, `2` cancelado, `4` anfitrião não subiu, `5` passou de `-EsperaMaxMin`. Ctrl+C cancela o bilhete. Pedido com falta de memória,
referência ausente ou cancelamento no meio da geração termina **com a causa** e deixa a fila andar. O formato dos arquivos (bilhete, estado, eventos, batida do
anfitrião) está em [`docs/protocolo-fila.md`](docs/protocolo-fila.md): qualquer programa que grave um bilhete é cliente, é assim que o Estúdio usa.

## Performance (medida)

Hardware: notebook com RTX 5050 Laptop (8 GB de VRAM), 39,5 GB de RAM, Core Ultra 7 155H.

**Config rápida** (padrão do script; estudo de 27/nov/2026, 29 experimentos): audio.cpp 0.9.6, Q4 do GGUF, MoE *staged* (todos os experts calculados na GPU, **12 slots por
camada na VRAM**; o banco inteiro fica **pinado na RAM** e só os experts que faltam sobem pela PCIe), **codec DAC na CPU em streaming** (lotes de 16 quadros, em paralelo com a GPU),
CUDA graphs ligados, **contexto 8192**, **velocidade 1,10× por `ffmpeg atempo`**. Pico de VRAM 6,9 GB.

| Medida | Resultado |
|---|---|
| Episódio de 77 linhas | 25,5 → **10,4 min** de geração (config antiga → rápida) |
| Bench de 3 linhas (31 s de áudio) | 147–250 s → **54 s** |
| Carga do modelo | **51–56 s** (medida nos eventos de 2/dez/2026) |
| Fila, 3 pedidos curtos de uma vez | **1 carga (56 s)**; o 1º levou **1 min 17 s**, os outros **14 s e 12 s** (sem a fila: ~1 min 20 s cada) |
| Pedido curto com o modelo já carregado | **~10–14 s** |
| Referência de 60 s, ~10 s de áudio | ~57 s de geração depois da carga (1 min 48 s no total); modo `-Economia` |
| Pico de memória virtual | **~40 GB** (RAM + pagefile) |
| Ritmo da fala | 2,5 a 3,1 palavras/s a 1,10× (a seed muda ~10%): serve para estimar a duração |

**Pinado × economia com a ref de 60 s** (3/dez/2026, perfil calibrado A): o áudio é idêntico nos dois modos (MD5 igual); o pinado é ~25% mais rápido na geração (5 min de áudio: 920 s contra 1116 s) mas deixa a RAM livre perto de zero e a memória virtual a ~1 GB do limite; o economia deixa ~9 GB de RAM livre. Detalhes em [`docs/benchmark-pinado-x-economia.md`](docs/benchmark-pinado-x-economia.md).

A geração é a mesma pelo CLI e pelo servidor (hash idêntico). (Na rodada de 3/dez, a fila gerou o mesmo áudio do CLI em 10 s, 30 s e 1 min, mas não nos 5 min.) A config antiga (audio.cpp 0.9.4) deixou de ser instalada; seus parâmetros seguem como opções (`-CpuExperts 36 -Codec same -Modo offline -CudaGraphs $false`), mas a tomada muda com o motor.

## Texto: tags de direção e pausas

O Drama 3 lê **tags de direção entre colchetes no começo da linha** e as marcações `<emphasis>` e `<whisper>`/`<fast>`:

```
[matter of fact] Um: a abertura muda depois do primeiro episódio.
[curious] Quantos desses você <emphasis>nunca</emphasis> tinha visto?
[whispering, secretive] <whisper>Ninguém nesta sala sabe o que estava escrito.</whisper>
[apprehensive, hesitant] As luzes estavam acesas… [short pause] mas a casa estava em silêncio.
```

Direções usadas até aqui: `[calm]`, `[warm]`, `[soft]`, `[matter of fact]`, `[curious]`, `[playful]`, `[apprehensive]`, `[nervous]`, `[scared]`, `[urgent]`, `[intense, fast]`, `[excited]`,
`[whispering]`, `[breath]`. Regras que valeram na produção: `<emphasis>` sempre pareada, sem aspas, **uma tomada por linha**, nada de `…`/`—`/ponto e vírgula/abreviação com ponto
(a voz erra ou lê a pausa errada), números por extenso nas linhas de item. `-SemMarcacoes` tira tudo isso.

**`[long pause]` o modelo ignora** (maior silêncio medido: 0,37 s). Quem precisa de pausa de verdade completa o silêncio depois (o Estúdio mede com o Whisper onde cada linha marcada
começa e insere silêncio até 1 s, `pipeline/voz/pausas.py` no repositório dele). Tags ligadas deixam Ritmo e Altura um pouco piores nas medidas, mas não mudam a leitura (WER).

**Pronúncia:** `DRAMA3_PRONUNCIAS` aponta para um JSON `{"Termo": "grafia fonética"}` (só com `-Idioma pt`); a voz lê a grafia fonética e o roteiro fica intacto
(veja `pronuncias.exemplo.json`: "Aang" → "Êing").

## Integração (variáveis de ambiente)

Os scripts não conhecem o projeto que os chama; ele se anuncia por variáveis (sem elas valem as pastas deste repositório):

| Variável | Para quê | Padrão |
|---|---|---|
| `AI_TOOLS` | raiz de `modelos\drama3\` (os pesos) | `D:\workspace\ai-tools` |
| `DRAMA3_REFERENCIAS` | pasta das vozes de referência | `referencias\` |
| `DRAMA3_PRONUNCIAS` | dicionário de pronúncia | `pronuncias.json` (se existir) |
| `DRAMA3_ESTADO` | onde ficam `.ram.reserva`, `.gpu.lock` e `.gpu.dono` (compartilhados com outros trabalhos pesados do chamador) | `.estado\` (na fila: a pasta-mãe da fila) |
| `DRAMA3_FILA` | pasta da fila (ou `-Fila`) | `.estado\voz-fila` |
| `DRAMA3_MOTOR` | pasta do motor (`audiocpp_cli.exe`, `audiocpp_server.exe`) | `motor\audiocpp-0.9.6` |

**Estúdio (`claude-motion-videos`)**: este repositório entra como submódulo em `pipeline/voz/drama3` (caminho configurável em `estudio.json`, chave `drama3Modulo`); o servidor
do Estúdio define as variáveis acima apontando para as referências, as pronúncias e a pasta `apps/estudio` dele, e vigia a fila de 3 em 3 s para subir o anfitrião. O cliente C# do
protocolo (`FilaVoz.cs`) fica no Estúdio.

## Licenças e consentimento

Resumo (detalhes em [`THIRD_PARTY.md`](THIRD_PARTY.md)):

- **audio.cpp**: Apache 2.0 (ShugoAI LLC). Permite redistribuir: os zips oficiais, sem alteração, estão anexados ao release `motor-v0.9.6` (não ao git); o `instalar.ps1` confere o SHA-256.
  Quem redistribuir o binário precisa manter o `LICENSE` e o aviso de copyright; as DLLs do CUDA têm a licença da NVIDIA.
- **Modelo Drama 3 (Fish Audio)**: **Fish Audio Community License 1.0**. Uso de pesquisa e não comercial livre; **uso comercial só com receita anual abaixo de US$ 500 mil**
  (acima disso, licença própria com a Fish: business@fish.audio); **serviço hospedado** (API/site onde terceiros mandam texto/voz) exige licença à parte. Entregar só o áudio gerado
  (narração, dublagem, estúdio, freelancer) não é serviço hospedado. Os pesos não são redistribuídos aqui; o `NOTICE` do modelo ("Built with Fish Audio") acompanha a cópia local.
- **Voz clonada**: clone e publique só a voz de quem **consentiu**. A voz do Witalo, por exemplo, **exige consentimento dele para publicar** qualquer áudio; a do Alex é a dele.
  Por isso os `.wav` de referência estão no `.gitignore`.

## Testes

```powershell
.\testes\testar.ps1
```

Não usam GPU: conferem a sintaxe e o BOM dos scripts (o Windows PowerShell 5.1 lê `.ps1` sem BOM como ANSI), o formato do bilhete que `pedir.ps1` grava e a instalação. A geração de
verdade foi verificada no notebook acima (hash igual entre CLI e servidor, 3 pedidos em 1 carga).
