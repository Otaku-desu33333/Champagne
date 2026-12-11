# Steam installs through Champagne

## Current flow

Champagne uses the Windows Steam client inside its managed `Champagne Games`
environment:

1. The first Steam install prepares that environment and downloads Valve's
   Windows `SteamSetup.exe` over HTTPS. Champagne checks the final download host
   and Windows executable signature, then runs Steam Setup silently.
2. Champagne starts `steam.exe` with `steam://install/<appID>` for the selected
   game.
3. Steam's own window handles sign-in, ownership checks, purchase screens, and
   the game download. Champagne does not ask for the account name, password, or
   Steam Guard code.
4. Champagne reads Steam's app manifests to show install progress and add fully
   installed games to its library.

Steam stores its sign-in state inside the managed environment. Champagne does
not read or keep the credentials. The Steam client remains the authority for
whether the account owns a game; do not approve a purchase unless you intend to
buy it.

## What still needs a live check

The source flow builds, but an owned Windows game still needs an end-to-end
check on the Mac: first-time Steam setup, sign-in, entitlement, download,
restart/resume, library detection, and first launch. Keep those as separate
results; a successful Steam download does not establish that the game runs
under Wine.
