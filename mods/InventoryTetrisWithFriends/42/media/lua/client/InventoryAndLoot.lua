-- Build 42.20 no longer ships the legacy top-level InventoryAndLoot module.
-- Equipment UI 42.13 still requires that name before it installs its
-- ISInventoryPage hooks.  Resolve the old entry point to the current vanilla
-- modules so its hook chain and Inventory Tetris can initialise reliably.
require("ISUI/ISInventoryPage")
require("ISUI/ISInventoryPane")

print("[InventoryTetrisMPPatch][B42InventoryAndLootCompat] installed=true")

return true
