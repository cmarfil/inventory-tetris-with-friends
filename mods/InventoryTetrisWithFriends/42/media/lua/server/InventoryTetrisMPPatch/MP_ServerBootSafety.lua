-- Inventory Tetris MP Patch - Server Boot Safety
-- Dedicated-server guard for client-side action queue patches that may be loaded during server startup/checksum.

if not isServer() or isClient() then
    return
end

local TAG = "[InventoryTetrisMPPatch][ServerBootSafety]"

if type(ISTimedActionQueue) ~= "table" then
    ISTimedActionQueue = {
        clear = function() return nil end,
    }
    print(TAG .. " installed=true reason=created-server-clear-stub")
elseif type(ISTimedActionQueue.clear) ~= "function" then
    ISTimedActionQueue.clear = function() return nil end
    print(TAG .. " installed=true reason=added-server-clear-stub")
else
    print(TAG .. " installed=false reason=clear-already-present")
end
