![Inventory Tetris with friends](cover.png)

# Inventory Tetris with friends

A fork of **[Inventory Tetris MP FIX 42.20](https://steamcommunity.com/sharedfiles/filedetails/?id=3769773293)** by **Valah**, which was discontinued on **2 August 2026**.

Same code as its v2.01, plus a small set of fixes for things that were silently broken in multiplayer.

---

## Why this exists

We run a small private co-op server with a few friends. Inventory Tetris is a big part of how we play, and Valah's fork was the only build that worked properly on Build 42.20 multiplayer.

On 2 August 2026 Valah published an update, rolled it back, and announced they were stepping away:

> *"i reverted to old working version before todays update and it will stay as that. i might come back to this project in the future i might not but for the time being i need a break and a mental reset."*

Fair enough — maintaining a popular mod solo is exhausting, and they did a lot of good work. But Project Zomboid re-downloads Workshop mods on every server start and there is no way to turn that off, so we had no way to pin the version we depend on. This repo is our copy, with the one bug we hit fixed.

**We are not trying to take over the mod.** If Valah comes back, theirs is the one to use.

## Scope and expectations

- **This is meant for playing with friends.** That's the whole scope.
- **It is not meant for public servers.** See the warning below — we deliberately reopened a duping route because on a three-person private server we do not care, and closing it is what broke the game for us. If you run a public server with strangers, this fork is the wrong choice.
- **We do not expect to maintain this for long.** It exists so one specific co-op game can keep going.
- **Anyone is free to fork this and carry it on.** Take it, rename it, publish it, do whatever you want with it. No need to ask. If you end up maintaining something better, we will happily point people at you.

## Fixes in this fork

| Version | Fix |
|---|---|
| **1.1.0** | [Adding bait to a trap did nothing when the bait was in a bag](#110--trap-bait) |
| **1.0.0** | [Reading from a container and crafting from nearby containers did nothing](#100--reading-and-crafting) |

---

## 1.1.0 — trap bait

Right-click a trap on the ground → Add Bait → pick an item that lives in a backpack. The
submenu offered it, clicking did **nothing at all**. No animation, no item consumed, no error.

**Two causes stacked**, so fixing only the first would have turned "nothing happens" into
"20 second animation, then nothing happens".

**Cause 1 — the menu and the action disagree (Inventory Tetris, upstream).**
`ISTrapMenu_allow_food_from_backpacks.lua` widens the submenu with
`ItemUtil.forEachItemOnPlayer(playerObj, cb, true)` — that third argument is
`ignoreMainInventory`, so it lists bait held in **equipped bags**. It then hands those items to
the untouched vanilla `ISTrapMenu.onAddBait`, which queues `ISAddBaitAction`. And that action
checks:

```lua
-- vanilla shared/Traps/TimedActions/ISAddBaitAction.lua:5-8
return self.trap:getIsoObject() ~= nil
   and self.character:getInventory():contains(self.bait)   -- NOT recursive
```

Main container only. Bait in a bag fails it, the queue drops the action, nothing is logged.
Present in Notloc's original and in every fork.

**Cause 2 — `complete()` cannot run on a multiplayer client (vanilla B42.20).**
`server/Traps/STrapSystem.lua` line 1 is literally `if isClient() then return end`, and the
`STrapSystem` global is defined after it — so on an MP client it is nil. But
`ISAddBaitAction:complete()` line 45 does `STrapSystem.instance:getLuaObjectAt(...)`
unconditionally. Vanilla's own `onCheckTrap` knows better and branches on `isClient()` to send
`CTrapSystem.instance:sendCommand(player, 'checkTrap', args)`; `onAddBait` has no such branch.
The server-side command already exists and nothing in vanilla ever calls it: `Commands.addBait`
in `server/Traps/trappingCommands.lua:54`.

**The fix** resolves the bait wherever the player is carrying it (identity → `getItemById` →
a scan of the containers Inventory Tetris shows), and on a multiplayer client routes completion
through `CTrapSystem.instance:sendCommand(..., 'addBait', ...)` instead of the nil trap system.
Singleplayer delegates to vanilla untouched.

Verified live with bait inside a bag **inside another bag**:

```
contenedor= Bag_Military dentro de Base.Bag_Military
contains()          = false     <- what broke it
getItemById()       = true      <- what the fix uses
isValid -> true                 <- was false, everything died here
```

> Note: `ItemContainer` has **no** `getItemByIdRecurse()` — calling it throws
> "Object tried to call nil". `getItemById()` already searches nested containers.

Still broken upstream and out of scope here: `ISRemoveBaitAction` and `ISRemoveTrapAction`
index `STrapSystem` the same way, so removing bait and picking traps back up are likely broken
in multiplayer too.

---

## 1.0.0 — reading and crafting

Two things, and they turned out to be the same bug:

1. **Reading.** Right-click a book inside a shelf or crate, choose *Read* → nothing happens. You had to drag it into your inventory by hand first.
2. **Crafting.** You could not craft anything unless every ingredient was already in your inventory. Anything sitting in a nearby container was ignored.

Both failed **completely silently** — no error, nothing in `console.txt`. From a player's point of view the mod just did not work.

### The cause

In `InventoryTetris_InventoryTransferAction.lua`, the `isValid()` override had this:

```lua
-- MP FIX (overflow exploit): ...
if not bypassFitCheck then
    local containerUi = ItemContainerGrid.GetOrCreate(self.destContainer, ...)
    if not containerUi:canAddItem(self.item) then
        return false
    end
end
```

Upstream (Notloc) and other forks exempt the player's own inventory from that check:

```lua
local isPlayerInv = self.character:getInventory() == self.destContainer
if not isPlayerInv then
    ... canAddItem ...
end
```

Valah removed that exemption on purpose, to close an overflow/duping route. The side effect is that **every** transfer into your main inventory then has to fit the grid — and vanilla actions that pull an item in for you (reading literature, gathering crafting ingredients) build their transfer with no explicit grid target, so they get rejected and the queued action is dropped. Manual drag-and-drop still worked because it does supply a target.

It also got worse the fuller your grid was, which made it look intermittent.

#### How it was found

Static reading of the code produced three wrong guesses in a row. What actually solved it was instrumenting the call path and logging what each function returned:

```
readItem  item=Comic Book...  container=shelves
haveToBeTransfered -> true
newInventoryTransferAction -> action created
ISInventoryTransferAction:isValid -> FALSE          <-- here
queue = [ISInventoryTransferAction, ISReadABook, ISInventoryTransferAction]
```

Every vanilla condition inside `isValid()` passed, including `isItemTransactionConsistent() = true`. So the failing condition was one the mod added.

### The fix

One change, in one file: restore the player-inventory exemption.

```lua
local isPlayerInv = false
if self.character and self.destContainer then
    local ok, res = pcall(function()
        return self.character:getInventory() == self.destContainer
    end)
    isPlayerInv = ok and res
end

if not bypassFitCheck and not isPlayerInv then
    ... canAddItem ...
end
```

> ⚠️ **What this costs.** It reopens the route Valah was closing: items can go into your own inventory's overflow list, bypassing the grid. Every other container still enforces the grid. On a private server this does not matter. **On a public server it does.**

Nothing else was touched. Exactly two files differ from Valah's v2.01: this one and `mod.info`.

## Installing

Requires **[Equipment UI](https://steamcommunity.com/sharedfiles/filedetails/?id=2950902979)**, same as the original.

Do not run this alongside the original Inventory Tetris or Valah's fork.

**Dedicated server:**
```
Mods=EQUIPMENT_UI;INVENTORY_TETRIS_WITH_FRIENDS
```

Settings live under `SandboxVars.InventoryTetris` — the same namespace as before, so existing server configs carry over unchanged. See `CONFIG_README.txt` inside the mod folder.

Grid layouts are stored in modData under the key `TetrisUUID`, which every fork in this family shares, so switching between them does not scramble your containers.

## Credits

This is somebody else's work with a small fix on top. In order:

| | |
|---|---|
| **[Notloc](https://steamcommunity.com/sharedfiles/filedetails/?id=2857017457)** | Created Inventory Tetris |
| **Royadin** | B42.19 fix, MP patches, Easy Mag Container |
| **[Valah](https://steamcommunity.com/sharedfiles/filedetails/?id=3769773293)** | The B42.20 fork this is built from |
| **Cmarfil** | This fork — the one fix above |

The mod itself belongs to its original authors and their terms apply to it. The change in this fork is free for anyone to use, copy or ignore.
