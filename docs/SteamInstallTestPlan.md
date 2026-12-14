# Launcher support and validation plan

## Development order

1. Silver Palace's standalone launcher.
2. YAAGL titles.
3. Warframe through WarZag.
4. Audit remaining catalog entries for other launcher exceptions.
5. Steam acquisition and Steam-based titles.

Installing a launcher is not evidence that its games work. Keep each game's
download, update, sign-in, first launch, and stable play session as separate
checks; leave compatibility unrated until a real session succeeds.

## What “one place” means for launcher games

Current Champagne buttons acquire and verify the official Silver Palace,
YAAGL, and WarZag packages. Silver Palace runs its publisher installer in
Champagne's managed environment. YAAGL and WarZag are installed under
Champagne's managed Applications folder, then their own app windows handle
game sign-in, download, and updates. This is managed acquisition, not yet a
single in-app game installer.

The target is a Champagne-owned launcher provider for each integration: one
in-app progress/cancel/status path, game files in Champagne-managed storage,
and direct launch from Champagne's Library. Keep official sign-in, EULA, and
macOS security prompts under user control. YAAGL's repository is MIT licensed,
so its source can be adapted with attribution; it does not publish a separate
SDK, so this requires extracting or porting its install/runtime behavior rather
than embedding its app window. WarZag is GPL-3.0 and Champagne is GPL-3.0, so
its source can be adapted within Champagne while retaining its third-party
notices and source obligations. Its native runtime and Steam bridge are a
larger integration than simply adding the Swift files to the target.

## Remaining catalog exceptions (11 December 2026)

The local database has 84 entries. The 14 entries without a usable Steam ID or
with a non-Steam store label were reviewed. These are triage outcomes, not
compatibility claims:

- **Use the Steam route in the later Steam phase:** Diablo IV (2344520; still
  requires a Battle.net account), Trackmania (2020) (2225070; requires a
  Ubisoft account), Trackmania Nations Forever (11020), and Zuma Deluxe (3330).
  Zuma's old Mac version is limited to OS X 10.3.9–10.6 and is not compatible
  with 10.7 or later, so the Windows build is the relevant current route.
- **Keep out of the Windows/Wine catalog because a native Mac build exists:**
  CONTROL Ultimate Edition (870780), Divinity: Original Sin 2 (435150), and
  HITMAN World of Assassination (1659040). This follows the existing Cyberpunk
  exclusion. HITMAN and CONTROL list Apple-processor macOS requirements.
- **Check before choosing a route:** The Witcher 2 (20920) lists an Apple
  silicon macOS build but only macOS 11–13; confirm current-OS viability before
  keeping its GOG/Wine entry. Futureport 82 has a mismatch: the database labels
  it Steam but has no app ID, while the official release repository now has a
  Mac launcher. Verify a Steam listing and the official Mac package before
  changing its source.
- **Not a normal game install:** PlayStation Plus PC App is a streaming client;
  Thunderstore Mod Manager is a utility. Keep these out of the game catalog.
- **Do not offer a Wine install:** Fortnite's Easy Anti-Cheat and VALORANT's
  Vanguard are already marked unsupported. Turtle WoW is a community/private
  server without a publisher or Steam route; handle it as a separate exception.

ANANTA's PC client is not public yet. Its card now says **Coming soon** inside
Champagne instead of sending the user to an external publisher page.

## Priority release targets

These are the active Champagne game targets. Both Discover cards are marked
**Not tested in Champagne** until a real install and launch have been checked.

### Silver Palace — pre-download 11 December, global release 14 December 2026

The PC pre-download is available from Elementa. Champagne now requests the
launcher installer from the official Elementa download endpoint, checks that
the HTTPS redirect remains on an Elementa domain and that the response is a
Silver Palace Windows executable, then runs it in Champagne's managed game
environment. This removes the publisher-page and manual-download steps.

This installs the publisher launcher. Account sign-in and pressing its
pre-download control remain interactive launcher steps; installing the
launcher is not evidence that game files have downloaded or that the game
runs. Track those stages separately. Do not use mirrors or unrelated launchers.

Before signing into the game, review the current public-build rules. Elementa's
published fair-game statement is written for a test and prohibits software
that can simulate or modify the operating environment during that test. That
statement alone does not establish the rules for the public client or prove
Wine is allowed; check the live terms and launch guidance before playing.

If the current rules allow the attempt:

1. Click **Install from publisher** on Silver Palace's Discover card. Confirm
   Champagne downloads the official Elementa installer and runs it in the
   managed game environment.
2. Sign in to the publisher launcher and start pre-download there.
3. Record whether the launcher downloads game data, updates, signs in, and
   starts the game. Record those steps separately.
4. Keep the compatibility label unrated until the game reaches a stable,
   playable session. Note graphics, input, crashes, and later updates.

#### 14 December startup findings

- The official launcher completed installation and started the game executable.
  Stock Champagne Wine 11.0 and Gcenx Wine 11.23 both failed the standalone
  register NOP probe in [check-wine-rosetta-nop.py](../scripts/check-wine-rosetta-nop.py).
- An isolated Wine 11.0 build with the
  [Rosetta register NOP fix](../runtime/patches/wine-11.0-rosetta-register-nop.patch)
  passed the probe and preserved the illegal-instruction control. It also
  eliminated the original `0xC000001D` exception on the official launch path.
- The game still exited before the title screen. The first remaining null
  write occurred inside `SilverPalaceClient-Win64-ShippingBase.dll` at RVA
  `0x1D6512E`. During the same startup, Wine reported two unregistered COM
  classes and the game loaded `ACE-Base64.dll`. These observations do not
  establish the final exit reason. The game had not loaded a Direct3D module
  in its own process by the end of the trace.
- Repeating the official launch after One-Click Repair on client 1.0.1.0
  reproduced the same module offset and the subsequent ACE library load.
  There was still no illegal-instruction exception or Direct3D initialization
  in the game process.
- A separate build of the CrossOver 26.3 Wine module failed before the probe
  because its wineserver protocol did not match Champagne's runtime
  (`version mismatch 930/1809`). Compare complete matching runtimes. Do not
  install that module into Champagne's runtime.
- A complete experimental CrossOver 26.3 Wine build with the register NOP fix
  passed the standalone probe, reached the publisher over HTTPS, and created
  Direct3D 11 and 12 devices in separate smoke checks. In a temporary copy of the
  installed game environment, the official launcher started the client, which
  loaded ACE and DXGI and remained running beyond the earlier exit. The trace
  still showed null writes in the same client DLL. After more than 45 minutes
  the user confirmed that neither the title screen nor the launcher was
  visible. The game was still using CPU, so the trial was stopped as a hang.
- A standalone Win32 window and display query passed on the matching Wine
  build. Its builtin renderer failed device creation at Direct3D 11 feature
  level 11_0 and Direct3D 12 feature level 12_0. Adding Champagne's DXVK
  component made the Direct3D 11 feature level 11_0 check pass. The follow-up
  trial used that renderer and a Direct3D 11 preference in the disposable
  game copy. The publisher launcher loaded DXVK, but the game process only
  loaded DXGI and Wine's Vulkan bridge, with no Direct3D 11 or 12 module
  observed. A macOS process sample repeatedly showed the busy game thread
  in Wine's syscall dispatcher. The sample did not identify the dispatched
  operation, so it does not justify changing how Wine handles any particular
  request.
- A call-name trace subsequently identified the busy game thread polling
  `NtQueryDirectoryObject` roughly 75,000 times per second. The calls
  returned. A standalone object-directory probe passed on both tested Wine
  builds, including short-buffer handling, cursor advancement, and the end
  of enumeration. The follow-up diagnostic samples the status, input index,
  and number of entries returned by the existing implementation. It does
  not change the return values or log object names and handles.
- The sampled game run showed a 1,024-byte single-entry query returning
  success while repeatedly restarting at index zero. The restart argument's
  low byte was zero, with nonzero upper bits. Disassembly confirmed that
  the native Wine build tested the whole 32-bit register. The
  [BOOLEAN ABI patch](../runtime/patches/wine-crossover-26.3-directory-query-boolean-abi.patch)
  forces byte loads for both flags. The standalone
  [ABI probe](../scripts/wine-object-directory-abi-probe.c) reproduced the
  cursor reset before the change and passed after it. The publisher launcher
  was opened on the verified patched runtime for an in-game comparison.
- The user confirmed the title screen on client 1.0.1.0 in the temporary
  game copy with the patched Champagne runtime. The game trace confirmed
  the directory cursor was advancing and Direct3D initialized. Sign-in
  then reproduced a separate fatal breakpoint in `libcef`. Chromium's
  log reported repeated GPU-process failures before its fatal error. The
  next comparison sets `r.CEFGPUAcceleration=0` in the disposable game's
  `Engine.ini` while keeping Direct3D 11 for the game and the official
  launcher for sign-in.
- Next comparison: validate the same client through the official launcher
  on a supported Windows installation. If it reaches the title screen there,
  capture the first differing startup error in Wine. Keep the publisher's
  launch path and game security checks intact.

### YAAGL game launchers

Champagne downloads the official YAAGL app package directly from GitHub, checks
the release's SHA-256 digest, installs it in `~/Applications/Champagne Launchers/YAAGL`,
and opens it from the game card. The YAAGL window remains its own app; YAAGL
owns game sign-in, game download, and updates. Champagne no longer sends the
user to the release page or asks them to move the app by hand.

Genshin, Star Rail, and Zenless Zone Zero use YAAGL's latest stable wrappers.
Honkai Impact 3rd (global) and Petit Planet use the pinned `0.4.1-alpha2`
packages because their current assets are pre-release builds. YAAGL's README
lists compatibility coverage for Genshin, Star Rail, and Zenless Zone Zero;
Honkai Impact 3rd is not on that list. Petit Planet has a rendering warning and
YAAGL recommends ARM Wine 11.22 with its Steam patch. Keep every route unrated
until its game reaches a stable session. Snowbreak is omitted because the
current YAAGL release has no Snowbreak package.

YAAGL recommends macOS Sequoia or later for its current DXMT-based builds.
Installation, sign-in, game download, update, and stable play session are
separate checks.

### ANANTA — global release 15 January 2027

NetEase announced an official PC client and a Steam version. The official PC
client is not available yet, so Champagne's card currently opens the official
publisher page instead of offering a Steam install. The Steam app (ID `4814120`)
is deferred to Phase 2. Once the official client is published, connect its
installer and validate that route before adding ANANTA's Steam route.

Do not apply a compatibility rating until ANANTA completes a real play session.
The official site has not published the Windows system requirements yet.

## Phase 2 — Gate 1: Install a Steam game through Steam in Champagne

This checks Champagne's Windows Steam client flow. Use a small Windows game
already owned by the test account. Do not buy anything for the test. Steam
sign-in and Guard codes belong in Steam's own window, never in Champagne or
diagnostics.

1. Select the `ChampagneAppOnly` Xcode scheme and run Champagne.
2. In Discover, choose a small Windows game already owned by the test account
   and select **Install via Steam**.
3. Let Champagne prepare the managed game environment and open its Windows
   Steam client. Sign in in that Steam window and follow Steam's install flow.
4. Stop if Steam says the account does not own the game; do not approve a
   purchase. Confirm Champagne's status follows Steam's app manifest while the
   Steam client handles the download.
5. Quit and reopen Champagne during a download. Record whether the Steam client
   continues or resumes its download, and whether Champagne's status catches up.
6. After download completion, confirm the game appears in Champagne's library.
   Launch it and record whether Steam updates or verifies any files first.
7. Restart Champagne and confirm the installed game remains in the library.

Record the failed step and the visible message. Redact account names and any
codes from screenshots before sharing them.

## Warframe through WarZag — third priority

WarZag remains a separate macOS app with its own game runtime and Digital
Extremes installer. Champagne's target is to own its package download and
installation, then open its native UI from the Warframe card. A successful
WarZag run does **not** test Champagne's Wine runtime or Steam client install flow.

Champagne downloads the official stable `Warzag.dmg`, checks its GitHub-published
SHA-256 digest, installs the app in `~/Applications/Champagne Launchers/WarZag`,
and opens it from the Warframe card. Champagne can also list a WarZag app already
in `/Applications` or `~/Applications`. It does not detect whether Warframe has
been installed inside WarZag or mirror Warframe's installed/update status. The
game's sign-in, EULA, download, and updates still happen in WarZag's own window;
Champagne currently installs the launcher in one click, not Warframe's game data.

WarZag requires Apple silicon, macOS 15 or later, and 80 GB free disk space.
Its project says the app is not notarized, so macOS may require a one-time
first-launch approval in **System Settings → Privacy & Security**. Champagne
does not bypass that OS gate.

1. In Champagne Discover, choose **Install WarZag** on the Warframe card.
   Confirm Champagne fetches the official DMG and opens the installed app.
2. If macOS blocks its first launch, follow the system approval prompt, then
   return to Champagne and choose **Open WarZag**.
3. In WarZag, accept Digital Extremes' EULA and install Warframe with its
   supported Steam or Warframe account route.
4. Record whether WarZag completes setup, signs in, launches the game, and
   updates it. Keep those results separate from Champagne compatibility notes.

## Optional later test: Warframe through Champagne

Champagne also offers Warframe's Steam source. This remains deferred until the
priority release targets have been checked. If resumed, record Steam's
entitlement check, Steam download, library registration, first launch,
sign-in, and a later update as separate observations.

## Publisher installer flow

Champagne now has an in-app path for a curated publisher page to download a
Windows `.exe` or `.msi`, ask before running it, and add new game shortcuts to
the shared library. **SuperTux** is the first exercise title: it is free on
Steam and also publishes official Windows `.msi` installers. Its Discover card
offers **Install from publisher** and **Install via Steam** as separate routes.
Use the publisher route to test the direct download flow without a Steam
account; use Steam only if testing the Steam sign-in and entitlement path. The
card says **Not tested in Champagne** because a working installer flow does
not establish Wine game compatibility. WarZag is a native macOS app and
intentionally uses its own route.

References: [Silver Palace fair-game statement](https://silverpalace.elementagames.com/en-us/newsDetail?id=32),
[Silver Palace official site](https://silverpalace.elementagames.com/en-us/),
[YAAGL README](https://github.com/yaagl/yet-another-anime-game-launcher),
[YAAGL releases](https://github.com/yaagl/yet-another-anime-game-launcher/releases/latest),
[YAAGL license](https://github.com/yaagl/yet-another-anime-game-launcher/blob/main/LICENSE),
[ANANTA official site](https://www.anantagame.com/),
[ANANTA PC-client announcement](https://www.gamespress.com/ANANTA-the-Highly-Anticipated-Urban-Open-World-RPG-Announces-January-1),
[WarZag README](https://github.com/MAlMazrou/warzag#readme),
[WarZag official releases](https://github.com/MAlMazrou/warzag/releases/latest),
[Futureport 82 official releases](https://github.com/futureport82/Releases/releases),
[Diablo IV on Steam](https://store.steampowered.com/app/2344520/Diablo_IV/),
[Trackmania on Steam](https://store.steampowered.com/app/2225070/Trackmania/),
[Trackmania Nations Forever on Steam](https://store.steampowered.com/app/11020/TrackMania_Nations_Forever/),
[Zuma Deluxe on Steam](https://store.steampowered.com/app/3330/Zuma_Deluxe/),
[CONTROL Ultimate Edition on Steam](https://store.steampowered.com/app/870780/CONTROL_Ultimate_Edition/),
[Divinity: Original Sin 2 on Steam](https://store.steampowered.com/app/435150/Divinity_Original_Sin_2_Definitive_Edition/),
[HITMAN World of Assassination on Steam](https://store.steampowered.com/app/1659040/HITMAN_World_of_Assassination/),
[The Witcher 2 on Steam](https://store.steampowered.com/app/20920/),
[SuperTux downloads](https://www.supertux.org/download),
[SuperTux on Steam](https://store.steampowered.com/app/1572920/SuperTux/).
