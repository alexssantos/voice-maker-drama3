# Protocolo da fila de voz

A fila é uma **pasta** (padrão `.estado/voz-fila`, ou `DRAMA3_FILA`, ou `-Fila`). Cada arquivo tem **um único escritor**, então nada precisa de trava:
quem pede escreve `<id>.json` e `<id>.cancelar`; o anfitrião escreve o resto. Todo JSON é UTF-8 sem BOM e as datas são ISO 8601. Escrita atômica: grave em
`<arquivo>.<pid>.tmp` e renomeie, para ninguém ler o JSON pela metade.

| Arquivo | Escritor | O que é |
|---|---|---|
| `<id>.json` | quem pediu | o **bilhete** |
| `<id>.cancelar` | quem pediu | pedido de cancelamento (qualquer conteúdo) |
| `<id>.estado` | anfitrião | estado do bilhete |
| `<id>.log` | anfitrião | log do pedido (texto, uma linha por fato; `[drama3] ...`) |
| `servidor.json` | anfitrião | batida (a cada poucos segundos) |
| `eventos.jsonl` | anfitrião e clientes | um evento por linha |
| `host.lock`, `host.log` | anfitrião | trava de anfitrião único e log dele |
| `motor-*.log`, `servidor-config.json` | anfitrião | saída do `audiocpp_server` |

## Bilhete (`<id>.json`)

`id` = `yyyyMMdd-HHmmss-xxxx` (4 hex aleatórios).

```json
{
  "id": "20261202-143011-3d87",
  "quem": "teste de áudio · perfil A",
  "origem": "lab",
  "ep": null,
  "pid": 34560,
  "criado": "2026-12-02T14:30:11.186-03:00",
  "saida": "D:\\...\\amostra.wav",
  "args": ["-Texto", "D:\\...\\amostra.txt", "-Saida", "D:\\...\\amostra.wav", "-Ref", "minha-voz", "-Seed", "7", "-Velocidade", "1.1"]
}
```

- `pid`: processo dono. Se ele morrer, o anfitrião marca o bilhete `cancelado` ("quem pediu parou").
- `args`: os mesmos argumentos do `drama3-tts.ps1` (`-Texto` e `-Saida` obrigatórios). O anfitrião entende `-Texto -Saida -Ref -Seed -Velocidade -Temperatura -TopP -TopK
  -ModoTrecho -TamanhoTrecho -MaxTokens -AgruparLinhas -SemMarcacoes -Idioma -CpuExperts -Contexto`; o resto da config do motor é a do anfitrião (`drama3-fila.ps1`).
  Números com ponto decimal.
- A fila atende por `criado` crescente.

## Estado (`<id>.estado`)

```json
{ "estado": "ok", "inicio": "...", "fim": "...", "erro": null, "tentativas": 1 }
```

Sem `<id>.estado` o bilhete está **esperando**. `estado` ∈ `gerando`, `ok`, `erro`, `cancelado`; os três últimos são **terminais**. `erro` traz a causa em português. No `ok`, o áudio está em `saida`
(e a geração bruta ao lado, `<saida>-bruta.wav`). Quem pediu apaga os arquivos do bilhete (menos o áudio) depois de ler o resultado.

## Eventos (`eventos.jsonl`)

```json
{"t":"...","chave":"20261202-143011-3d87:modelo","id":"20261202-143011-3d87","ev":"modelo","quem":"...","origem":"lab","ep":null,"msg":"Modelo carregado em 51s.","naFila":0,"seg":50.8}
```

`ev` ∈ `fila` (entrou; escrito pelo cliente), `inicio`, `modelo` (carregado, `seg`), `ok` (`seg` total, `audioSeg` duração do áudio), `erro`, `cancelado`.
`chave` = `<id>:<ev>` nunca se repete (serve de chave de notificação).

## Batida do anfitrião (`servidor.json`)

```json
{ "pid": 47700, "fase": "gerando", "modelo": true, "atual": "20261202-143011-3d87", "gpuDono": null, "atualizado": "..." }
```

`fase` ∈ `iniciando`, `aguardando-memoria`, `aguardando-gpu`, `carregando`, `gerando`, `ocioso`. O anfitrião é dado como **parado** se `atualizado` tem mais de 30 s ou o `pid`
não existe; quem pede sobe outro (`drama3-fila.ps1 -Fila <pasta>`; dois ao mesmo tempo não atrapalham: o segundo sai sozinho).

## Marcas compartilhadas (`DRAMA3_ESTADO`)

- `.gpu.lock`: arquivo aberto em exclusivo enquanto o anfitrião (ou outro trabalho de GPU do chamador) usa a GPU; `.gpu.dono` diz quem (`quem`, `pid`, `desde`).
- `.ram.reserva`: janela de RAM da voz (`quem`, `pid`, `gb`, `desde`); trabalhos pesados do chamador (render, thumbs) esperam enquanto a marca está viva.

## Cliente de referência

`pedir.ps1` (PowerShell) e `FilaVoz.cs` no repositório do Estúdio (C#) implementam o lado de quem pede.
