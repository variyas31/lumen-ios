# Run Lumen on your own iPhone with a free Apple ID

No paid Apple Developer Program needed. Xcode signs the app with a free **Personal Team**.

## What you need
- A Mac with **Xcode 27.1 or later** (needed for the iPhone Duo hinge APIs; the rest works with any Xcode that has the iOS 26 SDK).
- Your iPhone on **iOS 26 or later** and a USB-C cable (or the same Wi-Fi after the first run).
- For AI summaries and Ask: an iPhone with Apple Intelligence (iPhone 15 Pro or newer, including iPhone Duo) with Apple Intelligence switched on in the iPhone's Settings. Other iPhones still run the full app with simpler, non-AI summaries.
- Homebrew (to install XcodeGen): https://brew.sh

## One-time setup (about 10 minutes)
1. **Get the code.** Unzip `lumen-phase1.zip` (or clone the repo once it is on GitHub).
2. **Set a unique bundle prefix.** Open `ios/project.yml` and change `LUMEN_BUNDLE_PREFIX: com.yourname` to something only you use, e.g. `com.variyas`. Free accounts can't reuse an identifier someone else registered.
3. **Generate the Xcode project.**
   ```
   brew install xcodegen
   cd ios
   xcodegen
   open Lumen.xcodeproj
   ```
4. **Add your Apple ID to Xcode.** Xcode > Settings > Accounts > + > Apple ID. It appears as "Your Name (Personal Team)".
5. **Pick the team.** In the project navigator select **Lumen** > target **Lumen** > Signing & Capabilities > Team: *Your Name (Personal Team)*. Repeat for the target **LumenWidgets**. Leave "Automatically manage signing" on.
6. **Turn on Developer Mode on the iPhone.** Connect the iPhone, then on the phone: Settings > Privacy & Security > Developer Mode > On, and restart when asked. (It only appears after the phone has been connected to Xcode once.)
7. **Run.** In Xcode's toolbar choose the scheme **Lumen** and your iPhone as the destination, then press ⌘R.
8. **Trust yourself on the phone** the first time: Settings > General > VPN & Device Management > your Apple ID > Trust. Then open Lumen.

## What's different in the free build
The **Lumen** scheme uses the `DebugFree` configuration, which signs without capabilities a Personal Team may not be allowed (App Groups, iCloud, push). Everything below still works:

| Feature | Free Apple ID | Paid program |
|---|---|---|
| News fetching, clustering, ranking, learning | ✅ | ✅ |
| Apple Intelligence summaries, Evidence Mode, Ask AI | ✅ (on supported iPhones) | ✅ |
| Catch Me Up, timelines, What Changed?, News DNA | ✅ | ✅ |
| iPhone Duo folded / unfolded / tabletop / book layouts | ✅ | ✅ |
| Background refresh + local notifications | ✅ | ✅ |
| Siri / Shortcuts "Catch me up" (App Intents) | ✅ | ✅ |
| Home and Lock Screen widgets | ✅ top stories, fetched by the widget itself from verified sources, **not personalised** | ✅ personalised (shared from the app via App Group) |
| iCloud sync | ❌ | ✅ (Phase 4) |
| Real subscription purchases | ❌ (testable with a local StoreKit file in Xcode) | ✅ |
| TestFlight / App Store | ❌ | ✅ |

Use the **Lumen (Paid account)** scheme later, after joining the program.

## Free-account limits to know
- **The app stops opening after 7 days.** Free provisioning profiles expire after a week. Plug in the phone and press ⌘R again to re-sign; your data stays.
- **3 apps max.** A device can hold at most 3 apps signed with a free account at once.
- **App ID quota.** Free accounts can register only a small number of new App IDs per week (Lumen uses 2: the app and the widget). If Xcode says you've hit the limit, wait or reuse your existing bundle prefix rather than changing it.
- Can't distribute to anyone else's phone.

## If something goes wrong
| Message | Fix |
|---|---|
| "Failed to register bundle identifier" | Change `LUMEN_BUNDLE_PREFIX` to something unique, run `xcodegen` again |
| "Personal development teams do not support the … capability" | You're on the paid scheme. Switch the scheme to **Lumen** (free) |
| "Untrusted Developer" on the phone | Step 8 above |
| "Developer Mode disabled" | Step 6 above |
| App stops launching after a week | Re-run from Xcode (7-day limit) |
| Build errors in `Features/Adaptive.swift` about `onHingeChange` / `reservedRegions` | Your Xcode is older than 27.1. Update Xcode. As a stopgap, delete the `if #available(iOS 27.1, *)` branch in that file. |

This code hasn't been compiled yet: the build environment couldn't download Swift. Expect a few compile errors on the first build. Paste them into this thread and I'll fix them.
