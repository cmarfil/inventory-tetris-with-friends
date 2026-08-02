--==============================================================================
-- INVENTORY TETRIS MP FIX - CONFIG FILE
--==============================================================================
--
-- This file is the ONE place every tunable in this fork lives: how much
-- INVENTORY SPACE the mod hands out, and how heavy items are.
--
-- YOU PROBABLY DON'T NEED TO EDIT THIS FILE.
-- Every setting below is also a Sandbox Option, which you can change from the
-- game's own menus -- no file editing, no reinstalling when the mod updates:
--
--   Single player : New game -> "Custom Sandbox" -> Inventory Tetris page.
--                   Existing save -> pause menu is read-only, but you can edit
--                   Zomboid\Saves\<mode>\<save>\map_sand.bin via the in-game
--                   sandbox editor, or start a new save.
--   Multiplayer   : Server host edits the sandbox settings for the server
--                   (Host screen -> Manage settings, or servertest_SandboxVars.lua
--                   on a dedicated server). Values are sent to every client
--                   automatically -- clients do NOT need to change anything.
--
-- ONLY edit the numbers in this file if you want to change the DEFAULTS that a
-- brand new save starts with, or if you set USE_SANDBOX_OPTIONS = false below.
--
-- !! MULTIPLAYER WARNING !!
-- Grid layouts must be identical on every client, or items will appear in
-- different places for different players and get pushed into the overflow area.
-- That is why sandbox options are the default: the server decides, everyone
-- agrees. Do NOT tell individual players to hand-edit this file on a server.
--
-- !! CHANGING THESE MID-SAVE !!
-- Shrinking grids on an existing save does not delete anything, but items that
-- no longer fit are moved to the container's overflow area (the list under the
-- grid). Drag them back where you want them. Growing grids is always safe.
--
--==============================================================================

-- Intentional global, matching TetrisContainerData / TetrisPocketData.
TetrisMPConfig = {}

--------------------------------------------------------------------------------
-- MASTER SWITCH
--------------------------------------------------------------------------------
-- true  = the in-game Sandbox Options win, and the numbers below are only used
--         as the defaults / as a fallback if an option is missing. (Recommended,
--         and required for multiplayer.)
-- false = ignore the sandbox options entirely and always use the numbers in this
--         file. Handy for single player if you'd rather just edit a file.
TetrisMPConfig.USE_SANDBOX_OPTIONS = true

--------------------------------------------------------------------------------
-- GRID SIZE BONUSES
--------------------------------------------------------------------------------
-- These are added to BOTH the width AND the height of every grid, so a small
-- number goes a long way -- the number of slots grows on both axes.
--
--   A 1x1 clothing pocket  at bonus 0 = 1 slot, at bonus 1 = 4, at bonus 2 = 9.
--   A 6x4 backpack grid    at bonus 0 = 24 slots, at bonus 1 = 35, at bonus 2 = 48.
--
-- Set to 0 for the unmodified "Inventory Tetris" experience (small, tight grids).
-- Negative values shrink grids below that; no grid ever goes below 1x1.

-- Pockets on worn clothing: pants, jackets, vests, dresses...
-- THIS is the one to lower if trousers with 16-36 slots feel silly. Clothing
-- pockets are defined as lots of tiny 1x1 / 2x1 grids, so every +1 here roughly
-- quadruples then doubles again what a pair of pants holds.
TetrisMPConfig.POCKET_GRID_BONUS = 1

-- Carried containers: backpacks, bags, purses, tote bags, cases, and anything
-- else you pick up and put things inside.
TetrisMPConfig.BAG_GRID_BONUS = 1

-- World storage: crates, shelves, lockers, counters, fridges, vehicle trunks.
-- This is a TOTAL, not an extra on top of BAG_GRID_BONUS.
TetrisMPConfig.WORLD_GRID_BONUS = 3

--------------------------------------------------------------------------------
-- TRAITS
--------------------------------------------------------------------------------
-- In this fork the Organized / Disorganized traits change GRID SPACE instead of
-- carry weight. These apply only to containers the player is carrying (their own
-- inventory, their clothing pockets, and bags they are wearing or holding).
--
-- Same deal as above: this is per-dimension, so +1 is a big jump. Set to 0 to
-- make the traits do nothing to inventory space.
TetrisMPConfig.ORGANIZED_GRID_BONUS = 1
TetrisMPConfig.DISORGANIZED_GRID_PENALTY = 1

--------------------------------------------------------------------------------
-- ITEM WEIGHT
--------------------------------------------------------------------------------
-- ONE number. Every item's weight is multiplied by it -- every item, from a nail
-- to a fridge, including items added by other mods.
--
--   0.10  (default) items weigh a tenth of normal, so the grid fills up long
--         before you get encumbered, but heavy things are still heavier.
--   0.01  near-weightless: grid space is the only thing that limits you.
--   1.00  off. Vanilla weights, encumbrance matters again.
--
-- This does NOT change how big anything is in the grid. Item footprints are
-- always worked out from the item's ORIGINAL weight, so turning this dial can
-- never make a car hood take 1 slot one session and 30 the next.
TetrisMPConfig.ITEM_WEIGHT_MULTIPLIER = 0.10

--==============================================================================
-- Everything below is plumbing. You don't need to touch it.
--==============================================================================

-- Sandbox option name -> field name in this file.
local SANDBOX_KEYS = {
    POCKET_GRID_BONUS         = "PocketGridBonus",
    BAG_GRID_BONUS            = "BagGridBonus",
    WORLD_GRID_BONUS          = "WorldGridBonus",
    ORGANIZED_GRID_BONUS      = "OrganizedGridBonus",
    DISORGANIZED_GRID_PENALTY = "DisorganizedGridPenalty",
    ITEM_WEIGHT_MULTIPLIER    = "ItemWeightMultiplier",
}

-- Reads a setting, preferring the sandbox option when it exists.
-- Never returns nil: an old save whose sandbox data predates one of these
-- options falls back to the value in this file rather than erroring out with
-- "attempt to perform arithmetic on a nil value".
---@param field string -- key in TetrisMPConfig / SANDBOX_KEYS
---@return number
function TetrisMPConfig.get(field)
    local fallback = TetrisMPConfig[field]
    if type(fallback) ~= "number" then
        fallback = 0
    end

    if not TetrisMPConfig.USE_SANDBOX_OPTIONS then
        return fallback
    end

    local sandboxKey = SANDBOX_KEYS[field]
    if not sandboxKey then
        return fallback
    end

    local sv = SandboxVars and SandboxVars.InventoryTetris
    if not sv then
        return fallback
    end

    local value = tonumber(sv[sandboxKey])
    if value == nil then
        return fallback
    end

    return value
end

-- The base mod's own "Bonus Grid Size" option, added on top of everything else
-- so existing setups keep working. Defaults to 0, and is ignored entirely when
-- USE_SANDBOX_OPTIONS is false.
function TetrisMPConfig.getGlobalBonus()
    if not TetrisMPConfig.USE_SANDBOX_OPTIONS then
        return 0
    end

    local sv = SandboxVars and SandboxVars.InventoryTetris
    if not sv then
        return 0
    end
    return tonumber(sv.BonusGridSize) or 0
end

--- Total per-dimension bonus for a kind of container.
---@param kind string -- "pocket" | "bag" | "world"
---@return number
function TetrisMPConfig.getGridDimBonus(kind)
    local field = "BAG_GRID_BONUS"
    if kind == "pocket" then
        field = "POCKET_GRID_BONUS"
    elseif kind == "world" then
        field = "WORLD_GRID_BONUS"
    end

    return TetrisMPConfig.get(field) + TetrisMPConfig.getGlobalBonus()
end

--- The item weight multiplier, clamped to something the weight code can use.
--- Returns 1.0 (= feature off) for anything nonsensical, so a broken sandbox
--- value can never scale the whole item list to zero.
---@return number
function TetrisMPConfig.getItemWeightMultiplier()
    local value = TetrisMPConfig.get("ITEM_WEIGHT_MULTIPLIER")

    if type(value) ~= "number" or value ~= value then -- nan
        return 1.0
    end
    if value <= 0 then
        return 1.0
    end
    if value > 1.0 then
        return 1.0
    end

    return value
end

--- Applies a bonus to one grid dimension. A grid is never smaller than 1.
--- Used everywhere a dimension is computed so the UI, the model and the capacity
--- checks can never disagree about how big a grid is.
---@param base number
---@param bonus number
---@return number
function TetrisMPConfig.applyDimBonus(base, bonus)
    local size = math.floor(base + bonus)
    if size < 1 then
        size = 1
    end
    return size
end

return TetrisMPConfig
