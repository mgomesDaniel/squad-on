# Squad On 🟢

> **Seu squad tá on.**

App Android para encontrar pessoas que querem jogar os mesmos jogos que você
e marcar partidas juntos — sem depender de sorte com jogadores aleatórios.

- **Site:** https://mgomesdaniel.github.io/squad-on
- **Contato:** daniimarquesg@gmail.com
- **Versão atual:** 0.1.0 (APK direto; ainda fora da Play Store — a versão
  mais nova fica com o Daniel)
- **Pacote Android:** `com.danielgomes.squadon`

## O que o app faz

- **Salas por jogo** — salas abertas e sessões agendadas com vagas, rank,
  plataforma e uso de microfone; convites e lista de espera.
- **Match rápido** — um toque para entrar numa sala compatível com jogo,
  rank e plataforma, ou juntar quem também está procurando.
- **Amigos e presença** — seguir amigos, ver quem está online ou jogando
  agora (com modo invisível) e chamar para a sala.
- **Chat do squad** — conversa dentro da sala, com atalho para a call no
  Discord.
- **Squad fixo** — time semanal com dia/horário, confirmação de presença e
  lembrete antes da partida.
- **WhatsApp com consentimento mútuo** — o número nunca fica exposto no
  perfil; só é liberado entre amigos quando os dois aceitam, e qualquer um
  pode revogar a qualquer momento.
- **Vínculo Google + Discord** — login sem senha nova, com as duas contas
  vinculadas à mesma conta do Squad On; tags de PSN/Xbox/Steam podem vir
  das contas conectadas no Discord.
- **Notificações** — convites, amigo online, vaga na lista de espera e
  lembrete de sessão, dentro do app e por push (quando ativado, ver abaixo).

## Arquitetura

O app é uma **WebView Android** que carrega os assets locais do próprio APK
(`app/assets/`): a interface e a lógica ficam em HTML/CSS/JS puro, sem
framework e sem etapa de build de front-end. O código nativo
(`android/src/`) é mínimo: abre a WebView, trata o retorno do login OAuth
(`squadon://auth-callback`), lembretes locais e, quando configurado, o
recebimento de push.

O backend é o **Supabase** (região de São Paulo):

- **Auth** — login com Google e Discord (OAuth), incluindo o vínculo das
  duas contas na mesma conta do Squad On.
- **REST (PostgREST)** — leitura e escrita dos dados (perfil, salas,
  sessões, amigos, chat, denúncias etc.), sempre protegidas por Row Level
  Security: cada usuário só acessa o que as políticas permitem.
- **Realtime** — presença (online/jogando), chat da sala e atualizações ao
  vivo de salas e notificações.

A URL do projeto e a chave pública (`anon`) ficam em
`app/assets/config.js`. A chave `service_role` é secreta e **nunca** entra
no app nem no repositório. O passo a passo para recriar o ambiente de
login do zero está em [`LOGIN-SETUP.md`](LOGIN-SETUP.md).

### Banco de dados (schemas)

Os arquivos em `supabase/` são aplicados **nesta ordem**, um após o outro,
no SQL Editor do Supabase — cada um pressupõe os anteriores:

1. `supabase/schema.sql` — base: perfis, jogos, salas, sessões, mensagens,
   avaliações, bloqueios/denúncias e políticas RLS iniciais.
2. `supabase/schema-v2.sql` — amigos/presença, notificações, squad fixo e
   demais tabelas das versões seguintes.
3. `supabase/schema-v3.sql` — ajustes e acréscimos incrementais.
4. `supabase/schema-v4.sql` — acréscimos da linha 0.0x (presença, WhatsApp
   com consentimento mútuo, vínculo de contas etc.).
5. `supabase/schema-v5.sql` — etapa da 0.1.0: tokens de push, relatórios de
   erros e suporte à moderação de denúncias.

> Regra: nunca editar um schema já aplicado em produção para "corrigir" o
> passado — crie o próximo `schema-vN.sql` com a alteração.

## Como compilar o APK

Não há Gradle: o build é um script que usa direto as ferramentas do SDK
(`aapt2` + `javac` + `d8` + `zipalign` + `apksigner`).

Pré-requisitos (já presentes na pasta `toolchain/` do projeto, fora do Git):

- `toolchain/jdk/` — JDK 17.
- `toolchain/sdk/` — Android SDK com `build-tools/34.0.0` e
  `platforms/android-34`.

Para compilar, na raiz do projeto:

```bash
./build-apk.sh
```

O script compila os recursos e o manifesto, injeta os assets de
`app/assets/`, gera o dex do código Java, alinha e assina o APK com a
keystore do projeto, gerando o arquivo `squad-on-v<versão>.apk` na raiz
(versão e `versionCode` vêm de `android/AndroidManifest.xml` — confira os
dois antes de compilar uma versão nova). O APK instala por cima do
anterior, mantendo os dados, desde que assinado com a mesma keystore.

## Como ativar o push (Firebase)

As notificações push usam **Firebase Cloud Messaging (FCM)**. O código já
está preparado, mas o push só funciona depois desta configuração — sem ela,
o app compila e funciona normalmente, apenas sem push:

1. Crie (ou abra) o projeto no
   [Firebase Console](https://console.firebase.google.com/) e adicione um
   app Android com o pacote `com.danielgomes.squadon`.
2. Baixe o **`google-services.json`** gerado e coloque em
   `android/google-services.json` (esse arquivo fica fora do Git — ver
   `.gitignore`).
3. Baixe as bibliotecas do Firebase para dentro do projeto:

   ```bash
   ./tools/fetch-firebase-libs.sh
   ```

   O script baixa os `.aar`/`.jar` necessários para `android/libs/`
   (também fora do Git — são binários grandes e reproduzíveis pelo script).
4. Recompile com `./build-apk.sh` e instale o APK novo. Na primeira
   abertura, o app registra o token de notificação do aparelho no Supabase
   (tabela criada pelo `schema-v5.sql`).
5. Para **enviar** push a partir do servidor, é preciso a credencial do
   Firebase (service account) configurada fora do app — nunca embutida no
   APK nem commitada. O envio lê os tokens salvos no Supabase e dispara
   pelo FCM.

## Estrutura de pastas

```
squad-on/
├── app/
│   └── assets/            # interface e lógica do app (HTML/CSS/JS da WebView)
│       ├── index.html     #   telas do app
│       ├── auth.js        #   login Google/Discord e vínculo de contas
│       ├── sync.js        #   sincronização com o Supabase (REST/Realtime)
│       └── config.js      #   URL do Supabase + chave pública (anon)
├── android/
│   ├── AndroidManifest.xml
│   ├── src/               # código nativo (WebView, OAuth, lembretes, push)
│   ├── res/               # ícone e estilos
│   ├── libs/              # bibliotecas do Firebase (fora do Git)
│   └── google-services.json  # config do Firebase (fora do Git)
├── supabase/              # schemas SQL, aplicados em ordem (schema.sql → v5)
├── site/                  # site de apresentação (GitHub Pages)
│   ├── index.html
│   └── privacidade.html
├── tests/                 # testes automatizados (Node) de lógica e sincronização
├── tools/
│   └── fetch-firebase-libs.sh  # baixa as libs do Firebase p/ android/libs/
├── toolchain/             # JDK + Android SDK locais (fora do Git)
├── build/                 # intermediários do build (fora do Git)
├── build-apk.sh           # compila e assina o APK, sem Gradle
├── LOGIN-SETUP.md         # passo a passo do login Google/Discord no Supabase
├── LANÇAMENTO-0.1.0.md    # plano de lançamento da 0.1.0
└── squad-on.keystore      # chave de assinatura (NUNCA vai para o Git)
```

## Regras do projeto

1. **Verificação minuciosa antes de cada APK.** Nenhuma versão é gerada sem
   rodar os testes (`tests/`), conferir versão/`versionCode` no manifesto e
   revisar o que mudou desde a versão anterior. APK só sai depois de
   verificado — nada de compilar "no escuro" e corrigir depois.
2. **A keystore nunca vai para o Git.** `squad-on.keystore` é a identidade
   do app: quem tem a chave assina como o Squad On, e sem ela não dá para
   atualizar o app instalado nos aparelhos (nem publicar atualização na
   Play Store). Ela fica fora do repositório (ver `.gitignore`) e precisa
   de **backup seguro fora do computador** — perder a keystore é perder o
   app.
3. **Segredos fora do repositório.** Senhas, `service_role` do Supabase,
   credenciais do Firebase e qualquer `.env` ficam fora do Git. No app só
   entra a chave pública `anon`, protegida pelas políticas RLS.
4. **APKs e artefatos de build fora do Git** (`*.apk`, `*.idsig`, `build/`,
   `toolchain/`, `android/libs/`): são reproduzíveis a partir do código.
5. **WhatsApp só com consentimento mútuo** e número nunca exposto no perfil
   público — regra de produto e de privacidade, não negociável.
6. **Schemas são incrementais**: alteração de banco entra como novo
   `schema-vN.sql`, aplicado em ordem, sem reescrever os anteriores.

## Licença e contato

Projeto pessoal do Daniel. Dúvidas, sugestões ou pedidos sobre dados:
**daniimarquesg@gmail.com** · Site: https://mgomesdaniel.github.io/squad-on
