# Licenças de terceiros

Este repositório contém **só scripts, documentação e testes**. Nada abaixo é copiado para cá.

| Componente | Origem | Licença | Como entra |
|---|---|---|---|
| audio.cpp 0.9.6 (motor) | <https://github.com/0xShug0/audio.cpp> © 2026 ShugoAI LLC | Apache License 2.0 | baixado do release oficial por `instalar.ps1` (SHA-256 conferido), fora do repositório. O release traz o `LICENSE` ao lado dos binários |
| DLLs do CUDA (`cublas`, `cudart`, `cufft`) | NVIDIA, dentro do zip `cudart` do release | licença de redistribuição do CUDA Toolkit da NVIDIA | idem; não são nossas |
| Fish Audio Drama 3 (modelo) | <https://huggingface.co/fishaudio/drama-3> © 39 AI, Inc. (Fish Audio) | **Fish Audio Community License 1.0** | conversão GGUF de <https://huggingface.co/Jmica/Drama-3-GGUF> (Q4_K_S, ~23 GB), baixada por `instalar.ps1` com o `LICENSE` e o `NOTICE` |

## Por que o motor não está no repositório

A Apache 2.0 permitiria redistribuir, mas são centenas de MB de binários com DLLs da NVIDIA, que mudam a cada versão. Baixar o release oficial com hash fixado é mais leve, mais
atualizável e evita carregar a licença da NVIDIA junto. Para outra versão: `.\instalar.ps1 -Versao 0.9.x` (sem hash fixado, o script avisa que não conferiu) e `-Motor` nos scripts.

## Fish Audio Community License: o que importa aqui

- Pesquisa e uso não comercial: livre. Comercial: livre **só enquanto a receita anual (sua e de afiliadas) for menor que US$ 500 mil**; ao passar, avisar a Fish em 30 dias
  (business@fish.audio) e licenciar à parte depois de 90 dias.
- **Serviço hospedado** (terceiros mandam texto ou voz e recebem áudio por API/site/app de TTS ou clonagem) exige licença à parte da Fish, em qualquer receita.
  Gerar narração para conteúdo próprio, ou entregar só o áudio pronto a um cliente (agência, estúdio, freelancer), não é serviço hospedado.
- Quem redistribuir o modelo ou derivados precisa manter o `LICENSE` e o `NOTICE` ("Built with Fish Audio"). Este repositório não redistribui os pesos.
- A saída (o áudio gerado) é de quem gera, respeitada a lei sobre voz de terceiros abaixo.

## Voz de terceiros

Clonar a voz de uma pessoa e **publicar** o resultado exige o **consentimento dela**. A voz do Witalo, usada em testes do Estúdio, só pode ser publicada com a autorização dele; por isso
nenhum `.wav` de referência entra no git. Esta nota resume o que o projeto decidiu e não é aconselhamento jurídico: confira o texto da licença em `modelos\drama3\LICENSE`.
