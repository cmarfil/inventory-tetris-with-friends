# Changelog

## 1.1.0 — 5 August 2026

**Fixed: adding bait to a trap did nothing when the bait was inside a bag.**

Right-click a trap → Add Bait → the submenu listed the item, clicking it did nothing at all.
No animation, no item consumed, no error in `console.txt`.

Two causes stacked behind the same symptom:

1. **The menu and the action disagreed.** Inventory Tetris widens the bait submenu to include
   food held in equipped bags, but the vanilla action it then queues only accepts bait loose in
   the player's main container (`getInventory():contains()`, not recursive). The option was
   offered and then silently refused. This one comes from upstream — it is in Notloc's original
   and in every fork.

2. **`complete()` cannot run on a multiplayer client.** Vanilla's `ISAddBaitAction:complete()`
   reaches for `STrapSystem.instance`, but `server/Traps/STrapSystem.lua` begins with
   `if isClient() then return end`, so that global does not exist on a client. Vanilla's own
   "Check Trap" branches on `isClient()` and sends a server command instead; "Add Bait" never
   got that branch. A vanilla B42.20 bug, not a mod one.

The fix resolves the bait wherever the player is actually carrying it, and on a multiplayer
client routes completion through `CTrapSystem.instance:sendCommand(..., 'addBait', ...)` — the
server-side handler already existed and nothing was calling it. Singleplayer is left on the
vanilla path untouched.

Verified in multiplayer with bait inside a bag inside another bag.

**Known, still broken upstream:** `ISRemoveBaitAction` and `ISRemoveTrapAction` index
`STrapSystem` the same way, so removing bait and picking traps back up are probably broken in
multiplayer too. Not addressed here.

---

## 1.0.0 — 2 August 2026

Initial release. Fork of Valah's *Inventory Tetris MP FIX 42.20* v2.01, published after that
mod was discontinued.

**Fixed: reading from a container and crafting from nearby containers did nothing.**

Reading a book straight off a shelf did nothing unless you first dragged it into your inventory
by hand. Crafting ignored every ingredient that was not already in your inventory. Both failed
silently.

Cause: the fork applied its grid-fit check to the player's own inventory as well. Upstream
exempts it. Vanilla actions that pull an item in for you build their transfer with no explicit
grid target, so the check rejected them and the queued action was dropped.

The fix restores that exemption.

**Trade-off:** this reopens the overflow route into your own inventory that the check was
closing. Fine on a private server, not for public ones. Every other container still enforces
the grid.
