# Mac validation plan

## Priority release targets

These are the active Champagne game targets. Both Discover cards are marked
**Not tested in Champagne** until a real install and launch have been checked.

### Silver Palace — global release 14 December 2026

The official Epic listing identifies the PC release as Windows-only and free.
Champagne routes to Silver Palace's official publisher page to find a direct PC
installer. The global-launch page and download format have not yet been verified;
Epic is a separate acquisition route outside Champagne's publisher-installer
flow. Use only a Windows `.exe` or `.msi` linked by the publisher. If the
official page does not provide one, record the actual download format instead
of using a mirror or an unrelated launcher.

Before signing into the game, review the current global-launch rules. The
publisher's published test rules prohibit simulator software and tools that
modify the operating environment during that test; it is not yet clear whether
that wording applies to the public launch. Do not treat a Champagne/Wine run as
approved until the current rules answer that question.

If the current rules allow the attempt:

1. Open **Install from publisher** on Silver Palace's Discover card and confirm
   the page is the official Elementa Games site.
2. Download the linked Windows installer in Champagne, then confirm the install
   prompt runs it in Champagne's managed game environment.
3. Record whether the publisher launcher opens, downloads game data, updates,
   signs in, and starts the game. Record those steps separately.
4. Keep the compatibility label unrated until the game reaches a stable,
   playable session. Note graphics, input, crashes, and later updates.

### ANANTA — global release 15 January 2027

ANANTA's official PC storefront is Steam (app ID `4814120`). Use **Install via
Steam** in Champagne, which keeps the account sign-in and Steam access flow
inside Champagne. The Steam listing is planned for 14 January while the
publisher states a 15 January global release; follow the availability shown by
the official storefront for the user's region.

1. Complete Gate 1 below first to validate Champagne's direct Steam install
   path with a small game already owned by the test account.
2. When ANANTA becomes available, choose its Discover card and install through
   Steam. Do not approve a purchase or enter credentials into another page.
3. Record download completion, library registration, first launch, sign-in,
   performance, and a later update as separate observations.

Do not apply a Wine compatibility rating until the game has completed a real
play session. The official page currently lists Windows system requirements as
TBD, so there is no reliable compatibility prediction yet.

## Gate 1: Direct Steam install in Champagne

This is the first account-level test of Champagne's direct Steam download path.
Use a small Windows game already owned by the test account. Do not buy anything
for the test. Steam passwords and Guard codes must only be entered in
Champagne's secure prompts, never in diagnostics or screenshots.

1. Select the `ChampagneAppOnly` Xcode scheme and run Champagne.
2. In Discover, choose a small Windows game already owned by the test account
   and select **Install via Steam**.
3. Enter the Steam account name in Champagne. Enter the password or
   authenticator code only in Champagne's secure prompt.
4. Confirm Champagne creates the managed game environment and Steam client
   without opening a setup wizard. Apple silicon also needs Rosetta 2 installed
   for Valve's macOS SteamCMD download service.
5. Confirm Champagne shows direct download progress while Steam's Windows
   client download UI stays closed. Stop if the account cannot install the game;
   do not approve a purchase.
6. Quit and reopen Champagne during a download. Select the same game again and
   check that SteamCMD resumes the partial files rather than starting over.
7. After download completion, confirm the game appears in Champagne's library.
   Launch it and check whether the managed Steam client asks for sign-in or
   downloads the game data again.
8. Restart Champagne and confirm the installed game remains in the library.

Record the failed step and the visible message. Redact account names and any
codes from screenshots before sharing them.

## Deferred: Warframe and WarZag

Warframe testing is on the back burner until the Silver Palace and ANANTA
launch attempts are complete. WarZag remains a separate macOS app with its own
game runtime and Digital Extremes installer. A successful WarZag run does
**not** test Champagne's Wine runtime or its direct Steam installer.

Champagne's Warframe card links to WarZag's official releases and opens WarZag
when it is installed. Champagne adds the WarZag app itself to the library when
it finds `Warzag.app` or `WarZag.app` in `/Applications` or `~/Applications`.
It does not detect whether Warframe has been installed inside WarZag or mirror
Warframe's installed/update status.

1. In Champagne Discover, choose **Get WarZag** on the Warframe card. Download
   the DMG from the official release page, drag WarZag to Applications, and
   open it. Its current README lists Apple silicon, macOS 15 or later, and
   80 GB free disk space as requirements.
2. Because WarZag is not notarized, macOS requires a one-time first-launch
   approval in **System Settings → Privacy & Security**. Do not bypass this
   prompt with terminal commands.
3. Return to Champagne or relaunch it. Confirm the WarZag launcher appears in
   the library, then use **Open WarZag** on the Warframe card.
4. Install and update Warframe through WarZag's Digital Extremes flow. Sign in
   with its supported Steam or Warframe account route.
5. Record whether WarZag completes setup, signs in, launches the game, and
   updates it. Keep those results separate from Champagne compatibility notes.

## Optional later test: Warframe through Champagne

Champagne also offers Warframe's Steam source. This remains deferred until the
priority release targets have been checked. If resumed, record Steam's
entitlement check, direct download, library registration, first launch,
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

References: [WarZag README](https://github.com/MAlMazrou/warzag#readme),
[WarZag official releases](https://github.com/MAlMazrou/warzag/releases/latest),
[SuperTux downloads](https://www.supertux.org/download),
[SuperTux on Steam](https://store.steampowered.com/app/1572920/SuperTux/).
