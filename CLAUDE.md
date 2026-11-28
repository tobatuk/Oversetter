# Oversetter – prosjektnotater for Claude

iPhone-app som oversetter mellom norsk og bengali (også hindi, urdu, farsi, dansk,
svensk, tysk, fransk, spansk, engelsk) **helt lokalt på telefonen**. Privat hobbyprosjekt, skal ikke i
App Store (NLLB er CC-BY-NC-4.0).

## Om brukeren

- Skriv til brukeren på **norsk**, enkelt og konkret. Brukeren er ikke utvikler og er ny
  i Xcode og Terminal: gi eksakte menyvalg, hurtigtaster og kommandoer å lime inn.
- Når brukeren sier «fikk en feil» uten å lime den inn: be om teksten, ikke gjett.
- Mac med Apple Silicon, **Xcode 27.2**, system-Python 3.9.6 (fungerer).
- Testtelefon: **iPhone XR** (3 GB minne), iOS 17, skal oppdateres til **iOS 18.7.12**.
- **Gratis Apple-ID (Personal Team)**: appen må installeres på nytt hver 7. dag.
  Lokalt Team-ID i prosjektfilen: `DEVELOPMENT_TEAM` (settes lokalt i Xcode) (ikke committet).
- GitHub: `tobatuk/oversetter`, gren `main`. Lokal mappe: `~/Documents/Oversetter`.

## Arkitektur

```
mikrofon → WhisperKit → tekst → NLLBTokenizer → NLLBEncoder → NLLBDecoder (løkke) → tekst → AVSpeechSynthesizer
```

| Fil | Innhold |
|---|---|
| `Oversetter/Language.swift` | Språkliste med koder for NLLB (`nob_Latn`, `ben_Beng` …), Whisper og talesyntese |
| `Oversetter/NLLBTokenizer.swift` | Tokenizer i ren Swift. NLLB bruker **BPE** (vocab-ordbok + 514k merges); Unigram finnes som reserve |
| `Oversetter/NLLBTranslator.swift` | `actor`. Laster Core ML-modellene, kjører encoder én gang, decoder grådig ett token om gangen |
| `Oversetter/SpeechRecognizer.swift` | Opptak (16 kHz mono WAV) + WhisperKit (`openai_whisper-small`, lastes ned første gang) |
| `Oversetter/Speaker.swift` | Opplesning |
| `Oversetter/TranslateIntents.swift` | Siri/Snarveier (App Intents) |
| `Oversetter/TranslationViewModel.swift`, `ContentView.swift` | SwiftUI |
| `scripts/convert_nllb.py` / `.sh` | Konverterer `facebook/nllb-200-distilled-600M` til Core ML |
| `Oversetter.entitlements` | Increased Memory Limit (Extended Virtual Addressing støttes ikke av Personal Team) |

Xcode-prosjektet bruker `PBXFileSystemSynchronizedRootGroup`: alle filer i `Oversetter/`
blir automatisk med i appen. WhisperKit er en SPM-avhengighet (`>= 1.1.1`).

### Kontrakt mellom Python-konverteringen og Swift (må holdes i synk)

- Fast lengde `MAX_TOKENS = 128` (`NLLBTranslator.maxTokens`).
- **NLLBEncoder**: `input_ids` [1,128] int32, `attention_mask` [1,128] int32 → `encoder_hidden_states` [1,128,1024].
- **NLLBDecoder**: `decoder_input_ids` [1,128] int32, `encoder_hidden_states` [1,128,1024],
  `encoder_attention_mask` [1,128] int32, `position` [1] int32 → `logits` [1,1,256206].
  Ingen KV-cache: hele sekvensen regnes på nytt hvert steg.
- Kilde: `[kildespråk] tokens </s>`, padding med `<pad>`=1. Decoder starter med `</s> [målspråk]`.
- Spesial-id-er: `<s>`=0, `<pad>`=1, `</s>`=2, `<unk>`=3. `pad/bos/unk` maskeres bort i argmax.

Modellfilene (`Oversetter/Models/*.mlpackage`, `tokenizer.json`) er i `.gitignore`.
De lages med `./scripts/convert_nllb.sh` (8 bit, iOS 17, ca. 900 MB) eller
`./scripts/convert_nllb.sh --bits 4` (int4 per blokk à 32, **krever iOS 18**, ca. 450 MB).

## Det som er verifisert

- Konvertering med ekte NLLB på brukerens Mac (8 bit) ga riktige testoversettelser
  (nob→ben, ben→nob, nob→hin).
- Swift-tokenizerens algoritme (portert til Python) gir **identiske** token-id-er som
  Hugging Face `tokenizers` på brukerens ekte `tokenizer.json`, 15 setninger på 7 språk.
- Den grådige dekodingsløkken gir samme resultat som Hugging Face `generate` (testet på liten modell).
- 4-bit-konverteringen kjører gjennom og gir spec-versjon 9 (iOS 18) med riktige inn/ut-navn.
- **Appen oversetter på iPad Pro (M1/M2) med 8-bit-modellene**, 28. nov. 2026: nob→ben ga riktige setninger
  («হ্যালো, আপনি কেমন আছেন?», «আমি সন্ধ্যায় বই পড়তে পছন্দ করি।»).
- **Tale virker på iPad**: Whisper large-v3 turbo, «Hvor ligger togstasjonen?» → «ট্রেন স্টেশন কোথায়?».
  Første nedlasting hang seg én gang (0 % CPU/nett); etter omstart med fremdriftsvisning gikk det.
- **Fart på iPad**: kort setning oversettes på **0,7 s** (8 bit, uten KV-cache) når modellene er lastet.
  Første gang etter installasjon tok ca. 58 s fordi tiden inkluderte modell-lasting (rettet: klokka starter
  etter `load()`, og `NLLBTranslator.loadTask` hindrer dobbel lasting ved actor-reentrancy).
- **Oppstart på iPad** (8 bit, etter ny installasjon): tokenizer 1,8 s, encoder 15 s, decoder 21 s,
  totalt 38,5 s, begge med `.all`. Minnebruk ca. 1 GB (ledig 8168 → 7142 MB).
- **Talesyntese på iPadOS**: bengali-stemme finnes; **persisk og urdu finnes ikke**. Høyttalerknappen
  skjules og automatisk opplesning hoppes over når stemme mangler (`TranslationViewModel.canSpeakTarget`).
- Første prediksjon etter installasjon tar ca. 50 s (Core ML-klargjøring); appen varmer opp med «Hei» i `loadModels()`.
- **Ikke** verifisert: Siri, appen på iPhone XR, oppstartstid når appen åpnes fra hjemskjermen.

## Historikk – problemer som er løst

1. `tokenizer.json har ukjent format` – ekte NLLB-tokenizer er BPE, ikke Unigram. Løst i `NLLBTokenizer.swift`.
2. Swift 6-advarsel om `Sendable` på `Language` – lagt til i selve deklarasjonen.
3. `Unable to mmap file …/NLLBEncoder.mlmodelc/weights/weight.bin` på iPhone XR
   (encoder 416 MB + decoder 467 MB). Tiltak: minne-entitlements lagt til, og `--bits 4` laget.
4. Kvantisering ga `invalid value encountered in divide` pga. rader med bare null (`<pad>`-embedding,
   posisjonsrad for pad). `fix_zero_rows()` i konverteringsskriptet.

## Status og neste steg (per 28. november 2026)

**iPhone XR er lagt til side.** Med 4 bit lastet tokenizer og encoder, men decoderen feilet med
`Failed to build the model execution plan … error code: -4` på alle `computeUnits` (også `.cpuOnly`).
Appen hadde bare ca. 1,8 GB ledig minne (`os_proc_available_memory`). Trolig for lite minne:
embeddingen 256206×1024 ligger i begge modellene (i decoderen brukt både som oppslag og som `lm_head`).

**Neste enhet: iPad Pro M1 eller M2** (8/16 GB). Tilrettelagt:
- `TARGETED_DEVICE_FAMILY = "1,2"` (iPhone + iPad), innholdet begrenset til 720 pt bredde på iPad.
- Deployment target iOS 18.0. Whisper-modell velges etter minne (`SpeechRecognizer.modelName`):
  ≥ 5,5 GB → `openai_whisper-large-v3-v20240930_turbo_632MB`, ellers `openai_whisper-small`.
- `NLLBTranslator.loadModel` prøver `.all` → `.cpuAndNeuralEngine` → `.cpuOnly` og logger
  `[Oversetter] …` med tid og ledig minne. Feilmeldinger i appen kan kopieres.

Steg for iPad:
1. Lag 8-bit-modeller (bedre kvalitet enn 4 bit, ok på iPad): `./scripts/convert_nllb.sh`.
2. Utviklermodus på iPad (dukker opp etter første tilkobling), velg iPaden som mål i Xcode, `⌘R`.
3. Test oversettelse, så tale (Whisper lastes ned første gang, ca. 630 MB).

Hvis XR skal prøves igjen: slå sammen encoder og decoder til én multifunction-modell (iOS 18) så
embeddingen deles, eller legg embedding/`lm_head` utenfor Core ML. KV-cache i decoderen og kompakt
tokenizer-format er fortsatt mulige forbedringer.

## Nyttig å vite

- **Xcode 27** har ikke lenger «Window → Devices and Simulators»; det heter **Device Hub**
  (egen app, finnes via Spotlight). Telefonen må være **ulåst** når Xcode klargjør den
  (feil 12040 / «device was still locked»).
- Utviklermodus på iPhonen dukker først opp etter at telefonen er koblet til Xcode én gang.
- Konsollmeldinger som «Unable to list voice folder» og `#FactoryInstall` er støy fra iOS.
- Den lokale mappen kan ha filer som er endret direkte (identiske med `origin/main`) i tillegg til
  `DEVELOPMENT_TEAM` i `project.pbxproj`. Sjekk `git status` / `git diff` før `git pull`, og
  bevar `DEVELOPMENT_TEAM`.
- Ikke commit modellfiler eller `.venv/`.
- Commit-meldinger og kodekommentarer er på norsk. **Appens brukergrensesnitt er på engelsk**
  (knapper, meldinger, Siri-fraser, mikrofontekst); loggmeldinger `[Oversetter]` er på norsk.
