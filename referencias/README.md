# Referências de voz

Cada voz de referência são dois arquivos com o mesmo nome:

- `<nome>.wav` — a gravação (mono, 24 kHz ou mais; de 10 s a 60 s; sem música nem eco);
- `<nome>.txt` — a transcrição exata do que se fala nela, em UTF-8.

Escolha com `-Ref <nome>` (sem extensão). **Os `.wav` não entram no git** (`.gitignore`): voz de uma pessoa só pode ser clonada e publicada com o
consentimento dela. Para apontar para outra pasta, defina `DRAMA3_REFERENCIAS`.

Idiomas: o modelo detecta o idioma pelo texto, mas o sotaque vem da referência. Para falar inglês sem sotaque de português, grave uma referência
na língua (`<nome>-en.wav/.txt`); quem chama escolhe a irmã por idioma (o Estúdio faz isso sozinho).

Tamanho: 10 s funcionam; 29 s e 60 s parecem mais com a pessoa (ver `docs/calibracao.md`), mas a de 60 s só roda no modo `-Economia` e leva ~2,5 min por tomada.
