# Calibração da voz (Drama 3 × referência)

Resumo do experimento de 28–29/nov/2026 no Estúdio (texto do EP17 em 22 blocos de 138 a 272 caracteres, voz de referência "Alex Santos – ElevenLabs v4 (30 s)", config rápida).
Cada tomada foi pontuada por um avaliador de voz externo (WavLM de locutor + medidas acústicas, régua = 2 áudios reais da pessoa) e transcrita pelo Whisper `large-v3-turbo`
(WER). Os scripts, o log de 273 tomadas e o ranking estão em `pipeline/voz/calibracao-drama3/` do repositório do Estúdio; aqui fica o que serve a quem usa o módulo.

## Critério de "mesma voz"

O limiar frouxo do avaliador (Identidade ≥ 70, cosseno ≥ 0,959) aprovou testes que o dono da voz ouviu e achou de **outra voz** (cosseno 0,969, Timbre 83, Altura 76).
O critério adotado é o **rígido**: cosseno ≥ 0,975 (média real × real da régua) + Timbre ≥ 85 + Altura ≥ 80 + geral ≥ 85 + texto íntegro (WER ≤ 15% com normalização de numerais).
Só **14%** das tomadas (37 de 273) passam nele. Na validação com 1 tomada por bloco, a referência de 60 s acerta 7/22 (32%), a de 29 s sem tags 4/22 e a de 29 s com tags 2/22.
O ouvido decide: o classificador mede timbre/locutor, não naturalidade.

## O que se relaciona com o quê

| Parâmetro | Efeito medido |
|---|---|
| Referência (tamanho/trecho) | o mais direto. 10–12 s: cosseno 0,960–0,966; 29 s: 0,973; 60 s: 0,976 e Timbre 85 → 91. A de 60 s exige o modo `-Economia` e leva ~185 s por tomada (29 s: ~85 s); a de 109 s não roda (o codificador pede 8 GB e o motor aborta) |
| Temperatura | 0,6–0,8 é a faixa melhor (geral 86,6, Altura 89); ≤ 0,5 (inclusive 0) piora Altura/geral e > 1,2 piora o Ritmo |
| `top_p` | 1,0 levemente melhor que 0,9 para a Identidade |
| Tags de direção | ligadas deixam Ritmo/Altura um pouco piores (−0,18/−0,13); não mudam o WER |
| `top_k`, modo de trecho, velocidade 1,0× vs 1,10× | sem efeito mensurável |
| Seed | ±0,0065 de cosseno dentro do mesmo bloco, do tamanho da margem útil (0,969 → 0,975) |

Alavanca prática: **gerar várias tomadas por bloco e ficar com a de maior cosseno** (retake automático). O modo de lote exige `--mode offline` e `--seed` por requisição.

## Armadilhas conhecidas

- **VRAM:** o Drama 3 ocupa praticamente os 8 GB de uma RTX 5050; com ~1,2 GB usados pelo desktop (navegador, Electron) o `cudaMalloc` do codec pode falhar em ~1 min. Feche apps de GPU antes.
- **Memória do host:** o buffer de experts (~15,2 GiB) é alocado de uma vez; sem RAM física folgada (20 GB+) ele não passa, mesmo com teto de pagefile sobrando. O script espera e diz quem ocupa a memória.
- **Whisper lê "cinco" como "5"** e nomes próprios com grafia diferente; confira com normalização antes de refazer uma tomada. Falas engolidas no fim de linhas longas: divida a frase.
- **Sotaque:** vem da referência. Em outro idioma, use uma referência falada nele.
