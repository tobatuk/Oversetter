# Oversetter – prosjektnotater for Claude

iPhone-app som oversetter mellom norsk og bengali (også hindi, urdu, farsi, dansk,
svensk, tysk, engelsk) **helt lokalt på telefonen**. Privat hobbyprosjekt, skal ikke i
App Store (NLLB er CC-BY-NC-4.0).

## Om brukeren

- Skriv til brukeren på **norsk**, enkelt og konkret. Brukeren er ikke utvikler og er ny
  i Xcode og Terminal: gi eksakte menyvalg, hurtigtaster og kommandoer å lime inn.
- Når brukeren sier «fikk en feil» uten å lime den inn: be om teksten, ikke gjett.
- Mac med Apple Silicon, **Xcode 27.2**, system-Python 3.9.6 (fungerer).
- Testtelefon: **iPhone XR** (3 GB minne), iOS 17, skal oppdateres til **iOS 18.7.12**.
- **Gratis Apple-ID (Personal Team)**: appen må installeres på nytt hver 7. dag.
  Lokalt Team-ID i prosjektfilen: `DEVELOPMENT_TEAM = 73QWLD48DH` (ikke committet).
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
| `Oversetter.entitlements` | Increased Memory Limit + Extended Virtual Addressing |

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
- **Ikke** verifisert: at appen faktisk oversetter på telefon, ytelse, Whisper på XR, Siri.

## Historikk – problemer som er løst

1. `tokenizer.json har ukjent format` – ekte NLLB-tokenizer er BPE, ikke Unigram. Løst i `NLLBTokenizer.swift`.
2. Swift 6-advarsel om `Sendable` på `Language` – lagt til i selve deklarasjonen.
3. `Unable to mmap file …/NLLBEncoder.mlmodelc/weights/weight.bin` på iPhone XR
   (encoder 416 MB + decoder 467 MB). Tiltak: minne-entitlements lagt til, og `--bits 4` laget.
4. Kvantisering ga `invalid value encountered in divide` pga. rader med bare null (`<pad>`-embedding,
   posisjonsrad for pad). `fix_zero_rows()` i konverteringsskriptet.

## Status og neste steg (per 28. november 2026)

1. Brukeren oppdaterer iPhone XR til iOS 18 og kjører `./scripts/convert_nllb.sh --bits 4`.
   Sjekk testoversettelsene skriptet skriver ut til slutt (kvaliteten skal være nær 8 bit).
2. `⇧⌘K`, så `▶` i Xcode. Etter iOS-oppdatering kopierer Xcode «OS library symbols» på nytt (minutter).
3. Hvis entitlements gir signeringsfeil med Personal Team: fjern
   `extended-virtual-addressing` først, deretter evt. `increased-memory-limit`.
4. Hvis mmap fortsatt feiler med 4 bit: vurder å legge embedding-oppslaget utenfor Core ML
   (embeddingen på 256k×1024 ligger i begge modellene) eller `computeUnits = .cpuAndNeuralEngine`.
5. Deretter: test tale (Whisper). På XR kan `openai_whisper-base` være nødvendig
   (`SpeechRecognizer.modelName`).
6. Mulige forbedringer: KV-cache i decoderen (raskere), lagre tokenizeren i et kompakt format
   (32 MB JSON tar tid og minne å lese på XR).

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
- Commit-meldinger og kodekommentarer er på norsk.
