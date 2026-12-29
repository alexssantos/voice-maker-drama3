# Tempo da voz: o custo é por trecho, não por segundo de áudio

Medido em **29/dez/2026** nas vozes do EP84 e do EP85 (canal Dino Sombra), a partir do `log.txt` de cada voz, do `eventos.jsonl` da fila e do `motor-progresso.log` do audio.cpp (os tempos por trecho que o motor escreve: `backbone_prefill_ms`, `backbone_step_ms`, `codec_ms` etc.). Mesma máquina dos outros benchmarks: RTX 5050 Laptop, modo economia, referência de ~60 s, `endline`, seed fixa.

## O que aconteceu

| | EP84 | EP85 |
|---|---|---|
| Linhas / trechos do motor | 118 / 113 | 110 / 105 |
| Áudio bruto | 4 min 39 s | 4 min 28 s |
| Previsão no log | 13 min 47 s | 13 min 12 s |
| Motor (real) | **30 min 26 s** | **27 min 23 s** |
| Esperou a GPU | 0 | 26 min (atrás do EP84) |
| `pausas.py` esperou a GPU | **28 min** (atrás do EP85) | 0 |
| Voz publicada (pedido até `voz.mp3`) | 11:02 a 12:01 = **59 min** | 11:07 a 12:01 = **54 min** |

Três coisas somaram: (1) a previsão do log estava errada pela metade, (2) o motor, no modo economia, gasta ~15 s por trecho e esses dois episódios têm mais de cem trechos, (3) a fila serializa a GPU, e o `pausas.py` do EP84 (Whisper, ~1 min) só entrou depois que o EP85 terminou.

## Onde o motor gasta o tempo

Soma dos tempos internos por trecho (113 trechos do EP84, 6.007 quadros):

| Etapa | EP84 | EP85 |
|---|---|---|
| Prefill do backbone | 866 s (40%) | 765 s (39%) |
| Prefill do tower | 145 s (7%) | 120 s (6%) |
| Passos de geração do backbone (~88 ms por quadro) | 527 s (25%) | 509 s (26%) |
| Codec na CPU (~88 ms por quadro, em paralelo com a geração) | 526 s (25%) | 502 s (25%) |
| Tower, amostragem, resto | 80 s (4%) | 77 s (4%) |
| Tempo de parede da geração | 1.667 s | 1.557 s |

O prefill (referência + histórico) é **~9 s por trecho, ~60% do tempo da parede**, e não varia ao longo da execução (nenhuma queda de ritmo, então não é calor nem concorrência passageira: os quatro quartis do EP84 dão 87 a 89 ms por quadro e 8,4 a 10,4 s de prefill por trecho).

Por que o prefill se repete: o motor mantém no máximo **2 tomadas de histórico** (`history.generated_turns` nunca passa de 2). Nos trechos 2 e 3 o prompt cresce por anexação e o motor reaproveita o prefill (`prefill_reused_rows` = 2.620 e 2.722). A partir do trecho 4 a janela desliza, o prefixo muda logo depois da referência e `prefill_reused_rows` vai a 0: o prompt inteiro (~2,7 mil linhas, quase tudo referência de 60 s) é refeito, passando os 40 bancos de experts pela GPU (`offload_prefill_routed_rows` ≈ 877 mil em cada trecho). No modo economia isso leva ~7,4 s no backbone mais ~1,3 s no tower.

Consequência: o custo da voz é ~**9,5 s × número de trechos + 0,085 s × caracteres**. O benchmark de 3/dez (3,6 s por segundo de áudio) usou um texto de 80 linhas para 5 min; os episódios do Dino têm 113 linhas para 4,6 min (frases curtas), então saem mais caros por segundo de áudio.

## Histórico (todas as vozes com 20 trechos ou mais)

| Período e modo | s por trecho (tempo total do motor ÷ trechos) |
|---|---|
| EP17 a EP22, 1 a 3/dez, pinado | 11 a 13 (EP21: 17,6) |
| A partir de 3/dez 15:51, economia como padrão (PR 220) | 14,5 a 22 (mediana ~17,5) |

A previsão do log (`2,5 s + 0,085 s por caractere`) ficou entre 32% e 50% do tempo real em **19 de 19** vozes no modo economia. Não é um episódio ruim: é uma fórmula que nunca refletiu o prefill.

## O que mudou neste PR

- **Previsão**: parte fixa por trecho de 9,5 s no economia e 6,5 s no pinado (estimado das vozes EP18 a EP22), mais 60 s de preparo da referência e do primeiro trecho. Nos EP84, EP85, EP81 e EP33 a previsão passa a ficar entre 83% e 99% do tempo real (era 40% a 48%).
- **Cache da referência**: o `Get-FileHash` não existe no `powershell.exe` que o Estúdio abre (ele herda o `PSModulePath` do PowerShell 7), então a exceção desligava o cache VQ em silêncio em todas as vozes de EP23 a EP85 ("Cache da referência indisponível"). Trocado pelo MD5 do .NET, com o mesmo valor (conferido: `17B9EFB5B0C4E9604B79E7AC957DF411` nos dois jeitos), então o cache de `ref-full` que já existe em `referencias/.vq` volta a valer. Ganho: ~1 min por pedido.

## O que não mudou (e o que dá para mudar, com a decisão de quem ouve)

| Opção | Efeito estimado no EP84 (30 min) | Muda o áudio? |
|---|---|---|
| Juntar linhas curtas em trechos de até 350 caracteres (testado, ver abaixo) | 113 trechos viram 26: **19 min 48 s** medidos (-35%) | **Sim** (cada trecho é uma tomada; a prosódia das frases curtas muda) |
| Referência de 30 s no lugar de 60 s | o prefill cai (menos linhas de prompt): talvez -15% | **Sim** (a voz muda) |
| Modo pinado | -3 s por trecho: ~-19% | Não (MD5 igual), mas zera a RAM livre e pede 19 GB livres |
| `disk_expert_read_threads` maior que 1 (opção do motor, hoje no padrão 1) | desconhecido; só pode atacar parte dos 7,4 s do prefill | Não esperado (só leitura), **não testado** |
| `pausas.py` na CPU enquanto o motor roda | tira os 28 min de espera da publicação do EP84 | Não |

Nenhuma dessas opções foi aplicada. As que mudam o áudio dependem do ouvido do Alex (ver `calibracao.md`).

## Teste do agrupamento (EP84, 29/dez/2026, medido)

Virou a opção `-AgruparLinhas <caracteres>` (desligada por padrão; `350` reproduz o texto deste teste). O Alex ouviu a B e aprovou para o Dino Sombra em 29/dez.

O mesmo texto do EP84, mesma config (ref-full, seed 7, temperatura 1, top_p 0,9, 1,1x, `endline`), mas com as 118 linhas juntas em 26 trechos de até 350 caracteres (uma marca `[long pause]` sempre abre trecho novo). Modo economia, RAM livre de 2 a 3 GB durante a geração, como nas vozes normais.

| | A: uma tomada por linha (em uso) | B: linhas agrupadas |
|---|---|---|
| Trechos do motor | 113 | 26 |
| Tempo do motor | 30 min 26 s | **19 min 48 s** (-35%) |
| Prefill (backbone + tower) | ~1.000 s | 398 s |
| Geração por quadro (backbone) | 88 ms | 103 ms (o prompt e o trecho são mais longos) |
| Quadros gerados | 6.007 | 6.391 (+6%) |
| Duração a 1,1x, sem as pausas do pausas.py | 253,6 s | 269,8 s (+16 s) |
| Silêncios de 0,25 s ou mais | 130, total 45,3 s | 141, total 50,2 s (nenhum de 0,6 s ou mais; A tinha 3) |
| Whisper large-v3-turbo contra o script | 43 linhas com palavra diferente | 39 (só grafia e numerais; nenhuma palavra errada a mais) |

O ganho real (-35%) ficou abaixo da previsão de -50%: o prefill cai de ~1.000 s para ~400 s, mas a geração sobe (trechos mais longos custam mais por quadro e saem 6% mais lentos). O prefill por trecho continua ~9 s; sobram 3 trechos de 1 s de áudio (as marcas de pausa) que pagam esses 9 s. A fala sai ~5% mais devagar e com mais silêncio entre as frases, e a conferência do Whisper não piorou. Se vale a troca é pelo ouvido: os dois áudios ficam em `conteudo/_lab/voz/ab-agrupamento-ep84/` (`A-por-linha.wav`, `B-agrupado.wav`).

O cache da referência funcionou nesse teste ("Referência ref-full já preparada (cache em disco)") com o host aberto pelo mesmo caminho do Estúdio, o que confirma a correção do `Get-FileHash`.
