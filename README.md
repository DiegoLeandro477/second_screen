# Second Screen — Android como segunda tela do Mac

Guia passo a passo do projeto. Ordem: **entender → preparar → criar o app Mac → criar o app Android → testar → evoluir com o Claude Code**.

---

## 1. Como funciona (e por que essa estratégia)

```
MAC (Swift)                                         ANDROID (Kotlin)
ScreenCapturer   → captura a tela (ScreenCaptureKit)
VideoEncoder     → comprime em H.264 (VideoToolbox, GPU)
NetworkServer    → envia por TCP, porta 50505  ───►  ScreenStreamClient → recebe
                                                     MediaCodec (GPU)   → decodifica
                                                     SurfaceView        → mostra na tela
```

**É a melhor estratégia?** Para um app nativo, sim. É a mesma ideia do Sidecar, do Duet e do scrcpy:

| Escolha | Por quê | Alternativa descartada |
|---|---|---|
| Vídeo H.264 comprimido em hardware | Mac e Android têm chips dedicados: rápido, sem esquentar | Mandar imagens PNG/JPEG: pesado e lento |
| TCP no começo | Simples, não perde pacotes; numa rede local a latência é boa | UDP/WebRTC: menos atraso, mas muito mais complexo. Fica para depois, se precisar |
| Descartar frames quando a rede atrasa | O atraso nunca acumula | Fila infinita: a tela fica segundos atrasada |
| App nativo no Android | Decodificação em hardware, menor atraso | Navegador (como o Deskreen): mais fácil, mas com mais atraso |
| Tela virtual com `CGVirtualDisplay` (passo 3) | É o único jeito de criar um monitor "de mentira" sem hardware | Plugue HDMI falso (dummy plug): funciona, mas precisa comprar |

⚠️ **Risco honesto:** `CGVirtualDisplay` é uma API **privada** da Apple. Funciona (o BetterDisplay e o DeskPad usam), mas o app não pode ir para a App Store e uma atualização do macOS pode quebrar algo. Para um projeto pessoal, não tem problema.

---

## 2. Preparar o ambiente

1. **Xcode** — você já tem. Abra uma vez e aceite instalar os componentes extras.
2. **Android Studio** — baixe em developer.android.com/studio e instale (ele baixa o Android SDK).
3. **Celular em modo desenvolvedor:**
   - Configurações → Sobre o telefone → toque **7 vezes** em "Número da versão".
   - Configurações → Opções do desenvolvedor → ative **Depuração USB**.
   - Ligue no Mac pelo cabo e aceite "Permitir depuração USB".
4. **Claude Code** — no Terminal do Mac:
   ```bash
   curl -fsSL https://claude.ai/install.sh | bash
   ```
   Depois rode `claude` uma vez e faça login.
5. **Pasta do projeto** — descompacte este zip em, por exemplo, `~/Projects/second-screen` e inicie o git:
   ```bash
   cd ~/Projects/second-screen
   git init && git add . && git commit -m "Initial project structure and starter code"
   ```

---

## 3. Criar o app do Mac (Xcode)

1. **File → New → Project… → macOS → App → Next**
   - Product Name: `SecondScreenMac`
   - Interface: **SwiftUI** · Language: **Swift** · Testing System: **None** · Storage: **None**
   - Salve dentro de `second-screen/mac/` e **desmarque** "Create Git repository" (o git já existe na raiz).
2. **Assinatura e permissões** (clique no projeto azul → target `SecondScreenMac` → aba **Signing & Capabilities**):
   - Team: escolha o seu Apple ID (**Personal Team**).
   - Em **App Sandbox**, marque **Incoming Connections (Server)** e **Outgoing Connections (Client)**.
3. **Configurações de concorrência** (aba **Build Settings**, use a busca):
   - `Default Actor Isolation` → **nonisolated**
   - `Swift Language Version` → **Swift 5**

   *Por quê:* nas versões novas do Xcode, todo o código roda na thread principal por padrão. A captura, o encoder e a rede precisam rodar em segundo plano.
4. **Adicionar o código:**
   - Apague o `ContentView.swift` que o Xcode criou (Move to Trash).
   - Arraste todos os arquivos de `starter-code/mac/` para dentro da pasta amarela `SecondScreenMac` no Xcode. Marque **Copy items if needed** e o target `SecondScreenMac`.
   - O arquivo `SecondScreenMacApp.swift` criado pelo Xcode fica como está.
5. **Rodar:** ⌘R. Clique em **Start**.
   - O macOS vai pedir permissão de **Gravação de Tela**: Ajustes do Sistema → Privacidade e Segurança → **Gravação de Tela e Áudio do Sistema** → ative `SecondScreenMac`.
   - **Feche o app e rode de novo** (a permissão só vale depois de reiniciar o app).
   - Se aparecer aviso de firewall ou de "rede local", clique em **Permitir**.
   - A janela mostra o IP do Mac, por exemplo `192.168.0.10 (en0)`.

---

## 4. Criar o app Android (Android Studio)

1. **New Project → Empty Views Activity → Next**
   - Name: `SecondScreenAndroid`
   - Package name: `com.diego.secondscreen`
   - Save location: `second-screen/android/SecondScreenAndroid`
   - Language: **Kotlin** · Minimum SDK: **API 26** · Build configuration language: **Kotlin DSL**
2. **Código:** em `app/src/main/java/com/diego/secondscreen/`:
   - Substitua todo o conteúdo do `MainActivity.kt` pelo arquivo `starter-code/android/MainActivity.kt`.
   - Copie o `ScreenStreamClient.kt` para a mesma pasta.
   - O `activity_main.xml` fica sem uso (a tela é montada pelo código). Pode deixar.
3. **Manifest** (`app/src/main/AndroidManifest.xml`):
   - Acima da tag `<application>`:
     ```xml
     <uses-permission android:name="android.permission.INTERNET" />
     ```
   - Dentro da tag `<activity android:name=".MainActivity" ...>`, adicione:
     ```xml
     android:screenOrientation="sensorLandscape"
     android:configChanges="orientation|screenSize|screenLayout|keyboardHidden"
     ```
4. **Rodar:** com o celular no cabo, selecione-o no topo do Android Studio e clique em ▶ Run.

---

## 5. Testar o passo 1 (espelhamento)

1. Mac e celular na **mesma rede Wi-Fi**. Funciona sem internet: pode usar o roteador Wi-Fi do celular com os dados móveis desligados.
2. No Mac: **Start**.
3. No celular: digite o IP que aparece no app do Mac e toque em **Connect**.
4. **Mexa o mouse no Mac.** O ScreenCaptureKit só envia imagem quando algo muda na tela.
5. Toque na imagem do celular para mostrar ou esconder o painel.

✅ Se a tela do Mac apareceu no celular, o núcleo do projeto está pronto.

### Problemas comuns
| Sintoma | Causa provável |
|---|---|
| "No display found" | Falta a permissão de Gravação de Tela, ou o app não foi reiniciado depois de dar a permissão |
| Celular fica em "Connecting…" | IP errado, redes diferentes, firewall do Mac, ou a rede do trabalho isola os aparelhos (teste com o roteador Wi-Fi do celular) |
| "Connected. Waiting for video…" e nada aparece | Mexa o mouse no Mac. Se continuar, veja o Logcat no Android Studio (filtro: `secondscreen`) |
| Imagem com blocos ou borrões | Rede fraca. Ele se recupera sozinho no próximo key frame (no máximo 2 s) |
| Erro ao compilar no Xcode sobre "actor", "Sendable" ou "MainActor" | Confira o item 3 da seção 3 (nonisolated + Swift 5) |

---

## 6. Trabalhar com o Claude Code

O arquivo **`CLAUDE.md`** explica o projeto para o Claude Code: arquitetura, protocolo, regras de código em inglês, comandos de build e roadmap. Ele lê esse arquivo sozinho.

```bash
cd ~/Projects/second-screen
claude
```

**Prompts para começar** (pode escrever em português):
- `Leia o CLAUDE.md e o código e me explique o fluxo de um frame, do Mac até a tela do celular.`
- `Compile o app Android com o gradlew e corrija os erros, explicando cada um.`
- `Compile o app Mac com xcodebuild e me diga se tem algum warning importante.`
- `Vamos fazer o passo 2 do roadmap: medir a latência. Me proponha um plano antes de mudar o código.`

**Boas práticas:**
- Faça um **commit depois de cada passo** que funcionar: `git add . && git commit -m "..."`. Se algo quebrar, dá para voltar.
- Peça **um passo do roadmap por vez** e teste antes de seguir.
- Peça para ele **explicar** o que mudou, não só mudar.
- Erros do Xcode ou do Logcat: cole o texto direto no Claude Code.

---

## 7. Próximos passos (roadmap)

1. ✅ Espelhar a tela principal (este código)
2. Medir e reduzir a latência
3. **Tela virtual**: o celular vira uma segunda tela de verdade (`CGVirtualDisplay`)
4. Descoberta automática do Mac (Bonjour), sem digitar o IP
5. Toque no celular controlando o mouse do Mac (`CGEvent`)
6. Modo USB (`adb reverse`), HEVC e resolução Retina
