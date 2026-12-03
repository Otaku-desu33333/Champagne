# Direct Steam install check

The app build is ready for a Mac end-to-end check. This uses the user's Steam
account only in Champagne's SteamCMD prompts and, if the game requires it, in
the managed Windows Steam client at first launch. Do not share passwords or
Steam Guard codes in diagnostics.

1. Select the `ChampagneAppOnly` Xcode scheme and run Champagne.
2. In Discover, choose a small Windows game already owned by the test account
   and select **Install in Champagne**.
3. Enter the Steam account name in Champagne. Enter the password or
   authenticator code only in Champagne's secure prompt.
4. Confirm Champagne creates the managed game environment and Steam client
   without opening a setup wizard. Apple silicon also needs Rosetta 2 installed
   for Valve's macOS SteamCMD download service.
5. Confirm Champagne shows a direct download progress bar while Steam's Windows
   client download UI stays closed. Stop if the account cannot install the game;
   do not approve a purchase.
6. Quit and reopen Champagne during a download. Select the same game again and
   check that SteamCMD resumes the partial files rather than starting over.
7. After download completion, confirm the game appears in Champagne's library.
   Launch it and check whether the managed Steam client asks for sign-in or
   downloads the game data again.
8. Restart Champagne and confirm the installed game remains in the library.

Record the failed step and the visible message. Redact Steam account names and
any codes from screenshots before sharing them.

## Additional compatibility candidate: Warframe

Keep Warframe as a separate, later test case. It is free and appears in the
Steam catalog, but it is a much larger install than the first smoke test: the
publisher currently lists Windows as the supported desktop OS and 75 GB of
storage. Digital Extremes also offers its own Windows installer.

WarZag is an unofficial community Mac app, not Digital Extremes' launcher. Its
README describes a separate Apple silicon/macOS 15+ engine using Wine, FEX, and
DXMT, then installing Warframe through Digital Extremes' installer. It can use
the Mac Steam app for sign-in or a Warframe account. That is a distinct setup
from Champagne's current bundled Wine 11.0 runtime, so success in WarZag does
not establish that Warframe works in Champagne.

When Champagne is ready for this larger case, record the install source and
test the relevant route independently:

1. **Publisher route:** Install through Digital Extremes' Windows installer
   inside Champagne. Check account sign-in, launcher patching, game launch, and
   a later update. This matches WarZag's game-install route and exercises
   Champagne's official-publisher installer support.
2. **Steam route:** If using Warframe's Steam listing, test that install and
   its Steam-to-Warframe account behavior separately. Passing the publisher
   route does not validate SteamCMD's depot download or Steam integration.

Wait until the small owned Steam game above has passed before spending the
time and disk space on Warframe. The publisher lists 75 GB; WarZag recommends
80 GB free.

References: [Digital Extremes' Warframe download page](https://www.warframe.com/en/download),
[WarZag's README](https://github.com/MAlMazrou/warzag#readme).
