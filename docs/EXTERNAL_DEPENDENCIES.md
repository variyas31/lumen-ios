# Credentials, accounts and licences register

Nothing in this repository fakes an integration. Items below are required before the feature can work for real users.

## Accounts you need

| Item | Needed for | Cost | Status |
|---|---|---|---|
| Apple Developer Program (individual or organisation) | Device builds, TestFlight, App Store, App Group, background tasks, StoreKit products | US$99/yr | **Required, not set up** |
| Team ID in `ios/project.yml` (`DEVELOPMENT_TEAM`) and real bundle id prefix (replace `app.lumen`) | Signing | – | **Required** |
| App Group `group.<your-prefix>.lumen` | Widgets read the app's headlines | – | Create in developer portal |
| A Mac with Xcode 27.1+ | Building the app; iPhone Duo APIs | – | Required (cannot build iOS apps on Linux/Windows) |
| GitHub repository | Version control + CI (`.github/workflows/ci.yml` uses macOS runners) | Free for public; macOS minutes billed on private | Not attached to this project yet |
| App Store Connect: subscription group + monthly/annual products | Premium | Apple commission 15-30 % | Phase 4 |

No API keys are embedded anywhere in the app, and none are needed for the v1 news + AI features.

## Publisher permissions (App Store guideline 5.2.2 requires permission per outlet, provable on request)

Catalogue status lives in `ios/App/Resources/feed_catalogue.json`:

| Source | Status | Basis | Action |
|---|---|---|---|
| Federal Reserve Board, NASA | `verified` | US federal government works are public domain (verify each page's disclaimer; NASA logos/insignia are restricted) | Keep evidence links |
| GOV.UK | `verified` | Open Government Licence v3.0 (attribution required, shown in catalogue) | Keep attribution text |
| Bank of England, Reserve Bank of Australia, ECB | `needsLegalReview` | Own copyright terms that generally permit reproduction with attribution; commercial-app reuse not confirmed | Read terms, email for written OK |
| BBC, Guardian, ABC (AU), CBC, DW | `userAddOnly` | Feed terms restrict commercial reuse; Guardian has a commercial Open Platform licence; CBC has a partner RSS programme | Send permission requests covering headline, photo, ≤ 60-word summary and link |
| Reuters, AP, CNN, ANI | Excluded | No usable public feeds or terms prohibit | Commercial wire licences only (expensive) |

User-added feeds (paste a URL or import OPML) are the route for everything else, the same posture as established RSS reader apps. On-device summaries of user-added feeds are a personal reading aid; still show the outlet, link prominently, and never show the full article text.

Feed URLs could not be reached from the build sandbox (network proxy); re-verify every URL before release.

## Images

Photos only from feeds whose permission covers images (`displayImages`), loaded from the publisher's URL, credited on the photo. No AI-generated imagery of real events, ever. Cluster fallback: if one outlet's image is permitted, it can illustrate the story with its own credit.

## Market data (Finance tab)

| Option | Verdict |
|---|---|
| Yahoo Finance | **Not usable.** Official API shut in 2017; the endpoints people use are internal/unofficial and Yahoo's terms prohibit commercial scraping/redistribution. |
| Commercial vendors (Twelve Data Pro ~$229/mo with commercial display; Intrinio delayed ~$400/mo; Polygon/Massive business tiers far higher) | Licensed, but issue a secret key per customer. A key inside the app binary can be extracted, which breaks the vendor's terms. Doing this properly needs a token-issuing server, which conflicts with "no servers of ours". |
| User brings their own key (e.g. a personal free-tier key from a provider that allows personal use) | Works fully locally, key stored in Keychain, sent only to that provider. Niche: suits finance enthusiasts. |
| Free official data: central bank policy rates, ECB euro reference FX rates, US Treasury yields | Permitted with attribution, no keys, enough for a "macro dashboard" next to economy stories. |

Recommendation for v1: Finance tab = business/economy stories + ticker linking (`TickerLinker`) + official macro data; live quotes behind "bring your own key". Revisit a licensed feed if the product owner accepts one minimal token server.

## Things that need a lawyer, not code

GDPR/UK GDPR, Australian Privacy Act, India DPDP Act, US state laws: the local-first design minimises personal data processing, but privacy policy, App Store privacy labels and age rating still need review. Trademark search for the final name.
