# Benchmark: modo pinado × modo economia (Drama 3, ref de 60 s)

Medido em **3/dez/2026**, no mesmo notebook de sempre. Dados brutos, gráficos, logs e scripts em [`benchmark-2026-12-03/`](benchmark-2026-12-03/).

## Em uma frase

Os dois modos geram **o mesmo áudio, bit a bit**. O **pinado** é ~25% mais rápido na geração, mas fecha o PC: RAM livre perto de zero e memória virtual comprometida a ~1 GB do limite. O **economia** deixa ~9 GB de RAM livre e ~19 GB de folga de memória virtual, e custa mais tempo só em texto longo.

## Configuração testada

| | |
|---|---|
| Máquina | notebook, RTX 5050 Laptop (8 GB de VRAM), 39,6 GB de RAM, Core Ultra 7 155H (8 threads usadas), pagefile em `C:` (22,1 GB alocados, máximo 32 GB; limite de commit medido 61,2 GB) |
| Motor | audio.cpp **0.9.6** (`windows-x64-cuda13.3`), modelo `drama-3-backbone-8bit-experts-Q4_K_S.gguf` |
| Config do motor | experts na GPU (MoE *staged*, cache de **12 slots** por camada), codec DAC na CPU em streaming (lote de 16 quadros), CUDA graphs ligados, contexto 8192, `-CpuExperts 0`, velocidade 1,10× |
| Perfil | `calibrado-alex-drama3-a`: ref **`alex-santos-original-60-s`** (60 s), seed 7, temperatura 0,7, top_p 1,0, top_k 4097, tags ligadas, modo de trecho `endline` (400 caracteres, 1536 quadros) |
| Modo **pinado** | padrão do `drama3-tts.ps1`: banco de experts pinado na RAM (preflight: RAM livre ≥ 19 GB; pré-aquece 30 GB de commit) |
| Modo **economia** | `-Economia`: experts lidos do GGUF mapeado (preflight: RAM livre ≥ 8 GB; pré-aquece 14 GB de commit) |
| Textos | as primeiras linhas do `script.txt` de um episódio (inédito, por isso o texto não está aqui), em 4 tamanhos: 3, 9, 17 e 80 linhas (36, 94, 173 e 787 palavras) |
| Áudio gerado (bruto, 1,0×) | 12,4 s, 35,8 s, 64,1 s e 299,4 s (finais a 1,10×: 11,2, 32,6, 58,3 e 272,2 s) |
| Execução | `drama3-tts.ps1` uma vez por amostra (a carga do modelo conta em cada uma). Variável `DRAMA3_ESTADO` apontando para o Estúdio, com a trava da GPU (`.gpu.lock`) pega pelo teste. Desktop normal aberto (Chrome, Claude etc.) |
| Amostragem | a cada 1,5 s: RAM livre e disponível, commit e limite, VRAM e uso de GPU (`nvidia-smi`), working set, commit e CPU do motor, leitura de disco, páginas lidas, pagefile e cache de standby (`scripts/amostrador*.ps1`) |

Fases: **carga** = do motor subir até o uso de CPU do motor passar de 4 núcleos; **ref** = preparo da referência de 60 s na CPU, até a GPU passar de 50%; **geração** = o resto. Têm margem de ~±3 s (não vêm de log do motor).

## Rodada 1: 4 tamanhos × 2 modos

Todas as 4 amostras no pinado e depois as 4 no economia.

**Qualidade:** o **MD5 é idêntico nas 8 amostras**, o bruto e o com velocidade ([`md5-rodada1.txt`](benchmark-2026-12-03/dados/md5-rodada1.txt)). Mesma duração, diferença zero em todas as amostras de áudio.

| Amostra | Modo | Carga (s) | Ref (s) | Geração (s) | Total do motor (s) | Geração ÷ áudio bruto |
|---|---|---|---|---|---|---|
| ~10 s | pinado | 49 | 44 | 32 | 124 | 2,6× |
| | economia | 11 | 80 (1ª a frio: leu 16,6 GB do disco) | 30 | 121 | 2,4× |
| ~30 s | pinado | 40 | 40 | 103 | 183 | 2,9× |
| | economia | 7 | 38 | 133 | 178 | 3,7× |
| ~1 min | pinado | 38 | 40 | 185 | 263 | 2,9× |
| | economia | 5 | 49 | 230 | 284 | 3,6× |
| ~5 min | pinado | 40 | 40 | 840 | 920 | 2,8× |
| | economia | 7 | 38 | 1071 | 1116 | 3,6× |

Recursos (pico ou mínimo durante as 4 amostras):

| Medida | Pinado | Economia |
|---|---|---|
| RAM livre mínima | 0,06 a 0,28 GB | 8,0 a 9,8 GB |
| Commit do PC no pico (limite 61,2 GB) | 59,1 a 60,1 GB | 42,3 a 42,4 GB |
| Memória virtual livre mínima | 1,0 a 2,0 GB | 18,8 GB |
| Commit do motor | 31,3 GB | 14,4 GB |
| Working set do motor | 27 a 29 GB na carga, ~13 GB gerando | 18 a 19 GB |
| VRAM (total da GPU, com o desktop) | 7,2 a 7,6 GB de 8 | 7,1 a 7,6 GB de 8 |
| CPU do motor gerando | ~5,3 núcleos | ~4,4 a 5,2 núcleos |
| GPU gerando (uso médio) | 57 a 75% | 48 a 57% |
| Pagefile | 22% de base, pico 24,7% (~+0,6 GB) | 18%, parado |
| Disco lido | 0,7 GB (cache quente) a 28 GB (a frio) | 16,6 GB na 1ª, 1 a 2 GB depois |

Os pontos de atenção do pinado: a RAM livre vai a ~0 e o commit total do PC fica a ~1 GB do limite. O commit base antes do motor subir era de 28 a 35 GB (outros apps), então a folga depende do que está aberto.

Gráficos: [`grafico-tempos.png`](benchmark-2026-12-03/graficos/grafico-tempos.png) e, por amostra, `grafico-10s.png`, `-30s`, `-60s` e `-300s` (RAM, VRAM, memória virtual, CPU/GPU e disco).

## Rodada 2: repetição, cache de experts e fila

Todas com a amostra de 1 min (ou as 4, na fila). Gráfico: [`grafico-rodada2.png`](benchmark-2026-12-03/graficos/grafico-rodada2.png).

### Repetição ×3 (modos alternados)

| Modo | Exec. 1 | Exec. 2 | Exec. 3 | Média (motor) |
|---|---|---|---|---|
| Pinado | 259 s | 256 s | 258 s | **258 s** |
| Economia | 321 s | 319 s | 316 s | **319 s** |

O ruído é de ~1%. O áudio é idêntico em todas as 6 execuções e igual ao da rodada 1. O economia ficou **+24%** no total de 1 min, contra +8% na rodada 1 (284 s). A diferença é o cache do Windows: na rodada 1 o economia rodou logo depois de quem já tinha lido o arquivo; alternando com o pinado ele leu 16 a 20 GB do disco a cada execução. Então o economia vale **~285 s com o cache quente e ~320 s a frio**.

### Cache de experts (8, 12 e 16 slots)

| Slots | Pinado (s) | VRAM pico | Economia (s) | VRAM pico | Áudio |
|---|---|---|---|---|---|
| 8 | 260 | 7,3 GB | 315 | 7,1 GB | **diferente** do de 12 (65,16 s contra 64,09 s; MD5 diferente) |
| 12 (baseline) | 258 | 7,2 a 7,6 GB | 319 | 7,6 GB | de referência |
| 16 | 266 | 7,6 GB | 289* | 7,6 GB | idêntico ao de 12 |

\*O ganho de 9% do economia com 16 slots é do cache de arquivos (leu 1,3 GB do disco contra 14 a 20 nos outros), não dos slots.

Conclusão: mais ou menos slots **não aceleram** nenhum modo, e 8 slots **muda a tomada**, então fique em 12. Não medi a qualidade do áudio de 8 slots (sem cosseno nem WER).

### Fila (modelo carregado uma vez, 4 pedidos seguidos) × CLI

| Amostra | CLI pinado | **Fila pinado** | CLI economia | **Fila economia** |
|---|---|---|---|---|
| ~10 s | 124 s | **105 s** (carga 31 s) | 121 s | 126 s (carga 14 s) |
| ~30 s | 183 s | **143 s** | 178 s | 171 s |
| ~1 min | 263 s | **225 s** | 284 s | 278 s |
| ~5 min | 920 s | **874 s** | 1116 s | 1116 s |

- A fila poupa só a **carga do modelo** (~35 a 40 s no pinado). O preparo da referência de 60 s (~40 s) **se repete a cada pedido**, também na fila. A economia da fila no economia é desprezível, porque a carga dele já é curta.
- Os áudios de 10 s, 30 s e 1 min são idênticos aos do CLI. O de **5 min não é**: a fila gerou 299,91 s, contra 299,4 s do CLI (MD5 diferente). Ele é idêntico entre pinado e economia na fila. Não investiguei a causa e não avaliei qual soa melhor.
- O servidor da fila usa mais memória que o CLI: no pinado, 33,7 GB de commit do motor (contra 31,3 GB) e o commit do PC chegou a **61,8 a 62,3 GB, acima do limite anterior de 61,2 GB** (o pagefile cresceu), com 0,5 GB de memória virtual livre no pior momento. No economia, 16,8 GB de commit e ~45 GB no PC.

## O que levar daqui

1. **Qualidade não é critério para escolher o modo.** Mesmo áudio.
2. **Texto curto (até ~1 min): economia empata ou ganha.** A carga é de 5 a 11 s contra 40 s.
3. **Texto longo: pinado é ~18% mais rápido** (920 s contra 1116 s em ~5 min).
4. **Pinado só com o PC livre.** RAM livre ≈ 0 e folga de commit de ~1 GB: com Chrome ou render ao lado, o risco é o `GGML_ASSERT(mem_buffer != NULL)`. Na dúvida, economia.
5. **Fila:** vale quando há vários pedidos seguidos no pinado (poupa ~40 s por sessão). No economia não muda quase nada.
6. **Cache de experts:** fique em 12.

## Estimativa de tempo para áudios longos

Reta ajustada nos pontos de 1 min e 5 min da rodada 1 (pinado: 84 s fixos + 3,07 s por segundo de áudio final; economia com cache quente: 57 s fixos + 3,89 s por segundo; a frio some ~35 s). **Extrapolação linear acima de ~5 min de áudio.**

| Áudio final | Pinado | Economia | Economia a mais |
|---|---|---|---|
| 5 min | 16min45s | 20min25s | +3min41s |
| 10 min | 32min05s | 39min53s | +7min48s |
| 15 min | 47min26s | 59min22s | +11min56s |
| 20 min | 1h02min | 1h18min | +16min03s |
| 30 min | 1h33min | 1h57min | +24min18s |
| 40 min | 2h04min | 2h36min | +32min33s |
| 50 min | 2h34min | 3h15min | +40min48s |
| 60 min | 3h05min | 3h54min | +49min03s |

A produção real de EP20, EP21 e EP22 (modo pinado na fila, ref de 60 s) levou 176 s, 265 s e 176 s por minuto de áudio. O EP21 foi mais lento por motivo não investigado, então a reta tem esse risco.

## Limites

- 1 execução por ponto na rodada 1 e 3 execuções só na amostra de 1 min. O ruído medido é de ~1%.
- O economia depende do cache de arquivos do Windows, e a ordem em que os modos rodam muda o tempo dele.
- Desktop normal aberto, não um ambiente isolado. O commit base e a folga de RAM variam com o que está aberto.
- Qualidade só pela igualdade de bytes (MD5) e pela duração. Entre os dois modos o MD5 igual basta. Cosseno de locutor e WER não foram medidos, então os dois áudios que saíram diferentes (8 slots e 5 min pela fila) ficam sem avaliação de qualidade.
- Só a ref de 60 s do perfil A. Refs de 10 s e 29 s têm outro tempo fixo (o preparo da ref é menor).
- A carga do modelo na fila vem do log da própria fila (31 s e 14 s).
