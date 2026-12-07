# Lumen (working name)

An AI-native news app for iPhone that runs entirely on the phone: it pulls news from permitted feeds, groups reports of the same event, learns what you like, and explains each story in about 60 seconds, using Apple Intelligence where available and simpler on-device methods everywhere else. No servers of ours.

- Architecture: [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)
- Tracker and roadmap: [docs/TRACKER.md](docs/TRACKER.md)
- Accounts, credentials, licences: [docs/EXTERNAL_DEPENDENCIES.md](docs/EXTERNAL_DEPENDENCIES.md)
- Design system: [docs/DESIGN_SYSTEM.md](docs/DESIGN_SYSTEM.md)

## Build (on a Mac with Xcode 27.1+)
```
cd ios/LumenKit && swift test          # core logic
brew install xcodegen && cd ios && xcodegen && open Lumen.xcodeproj
python3 scripts/gen_tokens.py          # after editing design/tokens.json
```
Set your Team ID and bundle prefix in `ios/project.yml` first.

## Layout
```
design/            tokens.json (single source of truth)
docs/              architecture, tracker, dependencies, design system
ios/LumenKit/      Swift package: LumenCore (logic, tested) + LumenDesign (generated tokens)
ios/App/           SwiftUI app (Features/, Platform/, Design/, Resources/feed_catalogue.json)
ios/Widgets/       WidgetKit extension
optional-server/   parked Supabase schema (not used by the app)
scripts/           token generator + contrast gate
```

Fail-safes (crash loops, corruption, offline, AI failures, unsafe links): see [docs/FAIL_SAFES.md](docs/FAIL_SAFES.md).

## Copyright

Copyright (c) 2026 the Last Line project owner. All rights reserved. This repository is public so its builds and tests run on GitHub Actions; no licence is granted to copy, modify or redistribute the code, brand or assets.
