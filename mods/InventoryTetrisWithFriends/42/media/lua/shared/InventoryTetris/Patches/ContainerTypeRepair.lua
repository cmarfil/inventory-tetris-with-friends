-- Inventory Tetris: world container type/capacity repair
--
-- WHY THIS EXISTS
--
-- To bypass vanilla's carry-capacity checks, this mod used to disguise a LIVE
-- world container as the floor container -- container:setType("floor") plus a
-- capacity change -- run the vanilla check, then put it back. The window is
-- short, but the container is a real, savable, networked object the whole time.
--
-- A crate persisted while wearing that disguise comes back typed "floor", and
-- that is not cosmetic. Container type is what the loot system keys on:
--
--   * RequestItemsForContainerPacket.processServer rolls a world container's
--     loot lazily, the first time a client asks for it. It calls
--     setExplored(true) BEFORE the roll, then ItemPickerJava.fillContainer,
--     and if the roll added nothing it sends the client nothing at all.
--   * fillContainer picks the distribution from container:getType().
--     Distributions.lua has no "floor" key, so a crate typed "floor" rolls the
--     generic fallback instead of the crate table.
--
-- Because setExplored is one-way and persisted, the crate is then permanently
-- empty: re-entering the cell does not help, loot respawn does not help, and
-- disabling this mod does not help, because the damage is baked into the save
-- rather than being produced by live mod code.
--
-- disable_carry_capacity.lua no longer touches container type at all, so no new
-- corruption is created. This pass repairs containers already corrupted in
-- existing saves.
--
-- WHERE IT RUNS
--
-- shared/, deliberately. LoadGridsquare is triggered from IsoChunk with no
-- client/server guard, so it fires on a dedicated server as well as on clients.
-- The map save is server-owned, so a client-only repair never persists -- that
-- is why the previous client-side-only version appeared to do nothing on a
-- dedicated server. Clients repair their own copy from the same sprite property
-- and converge on the same answer.
--
-- WHAT IT DOES NOT DO
--
-- It does not touch explored/hasBeenLooted. Repairing the type restores correct
-- behaviour from here on; clearing those flags would re-roll loot into every
-- affected crate, including ones players emptied legitimately.

local ContainerTypeRepair = {}
_G.InventoryTetris_ContainerTypeRepair = ContainerTypeRepair

-- Same key the old client-side spoof wrote, so markers already sitting in saves
-- are still honoured.
ContainerTypeRepair.SPOOF_MARKER = "INVENTORYTETRIS_CapacitySpoof"

-- Capacity the spoof parks on while a vanilla check runs. Deliberately a value
-- no real container uses, so it is recognisable with no marker to go on.
ContainerTypeRepair.CAPACITY_SENTINEL = 1000000

-- The pre-fix spoof used 49, and only when the original capacity was exactly 50.
-- Only trusted in combination with a type of "floor", which is the other half of
-- that disguise.
local LEGACY_CAPACITY_SENTINEL = 49
local LEGACY_CAPACITY_ORIGINAL = 50

ContainerTypeRepair.DEBUG = false

local repairedCount = 0

local function debugLog(...)
    if not ContainerTypeRepair.DEBUG then
        return
    end

    local msg = "[INVENTORY_TETRISP] ContainerTypeRepair:"
    for i = 1, select("#", ...) do
        msg = msg .. " " .. tostring(select(i, ...))
    end
    print(msg)
end

local function safeCall(fallback, fn)
    local ok, result = pcall(fn)
    if ok then
        return result
    end
    return fallback
end

-- The authoritative original type. This is the same sprite world property the
-- game itself reads to build the container in the first place, so recovering it
-- is exact rather than a guess. ISMoveableSpriteProps reads it the same way.
local function spriteContainerType(obj)
    return safeCall(nil, function()
        local sprite = obj:getSprite()
        local props = sprite and sprite:getProperties() or nil
        if props and props:has("container") then
            return props:get("container")
        end
        return nil
    end)
end

local function getOwnerModData(obj)
    return safeCall(nil, function()
        if obj.getModData then
            return obj:getModData()
        end
        return nil
    end)
end

local function getContainers(obj)
    local containers = {}

    local count = safeCall(0, function()
        if obj.getContainerCount then
            return obj:getContainerCount()
        end
        return 0
    end) or 0

    for i = 0, count - 1 do
        local container = safeCall(nil, function() return obj:getContainerByIndex(i) end)
        if container then
            table.insert(containers, container)
        end
    end

    if #containers == 0 then
        local container = safeCall(nil, function()
            if obj.getContainer then
                return obj:getContainer()
            end
            return nil
        end)
        if container then
            table.insert(containers, container)
        end
    end

    return containers
end

---Repairs one container in place. Returns true if anything was changed.
function ContainerTypeRepair.repairContainer(obj, container)
    if not obj or not container then
        return false
    end

    local modData = getOwnerModData(obj)
    local mark = modData and modData[ContainerTypeRepair.SPOOF_MARKER] or nil

    local currentType = safeCall(nil, function() return container:getType() end)
    local currentCapacity = safeCall(nil, function() return container:getCapacity() end)

    if not currentType then
        return false
    end

    local typeRepaired = false
    local capacityRepaired = false

    -- 1. Type. Only ever acts on a container claiming to be the floor, and only
    --    when there is a concrete original to put back -- never on a guess.
    if currentType == "floor" then
        local trueType = mark and mark.t or spriteContainerType(obj)

        if trueType and trueType ~= "floor" then
            if safeCall(false, function()
                container:setType(trueType)
                return true
            end) then
                typeRepaired = true
                currentType = trueType
            end
        end
    end

    -- 2. Capacity. The sentinel can only have come from this mod.
    if currentCapacity == ContainerTypeRepair.CAPACITY_SENTINEL then
        local trueCapacity = mark and tonumber(mark.c) or nil
        if trueCapacity then
            capacityRepaired = safeCall(false, function()
                container:setCapacity(trueCapacity)
                return true
            end)
        end
    elseif typeRepaired and currentCapacity == LEGACY_CAPACITY_SENTINEL and not mark then
        -- Legacy fingerprint: the old spoof only ever wrote 49 over an original
        -- of 50, and only alongside the "floor" type just repaired above.
        capacityRepaired = safeCall(false, function()
            container:setCapacity(LEGACY_CAPACITY_ORIGINAL)
            return true
        end)
    end

    if mark and (typeRepaired or capacityRepaired) then
        safeCall(nil, function() modData[ContainerTypeRepair.SPOOF_MARKER] = nil end)
    end

    if typeRepaired or capacityRepaired then
        -- Make sure the corrected state reaches disk rather than waiting on an
        -- eviction that might not come before the next crash.
        safeCall(nil, function()
            if obj.flagForHotSave then
                obj:flagForHotSave()
            end
        end)
    end

    return typeRepaired or capacityRepaired
end

function ContainerTypeRepair.repairSquare(square)
    if not square or not square.getObjects then
        return
    end

    pcall(function()
        local objects = square:getObjects()
        for i = 0, objects:size() - 1 do
            local obj = objects:get(i)
            if obj then
                for _, container in ipairs(getContainers(obj)) do
                    if ContainerTypeRepair.repairContainer(obj, container) then
                        repairedCount = repairedCount + 1
                        print("[INVENTORY_TETRISP] repaired container disguised as floor at "
                            .. tostring(square:getX()) .. "," .. tostring(square:getY()) .. "," .. tostring(square:getZ())
                            .. " -> type=" .. tostring(container:getType())
                            .. " capacity=" .. tostring(container:getCapacity())
                            .. " (total repaired this session: " .. tostring(repairedCount) .. ")")
                    end
                end
            end
        end
    end)
end

function ContainerTypeRepair.getRepairedCount()
    return repairedCount
end

Events.LoadGridsquare.Add(ContainerTypeRepair.repairSquare)

debugLog("installed")
