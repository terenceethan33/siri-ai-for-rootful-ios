# SiriAI (Rootful `iphoneos-arm` | iOS 15.0.0 – 16.0.0)

An open-source **rootful** (`iphoneos-arm`) iOS jailbreak tweak that always routes Siri queries to the Google Gemini API, configurable in **Settings → SiriAI**.

## Compatibility
- **Architecture:** `iphoneos-arm` (Rootful: palera1n rootful, checkra1n, meowbrek2, unc0ver)
- **iOS Versions:** `15.0.0` through `16.0.0` (including **15.8.5 – 15.8.8**)

## Features
- **Always Ask Gemini:** Toggle in Settings to route all Siri queries to Gemini.
- **Gemini Model Library:** Includes all Gemini models with **(Paid)** tags for paid-tier models, and automatically **blocks any model below `gemini-3.5-flash-lite`**.
- **Voice + Banner Output:** Speaks Gemini's reply via `AVSpeechSynthesizer` and shows a copyable alert.
- **Automated Rootful `.deb` Builds:** Includes `.github/workflows/build.yml` to compile `com.terenceethan33.siriai_1.0.0_iphoneos-arm.deb` via GitHub Actions.

## Build Manually (Theos)
```bash
make clean package FINALPACKAGE=1
```

## License
MIT
