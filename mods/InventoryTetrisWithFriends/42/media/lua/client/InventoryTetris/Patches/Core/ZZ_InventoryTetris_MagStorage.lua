local OPT = require("InventoryTetris/Settings")
local TetrisItemCategory = require("InventoryTetris/Data/TetrisItemCategory")
local ContextUtil = require("Notloc/ContextUtil")
local TetrisDevTool = require("InventoryTetris/Dev/TetrisDevTool")
local ItemContainerGrid = require("InventoryTetris/Model/ItemContainerGrid")

require("ISUI/ISInventoryPaneContextMenu")
require("TimedActions/ISInventoryTransferAction")
require("TimedActions/ISTimedActionQueue")
require("TimedActions/ISBaseTimedAction")
pcall(require, "TimedActions/ISUnloadBulletsFromMagazine")
pcall(require, "TimedActions/ISUnloadBulletsFromFirearm")
pcall(require, "TimedActions/ISRackFirearm")

local MagStorage = {}
_G.InventoryTetrisMagStorage = MagStorage
_G.MagStorage = MagStorage

MagStorage.DEBUG = false
MagStorage.MODDATA_KEY = "InventoryTetris_MagStorage"
MagStorage.ORDER_KEY = "InventoryTetris_MagStorageOrder"
MagStorage.TRANSFER_TIME = 0
MagStorage._tick = 0
MagStorage._craftWatches = {}
MagStorage._contextStackByItemId = {}
MagStorage._preferredReturnByItemId = {}

local function debugLog(...)
    if not MagStorage.DEBUG then
        return
    end

    local msg = "[INVENTORY_TETRISP] MagStorage:"
    for i = 1, select("#", ...) do
        msg = msg .. " " .. tostring(select(i, ...))
    end
    print(msg)
end

local function isEnabled()
    return OPT and OPT.ENABLE_MAG_STORAGE_ASSIGNMENT == true
end

local function safeCall(fn, fallback)
    local ok, result = pcall(fn)
    if ok then
        return result
    end
    return fallback
end

local function getContainerItem(container)
    if not container then
        return nil
    end

    return safeCall(function()
        return container:getContainingItem()
    end, nil)
end

local function getFullType(item)
    if not item then
        return nil
    end

    return safeCall(function()
        return item:getFullType()
    end, nil)
end

local function itemId(item)
    if item and item.getID then
        return safeCall(function()
            return item:getID()
        end, nil)
    end
    return nil
end

local function getItemName(item)
    if not item then
        return "nil"
    end

    return tostring(getFullType(item) or safeCall(function()
        return item:getType()
    end, "unknown")) .. "#" .. tostring(itemId(item) or "?")
end

local function getContainerDebugName(container)
    if not container then
        return "nil"
    end

    local item = getContainerItem(container)
    if item then
        return tostring(getFullType(item) or safeCall(function() return item:getType() end, "unknown"))
            .. ":" .. tostring(safeCall(function() return item:getName() end, "?"))
    end

    return tostring(safeCall(function() return container:getType() end, "container"))
end

local function getPreferredReturnEntry(item)
    local id = itemId(item)
    if not id then
        return nil
    end

    return MagStorage._preferredReturnByItemId[id]
end

local function clearPreferredReturnContainer(item)
    local id = itemId(item)
    if id then
        MagStorage._preferredReturnByItemId[id] = nil
    end
end

function MagStorage.setPreferredReturnContainer(item, container, reason)
    local id = itemId(item)
    if not id or not container then
        return false
    end

    MagStorage._preferredReturnByItemId[id] = {
        container = container,
        reason = reason,
        tick = MagStorage._tick or 0,
    }

    debugLog("preferred set", getItemName(item), "container=" .. getContainerDebugName(container), "reason=" .. tostring(reason))
    return true
end

function MagStorage.getPreferredReturnContainer(item)
    local entry = getPreferredReturnEntry(item)
    return entry and entry.container or nil
end

local function getPlayerNameSafe(playerObj)
    if not playerObj then
        return "nil"
    end

    return tostring(safeCall(function() return playerObj:getUsername() end, nil)
        or safeCall(function() return playerObj:getFullName() end, nil)
        or "player")
end

local function isMagazine(item)
    if not item then
        return false
    end

    if item.getMaxAmmo and item:getMaxAmmo() > 0 and not instanceof(item, "HandWeapon") then
        return true
    end

    return safeCall(function()
        return TetrisItemCategory.getCategory(item) == TetrisItemCategory.MAGAZINE
    end, false) == true
end

local function isAmmo(item)
    if not item then
        return false
    end

    return safeCall(function()
        return TetrisItemCategory.getCategory(item) == TetrisItemCategory.AMMO
    end, false) == true
end

local itemLooksLikeAmmoBox
local canReturnAmmoBoxItem
local isReturnableMagStorageItem
local getAccessibleContainers
local iterJavaList
local normalizeAssignedOrders
local getAssignedContainersSorted
local getAssignedOrder
local getOrdinalLabel

local PACK_AMMO_BOX_DATA = {
    ["Base.Bullets44"] = { box = "Base.Bullets44Box", count = 20 },
    ["Base.308Bullets"] = { box = "Base.308Box", count = 20 },
    ["Base.ShotgunShells"] = { box = "Base.ShotgunShellsBox", count = 25 },
    ["Base.556Bullets"] = { box = "Base.556Box", count = 20 },
    ["Base.Bullets9mm"] = { box = "Base.Bullets9mmBox", count = 50 },
    ["Base.Bullets45"] = { box = "Base.Bullets45Box", count = 50 },
    ["Base.Bullets38"] = { box = "Base.Bullets38Box", count = 50 },
    ["Base.Bullets357"] = { box = "Base.Bullets357Box", count = 50 },
    ["Base.3030Bullets"] = { box = "Base.3030Box", count = 20 },
}


local function isMagStorageItem(item)
    if isMagazine(item) then
        return true
    end

    -- Ammo boxes report as Tetris AMMO because their display category is Ammo.
    -- Do not treat the box itself like loose ammo by default.
    return isAmmo(item) and not itemLooksLikeAmmoBox(item)
end

function itemLooksLikeAmmoBox(item)
    if not item or not isAmmo(item) then
        return false
    end

    local fullType = tostring(getFullType(item) or "")
    local typeName = tostring(safeCall(function() return item:getType() end, "") or "")
    local name = tostring(safeCall(function() return item:getName() end, "") or "")

    if string.find(fullType, "Bag_AmmoBox", 1, true) or string.find(typeName, "Bag_AmmoBox", 1, true) then
        return true
    end

    if string.find(fullType, "Box", 1, true) or string.find(typeName, "Box", 1, true) then
        return true
    end

    if string.find(name, "Ammo Box", 1, true) or string.find(name, "Box of", 1, true) then
        return true
    end

    return false
end

local function snapshotMagStorageItems(inventory)
    local ids = {}
    if not inventory then
        return ids
    end

    local items = inventory:getItems()
    for i = 0, items:size() - 1 do
        local item = items:get(i)
        if item then
            local id = itemId(item)
            if id then
                ids[id] = true
            end
        end
    end

    return ids
end

local function scanNewMagStorageItems(playerObj, beforeIds, reason)
    if not playerObj or not beforeIds then
        return false
    end

    local inventory = playerObj:getInventory()
    if not inventory then
        return false
    end

    local items = inventory:getItems()
    local queued = false
    local found = 0

    for i = 0, items:size() - 1 do
        local item = safeCall(function()
            return items:get(i)
        end, nil)

        if item then
            local itemContainer = safeCall(function()
                return item:getContainer()
            end, nil)

            local allowAmmoBox = tostring(reason) == "pack ammo box"
            local returnable = isReturnableMagStorageItem(playerObj, item, allowAmmoBox)

            if returnable and itemContainer == inventory then
                local id = itemId(item)
                if id and not beforeIds[id] then
                    found = found + 1
                    debugLog("craft-watch new item", tostring(reason), getItemName(item), "container=" .. getContainerDebugName(itemContainer))
                    beforeIds[id] = true
                    if MagStorage.queueReturn(playerObj, item, reason) then
                        queued = true
                    end
                end
            end
        end
    end

    if found > 0 then
        debugLog("craft-watch scan", tostring(reason), "found=" .. tostring(found), "queued=" .. tostring(queued))
    end

    return queued
end

local function getPlayerWatchKey(playerObj)
    if not playerObj then
        return "nil"
    end

    return tostring(safeCall(function() return playerObj:getPlayerNum() end, 0) or 0)
end

local function startAmmoBoxCraftWatch(playerObj, selectedItem, recipe, reason)
    if not isEnabled() or not playerObj or not selectedItem then
        return false
    end

    if not itemLooksLikeAmmoBox(selectedItem) then
        return false
    end

    local inventory = playerObj:getInventory()
    if not inventory then
        return false
    end

    local key = getPlayerWatchKey(playerObj)
    MagStorage._craftWatches[key] = {
        playerObj = playerObj,
        beforeIds = snapshotMagStorageItems(inventory),
        expires = (MagStorage._tick or 0) + 2400,
        reason = reason or "ammo box craft",
        source = getItemName(selectedItem),
        recipe = tostring(recipe and (safeCall(function() return recipe:getName() end, nil) or safeCall(function() return recipe:getTranslationName() end, nil)) or "recipe")
    }

    debugLog("craft-watch start", "source=" .. tostring(MagStorage._craftWatches[key].source), "recipe=" .. tostring(MagStorage._craftWatches[key].recipe), "expires=" .. tostring(MagStorage._craftWatches[key].expires))
    return true
end

function MagStorage.isAssignedContainer(container)
    local item = getContainerItem(container)
    if not item or not item.hasModData or not item:hasModData() then
        return false
    end

    return item:getModData()[MagStorage.MODDATA_KEY] == true
end

function MagStorage.setAssignedContainer(container, assigned, playerObj)
    local item = getContainerItem(container)
    if not item then
        return false
    end

    local md = item:getModData()
    if assigned == true then
        md[MagStorage.MODDATA_KEY] = true
        if not tonumber(md[MagStorage.ORDER_KEY]) then
            local order = 1
            if getAssignedContainersSorted and playerObj then
                local assignedContainers = getAssignedContainersSorted(playerObj, false)
                order = #assignedContainers + 1
            end
            md[MagStorage.ORDER_KEY] = order
        end
    else
        md[MagStorage.MODDATA_KEY] = nil
        md[MagStorage.ORDER_KEY] = nil
    end

    if item.transmitModData then
        item:transmitModData()
    end

    if container.setDrawDirty then
        container:setDrawDirty(true)
    end

    if normalizeAssignedOrders and playerObj then
        normalizeAssignedOrders(playerObj)
    end

    debugLog(assigned and "assigned" or "unassigned", tostring(item:getFullType()), tostring(item:getName()), "order=" .. tostring(md[MagStorage.ORDER_KEY]))
    return true
end

function MagStorage.toggleAssignedContainer(container, playerObj)
    local assigned = not MagStorage.isAssignedContainer(container)
    return MagStorage.setAssignedContainer(container, assigned, playerObj)
end

getAccessibleContainers = function(playerObj)
    if ISInventoryPaneContextMenu and ISInventoryPaneContextMenu.getContainers then
        return ISInventoryPaneContextMenu.getContainers(playerObj)
    end

    return nil
end

iterJavaList = function(list)
    local i = -1
    local size = 0
    if list and list.size then
        size = list:size()
    end

    return function()
        i = i + 1
        if i < size then
            return list:get(i)
        end
    end
end

getAssignedOrder = function(container)
    local item = getContainerItem(container)
    if not item or not item.hasModData or not item:hasModData() then
        return nil
    end

    local order = tonumber(item:getModData()[MagStorage.ORDER_KEY])
    if order and order > 0 then
        return order
    end

    return nil
end

local function setAssignedOrder(container, order)
    local item = getContainerItem(container)
    if not item then
        return
    end

    local md = item:getModData()
    if order then
        md[MagStorage.ORDER_KEY] = order
    else
        md[MagStorage.ORDER_KEY] = nil
    end

    if item.transmitModData then
        item:transmitModData()
    end

    if container and container.setDrawDirty then
        container:setDrawDirty(true)
    end
end

local function collectAssignedContainers(playerObj)
    local assigned = {}
    local containers = getAccessibleContainers(playerObj)
    if not containers then
        return assigned
    end

    local index = 0
    for container in iterJavaList(containers) do
        index = index + 1
        if container and MagStorage.isAssignedContainer(container) then
            table.insert(assigned, {
                container = container,
                order = getAssignedOrder(container) or (100000 + index),
                index = index,
            })
        end
    end

    table.sort(assigned, function(a, b)
        if a.order == b.order then
            return a.index < b.index
        end
        return a.order < b.order
    end)

    return assigned
end

normalizeAssignedOrders = function(playerObj)
    local assigned = collectAssignedContainers(playerObj)
    for index, entry in ipairs(assigned) do
        if getAssignedOrder(entry.container) ~= index then
            setAssignedOrder(entry.container, index)
        end
    end
    return assigned
end

getAssignedContainersSorted = function(playerObj, normalize)
    if normalize ~= false then
        normalizeAssignedOrders(playerObj)
    end

    local assigned = collectAssignedContainers(playerObj)
    local containers = {}
    for _, entry in ipairs(assigned) do
        table.insert(containers, entry.container)
    end
    return containers
end

getOrdinalLabel = function(number)
    number = tonumber(number) or 0
    local lastTwo = number % 100
    if lastTwo >= 11 and lastTwo <= 13 then
        return tostring(number) .. "th"
    end

    local last = number % 10
    if last == 1 then return tostring(number) .. "st" end
    if last == 2 then return tostring(number) .. "nd" end
    if last == 3 then return tostring(number) .. "rd" end
    return tostring(number) .. "th"
end

local function containerHasItemFullType(container, fullType)
    if not container or not fullType then
        return false
    end

    local items = safeCall(function()
        return container:getItems()
    end, nil)
    if not items then
        return false
    end

    local size = tonumber(safeCall(function() return items:size() end, 0)) or 0
    for i = 0, size - 1 do
        local item = safeCall(function() return items:get(i) end, nil)
        if item and getFullType(item) == fullType then
            return true
        end
    end

    return false
end

local function assignedContainerHasSameItemType(playerObj, item)
    if not playerObj or not item or not itemLooksLikeAmmoBox(item) then
        return false
    end

    local fullType = getFullType(item)
    if not fullType then
        return false
    end

    local containers = getAssignedContainersSorted(playerObj)
    if not containers then
        return false
    end

    for _, container in ipairs(containers) do
        if container
            and safeCall(function() return container:isInCharacterInventory(playerObj) end, false) == true
            and containerHasItemFullType(container, fullType)
        then
            return true
        end
    end

    return false
end

local function getRecipeName(recipe)
    if not recipe then
        return ""
    end

    return tostring(safeCall(function() return recipe:getName() end, nil)
        or safeCall(function() return recipe:getOriginalname() end, nil)
        or safeCall(function() return recipe:getTranslationName() end, nil)
        or "")
end

local function isPackAmmoBoxRecipe(recipe)
    local name = string.lower(getRecipeName(recipe))
    return string.find(name, "place_ammo_in_box", 1, true) ~= nil
        or (string.find(name, "place ammo", 1, true) ~= nil and string.find(name, "box", 1, true) ~= nil)
end

local function getPackAmmoBoxData(selectedItem, recipe)
    if not selectedItem or not isPackAmmoBoxRecipe(recipe) then
        return nil
    end

    return PACK_AMMO_BOX_DATA[getFullType(selectedItem)]
end

local function findAssignedContainerStackForItem(playerObj, item)
    if not playerObj or not item then
        return nil, nil, nil
    end

    local fullType = getFullType(item)
    if not fullType then
        return nil, nil, nil
    end

    local containers = getAssignedContainersSorted(playerObj)
    if not containers then
        return nil, nil, nil
    end

    local playerNum = safeCall(function() return playerObj:getPlayerNum() end, 0) or 0

    for _, container in ipairs(containers) do
        if container
            and safeCall(function() return container:isInCharacterInventory(playerObj) end, false) == true
            and safeCall(function() return container:isItemAllowed(item) end, false) == true
        then
            local containerGrid = safeCall(function()
                return ItemContainerGrid.GetOrCreate(container, playerNum)
            end, nil)

            local items = safeCall(function() return container:getItems() end, nil)
            local size = tonumber(safeCall(function() return items:size() end, 0)) or 0
            for i = 0, size - 1 do
                local testItem = safeCall(function() return items:get(i) end, nil)
                if testItem and getFullType(testItem) == fullType then
                    local stack, grid = nil, nil
                    if containerGrid and containerGrid.findStackByItem then
                        local pair = safeCall(function()
                            local s, g = containerGrid:findStackByItem(testItem)
                            return { s, g }
                        end, nil)
                        if pair then
                            stack = pair[1]
                            grid = pair[2]
                        end
                    end

                    if stack and grid then
                        local canStack = safeCall(function()
                            return containerGrid:canItemBeStacked(item, stack.x, stack.y, grid.gridIndex, grid.secondaryTarget)
                        end, false) == true

                        if canStack then
                            return container, stack, grid
                        end
                    elseif containerHasItemFullType(container, fullType) and safeCall(function() return container:hasRoomFor(playerObj, item) end, false) == true then
                        return container, nil, nil
                    end
                end
            end
        end
    end

    return nil, nil, nil
end

canReturnAmmoBoxItem = function(playerObj, item)
    if not itemLooksLikeAmmoBox(item) then
        return false
    end

    local container = findAssignedContainerStackForItem(playerObj, item)
    return container ~= nil
end

isReturnableMagStorageItem = function(playerObj, item, allowAmmoBox)
    if isMagStorageItem(item) then
        return true
    end

    return allowAmmoBox == true and canReturnAmmoBoxItem(playerObj, item)
end

local function isBetterDest(current, candidate)
    if not current then
        return true
    end

    local currentItem = getContainerItem(current)
    local candidateItem = getContainerItem(candidate)

    if candidateItem and candidateItem:isEquipped() and (not currentItem or not currentItem:isEquipped()) then
        return true
    end

    if candidate:getCapacityWeight() < current:getCapacityWeight() then
        return true
    end

    return false
end

local function containerCanTakeItem(playerObj, container, item)
    if not playerObj or not container or not item then
        return false, false, false, false
    end

    local inChar = safeCall(function()
        return container:isInCharacterInventory(playerObj)
    end, false) == true

    local allowed = safeCall(function()
        return container:isItemAllowed(item)
    end, false) == true

    local room = safeCall(function()
        return container:hasRoomFor(playerObj, item)
    end, false) == true

    local gridRoom = room
    local containerGrid = safeCall(function()
        return ItemContainerGrid.GetOrCreate(container, playerObj:getPlayerNum())
    end, nil)

    if containerGrid and containerGrid.canAddItem then
        gridRoom = safeCall(function()
            return containerGrid:canAddItem(item)
        end, false) == true
    end

    return (inChar and allowed and room and gridRoom), inChar, allowed, room, gridRoom
end

function MagStorage.findBestContainer(playerObj, item)
    if not isEnabled() then
        debugLog("findBestContainer blocked: option disabled")
        return nil
    end

    if not playerObj then
        debugLog("findBestContainer blocked: no player")
        return nil
    end

    if not item then
        debugLog("findBestContainer blocked: no item")
        return nil
    end

    if itemLooksLikeAmmoBox(item) then
        local boxContainer = findAssignedContainerStackForItem(playerObj, item)
        if boxContainer then
            debugLog("findBestContainer ammo-box existing stack", getItemName(item), "best=" .. getContainerDebugName(boxContainer))
            return boxContainer
        end
        debugLog("findBestContainer blocked: ammo box has no existing assigned stack", getItemName(item))
        return nil
    end

    if not isMagStorageItem(item) then
        debugLog("findBestContainer blocked: not loose ammo/mag", getItemName(item), "categoryAmmo=" .. tostring(isAmmo(item)), "categoryMag=" .. tostring(isMagazine(item)), "ammoBox=" .. tostring(itemLooksLikeAmmoBox(item)))
        return nil
    end

    local containers = getAssignedContainersSorted(playerObj)
    if not containers then
        debugLog("findBestContainer blocked: no accessible containers", getPlayerNameSafe(playerObj))
        return nil
    end

    local srcContainer = item:getContainer()

    local preferredEntry = getPreferredReturnEntry(item)
    local preferredContainer = preferredEntry and preferredEntry.container or nil
    if preferredContainer and preferredContainer ~= srcContainer and MagStorage.isAssignedContainer(preferredContainer) then
        local ok, inChar, allowed, room, gridRoom = containerCanTakeItem(playerObj, preferredContainer, item)
        debugLog(
            "preferred candidate",
            getContainerDebugName(preferredContainer),
            "reason=" .. tostring(preferredEntry.reason),
            "inChar=" .. tostring(inChar),
            "allowed=" .. tostring(allowed),
            "room=" .. tostring(room),
            "gridRoom=" .. tostring(gridRoom)
        )

        if ok then
            debugLog("findBestContainer preferred result", getItemName(item), "best=" .. getContainerDebugName(preferredContainer))
            return preferredContainer
        end
    elseif preferredContainer then
        debugLog("preferred skipped", getItemName(item), "container=" .. getContainerDebugName(preferredContainer), "sameSource=" .. tostring(preferredContainer == srcContainer), "assigned=" .. tostring(MagStorage.isAssignedContainer(preferredContainer)))
    end

    local checked = 0
    local fallback = nil
    local fallbackOrder = nil

    for _, container in ipairs(containers) do
        checked = checked + 1
        local order = getAssignedOrder(container)
        local ok, inChar, allowed, room, gridRoom = containerCanTakeItem(playerObj, container, item)

        debugLog(
            "candidate",
            getContainerDebugName(container),
            "order=" .. tostring(order),
            "sameSource=" .. tostring(container == srcContainer),
            "inChar=" .. tostring(inChar),
            "allowed=" .. tostring(allowed),
            "room=" .. tostring(room),
            "gridRoom=" .. tostring(gridRoom),
            "cap=" .. tostring(safeCall(function() return container:getCapacityWeight() end, "?"))
        )

        if container ~= srcContainer and ok then
            debugLog("findBestContainer result", getItemName(item), "checked=" .. tostring(checked), "assigned=" .. tostring(#containers), "best=" .. getContainerDebugName(container), "order=" .. tostring(order))
            return container
        end

        if not fallback and container ~= srcContainer and inChar and allowed and room then
            fallback = container
            fallbackOrder = order
        end
    end

    if fallback then
        debugLog("findBestContainer fallback weight-only", getItemName(item), "checked=" .. tostring(checked), "assigned=" .. tostring(#containers), "best=" .. getContainerDebugName(fallback), "order=" .. tostring(fallbackOrder))
        return fallback
    end

    debugLog("findBestContainer result", getItemName(item), "checked=" .. tostring(checked), "assigned=" .. tostring(#containers), "best=nil")
    return nil
end


local function directPlaceItemInGrid(playerObj, item, destContainer)
    if not playerObj or not item or not destContainer then
        return false, "missing args"
    end

    local playerNum = safeCall(function() return playerObj:getPlayerNum() end, 0) or 0
    local srcContainer = safeCall(function() return item:getContainer() end, nil)
    if not srcContainer then
        return false, "no source container"
    end

    if srcContainer == destContainer then
        return true, "already there"
    end

    local stackContainer, targetStack, targetGrid = findAssignedContainerStackForItem(playerObj, item)
    if stackContainer ~= destContainer then
        targetStack = nil
        targetGrid = nil
    end

    local srcGrid = safeCall(function()
        return ItemContainerGrid.FindInstance(srcContainer, playerNum)
    end, nil)
    if srcGrid then
        safeCall(function() srcGrid:removeItem(item) end, nil)
    end

    -- ITEM LOSS FIX
    --
    -- This "move" is Remove-then-Add, which is not atomic. Once
    -- srcContainer:Remove(item) runs the item exists only as a dangling Lua
    -- reference: if the AddItem that follows fails, the item is destroyed.
    --
    -- The old rollback wrapped srcContainer:AddItem in safeCall, so when the
    -- rollback ITSELF failed the item vanished with no error and no log line.
    -- That is silent, unrecoverable item loss -- the worst possible failure for
    -- a storage feature.
    --
    -- Two changes:
    --   1. Validate the destination BEFORE detaching the item, so the common
    --      failure (destination unloaded because the player walked away, or
    --      full) never reaches the destructive step at all.
    --   2. If a move still fails after detaching, walk a rescue chain and shout
    --      about it. An item may end up somewhere unexpected, but it is never
    --      deleted without a trace.

    -- 1. Pre-flight the destination while the item is still safely attached.
    local destUsable = safeCall(function()
        if not destContainer then return false end
        -- A container whose parent square has unloaded reports no valid parent.
        -- Moving into one is exactly the walked-away case that destroyed loot.
        if destContainer.getParent and destContainer:getParent() == nil
            and destContainer.getContainingItem and destContainer:getContainingItem() == nil then
            return false
        end
        if destContainer.hasRoomFor and not destContainer:hasRoomFor(playerObj, item) then
            return false
        end
        return true
    end, false) == true

    if not destUsable then
        -- Put the grid entry back; nothing was detached, so nothing is at risk.
        if srcGrid then
            safeCall(function() srcGrid:attemptToInsertItem(item, false, false) end, nil)
        end
        return false, "destination unusable, move aborted before detaching"
    end

    local removed = safeCall(function()
        srcContainer:Remove(item)
        return true
    end, false) == true

    if not removed then
        return false, "source remove failed"
    end

    local added = safeCall(function()
        destContainer:AddItem(item)
        return true
    end, false) == true

    if not added then
        -- 2. Rescue chain. Each step is checked, and losing the item is loud.
        local function tryReattach(container, label)
            if not container then return false end
            local ok = safeCall(function()
                container:AddItem(item)
                return true
            end, false) == true
            if ok then
                debugLog("mag move failed, item recovered into", tostring(label))
            end
            return ok
        end

        local recovered = tryReattach(srcContainer, "source container")

        if not recovered then
            recovered = tryReattach(playerObj and playerObj:getInventory(), "player inventory")
        end

        if not recovered and playerObj and playerObj.getCurrentSquare then
            recovered = safeCall(function()
                local square = playerObj:getCurrentSquare()
                if square then
                    square:AddWorldInventoryItem(item, 0, 0, 0)
                    return true
                end
                return false
            end, false) == true
            if recovered then
                debugLog("mag move failed, item dropped at player's feet")
            end
        end

        if not recovered then
            -- Deliberately a raw print, not debugLog: debugLog is gated behind a
            -- DEBUG flag that is off by default, and losing an item must never be
            -- something you only find out about with debugging switched on.
            print("[INVENTORY_TETRISP] ITEM LOST during mag storage move, could not reattach: "
                .. tostring(getFullType(item))
                .. " src=" .. tostring(srcContainer)
                .. " dest=" .. tostring(destContainer))
        elseif srcGrid then
            safeCall(function() srcGrid:attemptToInsertItem(item, false, false) end, nil)
        end

        return false, "destination add failed"
    end

    local destGrid = safeCall(function()
        return ItemContainerGrid.GetOrCreate(destContainer, playerNum)
    end, nil)

    if not destGrid then
        return true, "container moved no grid"
    end

    safeCall(function() destGrid:removeItem(item) end, nil)

    local placed = false
    if targetStack and targetGrid then
        placed = safeCall(function()
            return destGrid:insertItem(item, targetStack.x, targetStack.y, targetGrid.gridIndex, targetStack.isRotated, targetGrid.secondaryTarget)
        end, false) == true
    end

    if not placed then
        local disorganized = safeCall(function()
            return playerObj:hasTrait(CharacterTrait.DISORGANIZED)
        end, false) == true
        placed = safeCall(function()
            return destGrid:attemptToInsertItem(item, targetStack and targetStack.isRotated or false, disorganized)
        end, false) == true
    end

    if destGrid.refresh then
        safeCall(function() destGrid:refresh() end, nil)
    end

    return placed, placed and "placed" or "moved but grid placement failed"
end

function MagStorage.directReturnNow(playerObj, item, reason)
    debugLog("directReturn enter", tostring(reason), getItemName(item), "player=" .. getPlayerNameSafe(playerObj))

    if isClient and isClient() then
        debugLog("directReturn fallback queue: MP client", getItemName(item))
        return MagStorage.queueReturn(playerObj, item, reason)
    end

    if not isEnabled() or not playerObj or not item then
        debugLog("directReturn fail: disabled/missing", getItemName(item))
        return false
    end

    if itemLooksLikeAmmoBox(item) or not isMagStorageItem(item) then
        debugLog("directReturn fail: not loose ammo/mag", getItemName(item), "ammoBox=" .. tostring(itemLooksLikeAmmoBox(item)))
        return false
    end

    local srcContainer = safeCall(function() return item:getContainer() end, nil)
    if not srcContainer then
        debugLog("directReturn fail: no source", getItemName(item))
        return false
    end

    local destContainer = MagStorage.findBestContainer(playerObj, item)
    if not destContainer then
        debugLog("directReturn fail: no destination", getItemName(item))
        return false
    end

    if destContainer == srcContainer then
        debugLog("directReturn skip: already in destination", getItemName(item), "dest=" .. getContainerDebugName(destContainer))
        return false
    end

    local ok, detail = directPlaceItemInGrid(playerObj, item, destContainer)
    debugLog("directReturn done", tostring(reason), getItemName(item), "ok=" .. tostring(ok), "detail=" .. tostring(detail), "from=" .. getContainerDebugName(srcContainer), "to=" .. getContainerDebugName(destContainer))
    return ok == true
end

function MagStorage.queueReturn(playerObj, item, reason)
    debugLog("queueReturn enter", tostring(reason), getItemName(item), "player=" .. getPlayerNameSafe(playerObj))

    if not isEnabled() then
        debugLog("queueReturn fail: option disabled")
        return false
    end

    if not playerObj then
        debugLog("queueReturn fail: no player")
        return false
    end

    if not item then
        debugLog("queueReturn fail: no item")
        return false
    end

    local returningAmmoBox = itemLooksLikeAmmoBox(item)
    if not isReturnableMagStorageItem(playerObj, item, returningAmmoBox) then
        debugLog("queueReturn fail: item is not returnable ammo/mag/stacked-box", getItemName(item), "isAmmo=" .. tostring(isAmmo(item)), "isMagazine=" .. tostring(isMagazine(item)), "ammoBox=" .. tostring(itemLooksLikeAmmoBox(item)))
        return false
    end

    local srcContainer = item:getContainer()
    if not srcContainer then
        debugLog("queueReturn fail: item has no source container", getItemName(item))
        return false
    end

    local destContainer = MagStorage.findBestContainer(playerObj, item)
    if not destContainer then
        debugLog("queueReturn fail: no assigned destination", getItemName(item), "src=" .. getContainerDebugName(srcContainer))
        return false
    end

    if destContainer == srcContainer then
        debugLog("queueReturn fail: source already destination", getItemName(item), getContainerDebugName(srcContainer))
        return false
    end

    local targetStack, targetGrid = nil, nil
    local stackContainer = nil

    -- Ammo boxes may be aimed directly at an existing stack because they are
    -- created by our pack action and are already stable. Loose ammo from opened
    -- boxes is different: setting a hard Tetris target before the transfer can
    -- make the transfer action fail validation in some full/near-full containers.
    -- For loose ammo we store the target and reposition after the vanilla
    -- transfer succeeds, so the ammo still moves even if stack targeting fails.
    stackContainer, targetStack, targetGrid = findAssignedContainerStackForItem(playerObj, item)

    if returningAmmoBox and stackContainer ~= destContainer then
        debugLog("queueReturn fail: ammo box stack target changed", getItemName(item), "stackContainer=" .. getContainerDebugName(stackContainer), "dest=" .. getContainerDebugName(destContainer))
        return false
    end

    if not returningAmmoBox and stackContainer ~= destContainer then
        targetStack = nil
        targetGrid = nil
    end

    local action = ISInventoryTransferAction:new(playerObj, item, srcContainer, destContainer, MagStorage.TRANSFER_TIME)
    action.useProgressBar = false
    action.stopOnWalk = false
    action.stopOnRun = false
    action._tetrisMagStorageReturn = true

    -- Ammo produced by opening boxes should be auto-sorted instantly after the
    -- open-box timed action finishes. Keep normal timed-action behavior for
    -- player-initiated mag/ammo transfers, but make this cleanup transfer zero-time.
    local reasonText = tostring(reason)
    if not returningAmmoBox and (
        reasonText == "open ammo box"
        or string.find(reasonText, "load all", 1, true) ~= nil
        or string.find(reasonText, "unload all", 1, true) ~= nil
        or string.find(reasonText, "load magazine", 1, true) ~= nil
        or string.find(reasonText, "unload magazine", 1, true) ~= nil
    ) then
        action._tetrisMagStorageInstantReturn = true
        action.maxTime = 0
        if action.action and action.action.setTime then
            safeCall(function() action.action:setTime(0) end, nil)
        end
    end

    if targetStack and targetGrid then
        if returningAmmoBox and action.setTetrisTarget then
            action:setTetrisTarget(targetStack.x, targetStack.y, targetGrid.gridIndex, targetStack.isRotated, targetGrid.secondaryTarget)
            action.preventMerge = true
            debugLog("queueReturn target existing stack", getItemName(item), "ammoBox=true", "x=" .. tostring(targetStack.x), "y=" .. tostring(targetStack.y), "grid=" .. tostring(targetGrid.gridIndex))
        elseif not returningAmmoBox then
            action._tetrisMagStorageTargetStack = {
                x = targetStack.x,
                y = targetStack.y,
                gridIndex = targetGrid.gridIndex,
                isRotated = targetStack.isRotated,
                secondaryTarget = targetGrid.secondaryTarget,
                fullType = getFullType(item),
            }
            action.preventMerge = true
            debugLog("queueReturn remember existing stack", getItemName(item), "ammoBox=false", "x=" .. tostring(targetStack.x), "y=" .. tostring(targetStack.y), "grid=" .. tostring(targetGrid.gridIndex))
        end
    end

    ISTimedActionQueue.add(action)
    clearPreferredReturnContainer(item)

    debugLog("queueReturn queued", tostring(reason), getItemName(item), "from=" .. getContainerDebugName(srcContainer), "to=" .. getContainerDebugName(destContainer))
    return true
end

local function snapshotInventoryIdsOfType(inventory, fullType)
    local ids = {}
    if not inventory or not fullType then
        return ids
    end

    local items = inventory:getItems()
    for i = 0, items:size() - 1 do
        local item = items:get(i)
        if item and item:getFullType() == fullType and item.getID then
            ids[item:getID()] = true
        end
    end

    return ids
end

local function findNewItemsOfType(inventory, fullType, beforeIds)
    local found = {}
    if not inventory or not fullType then
        return found
    end

    local items = inventory:getItems()
    for i = 0, items:size() - 1 do
        local item = items:get(i)
        if item and item:getFullType() == fullType then
            local id = itemId(item)
            if not id or not beforeIds[id] then
                table.insert(found, item)
            end
        end
    end

    return found
end

local function findNewItemOfType(inventory, fullType, beforeIds)
    local items = findNewItemsOfType(inventory, fullType, beforeIds)
    return items[1]
end

local function rememberActionAmmoSnapshot(action, ammoFullType)
    if not action or not action.character or not ammoFullType then
        debugLog("snapshot skipped", "action=" .. tostring(action), "ammoFullType=" .. tostring(ammoFullType))
        return
    end

    action._tetrisMagStorageAmmoFullType = ammoFullType
    action._tetrisMagStorageBeforeIds = snapshotInventoryIdsOfType(action.character:getInventory(), ammoFullType)
    debugLog("snapshot", tostring(ammoFullType), "count=" .. tostring(action._tetrisMagStorageBeforeIds and "set" or "nil"))
end

local function queueNewAmmoSinceSnapshot(action, reason)
    if not action or not action.character or not action._tetrisMagStorageAmmoFullType then
        debugLog("queueNewAmmoSinceSnapshot skipped", tostring(reason), "action=" .. tostring(action), "ammoType=" .. tostring(action and action._tetrisMagStorageAmmoFullType))
        return false
    end

    local inv = action.character:getInventory()
    local ammoItems = findNewItemsOfType(inv, action._tetrisMagStorageAmmoFullType, action._tetrisMagStorageBeforeIds or {})
    local queued = false

    debugLog("queueNewAmmoSinceSnapshot", tostring(reason), "ammoType=" .. tostring(action._tetrisMagStorageAmmoFullType), "newCount=" .. tostring(#ammoItems))

    if action._itLoadAllMagsCompat then
        action._tetrisMagStorageBeforeIds = snapshotInventoryIdsOfType(inv, action._tetrisMagStorageAmmoFullType)
        debugLog("queueNewAmmoSinceSnapshot deferred for LoadAll", tostring(reason), "newCount=" .. tostring(#ammoItems))
        return false
    end

    for _, item in ipairs(ammoItems) do
        if item then
            debugLog("new ammo candidate", getItemName(item), "container=" .. getContainerDebugName(item:getContainer()))
        end
        if item and item:getContainer() == inv then
            if action._tetrisMagStoragePreferredContainer then
                MagStorage.setPreferredReturnContainer(item, action._tetrisMagStoragePreferredContainer, tostring(reason) .. " preferred")
            end

            if MagStorage.queueReturn(action.character, item, reason) then
                queued = true
            end
        end
    end

    action._tetrisMagStorageBeforeIds = snapshotInventoryIdsOfType(inv, action._tetrisMagStorageAmmoFullType)
    return queued
end

local function isAmmoBoxContainer(container)
    local containerItem = getContainerItem(container)
    if not containerItem then
        return false
    end

    local fullType = safeCall(function()
        return containerItem:getFullType()
    end, "") or ""

    local typeName = safeCall(function()
        return containerItem:getType()
    end, "") or ""

    if string.find(fullType, "Bag_AmmoBox", 1, true) then
        return true
    end

    if string.find(typeName, "Bag_AmmoBox", 1, true) then
        return true
    end

    local name = safeCall(function()
        return containerItem:getName()
    end, "") or ""

    return string.find(name, "Ammo Box", 1, true) ~= nil
end

local function shouldReturnUnpackedAmmo(action, item)
    if not action or action._tetrisMagStorageReturn then
        return false
    end

    if not isEnabled() or not action.character or not item or not isMagStorageItem(item) then
        return false
    end

    if action.destContainer ~= action.character:getInventory() then
        return false
    end

    if not isAmmoBoxContainer(action.srcContainer) then
        return false
    end

    return item:getContainer() == action.destContainer
end

local function contextHasOptionNamed(context, name)
    if not context or not name or not context.options then
        return false
    end

    for _, option in pairs(context.options) do
        if option then
            local optionName = option.name or option.text or option.label or option.title
            if optionName == name then
                return true
            end
        end
    end

    return false
end

local function removeContextOptionNamed(context, name)
    if not context or not name then
        return
    end

    if context.removeOptionByName then
        pcall(function()
            context:removeOptionByName(name)
        end)
        return
    end

    if not context.options then
        return
    end

    for i = #context.options, 1, -1 do
        local option = context.options[i]
        if option then
            local optionName = option.name or option.text or option.label or option.title
            if optionName == name then
                table.remove(context.options, i)
            end
        end
    end
end

local function resolvePlayerFromContainerUi(containerUi)
    if containerUi then
        local directPlayer = containerUi.playerObj or containerUi.player
        if directPlayer and directPlayer.getPlayerNum then
            return directPlayer
        end

        local playerNum = containerUi.playerNum
        if type(playerNum) == "number" then
            local playerObj = safeCall(function() return getSpecificPlayer(playerNum) end, nil)
            if playerObj then
                return playerObj
            end
        end

        if type(containerUi.player) == "number" then
            local playerObj = safeCall(function() return getSpecificPlayer(containerUi.player) end, nil)
            if playerObj then
                return playerObj
            end
        end
    end

    return safeCall(function() return getSpecificPlayer(0) end, nil)
        or safeCall(function() return getPlayer() end, nil)
end

local function addContextOption(context, item, container, containerUi)
    if not isEnabled() then
        return
    end

    if not container then
        return
    end

    local containerItem = getContainerItem(container)
    if not containerItem then
        return
    end

    if not TetrisDevTool.isDebugEnabled or not TetrisDevTool.isDebugEnabled() then
        return
    end

    local tetrisMenu = ContextUtil.getOrCreateSubMenu(context, "Tetris")
    local containerMenu = ContextUtil.getOrCreateSubMenu(tetrisMenu, "Container")

    removeContextOptionNamed(containerMenu, "Assign Mag Storage")
    removeContextOptionNamed(containerMenu, "✓ Assign Mag Storage")
    removeContextOptionNamed(containerMenu, "Assign as Mag Container")
    removeContextOptionNamed(containerMenu, "Assigned Mag Container")
    removeContextOptionNamed(containerMenu, "Assign Mag Container")

    local playerObj = resolvePlayerFromContainerUi(containerUi)

    if playerObj then
        normalizeAssignedOrders(playerObj)
    end

    local assigned = MagStorage.isAssignedContainer(container)
    local text = "Assign Mag Container"
    if assigned then
        local order = getAssignedOrder(container) or 1
        text = getOrdinalLabel(order) .. " Assigned Mag Container"
    end

    if not contextHasOptionNamed(containerMenu, text) then
        containerMenu:addOption(text, container, MagStorage.toggleAssignedContainer, playerObj)
    end
end

local function rememberContextStackItems(items)
    if not items then
        return
    end

    MagStorage._contextStackByItemId = MagStorage._contextStackByItemId or {}

    for _, entry in ipairs(items) do
        if entry and not instanceof(entry, "InventoryItem") and entry.items then
            local stackItems = {}
            local seen = {}

            for i = 1, #entry.items do
                local item = entry.items[i]
                local id = itemId(item)
                if item and id and not seen[id] then
                    seen[id] = true
                    table.insert(stackItems, item)
                end
            end

            if #stackItems > 0 then
                local fullType = getFullType(stackItems[1])
                local ids = {}
                for _, item in ipairs(stackItems) do
                    if getFullType(item) == fullType then
                        table.insert(ids, itemId(item))
                    end
                end

                for _, id in ipairs(ids) do
                    MagStorage._contextStackByItemId[id] = {
                        ids = ids,
                        fullType = fullType,
                        tick = MagStorage._tick or 0,
                    }
                end
            end
        elseif entry and instanceof(entry, "InventoryItem") then
            local id = itemId(entry)
            if id then
                MagStorage._contextStackByItemId[id] = {
                    ids = { id },
                    fullType = getFullType(entry),
                    tick = MagStorage._tick or 0,
                }
            end
        end
    end
end

local function findAccessibleItemById(playerObj, id, fullType)
    if not playerObj or not id then
        return nil
    end

    local containers = getAccessibleContainers(playerObj)
    if not containers then
        return nil
    end

    for container in iterJavaList(containers) do
        local item = safeCall(function() return container:getItemWithID(id) end, nil)
        if item and (not fullType or getFullType(item) == fullType) then
            return item
        end
    end

    return nil
end

local function getRememberedStackItems(playerObj, selectedItem, neededCount)
    local selectedId = itemId(selectedItem)
    local fullType = getFullType(selectedItem)
    local remembered = selectedId and MagStorage._contextStackByItemId and MagStorage._contextStackByItemId[selectedId] or nil

    if not remembered or remembered.fullType ~= fullType then
        return nil
    end

    local items = {}
    local seen = {}
    for _, id in ipairs(remembered.ids or {}) do
        if id and not seen[id] then
            local item = findAccessibleItemById(playerObj, id, fullType)
            if item and item:getContainer() and safeCall(function() return item:getContainer():isInCharacterInventory(playerObj) end, false) == true then
                table.insert(items, item)
                seen[id] = true
                if #items >= neededCount then
                    return items
                end
            end
        end
    end

    return nil
end

local function removeExactItemFromTetris(playerObj, item)
    if not playerObj or not item then
        return
    end

    local container = item:getContainer()
    if not container then
        return
    end

    local grid = safeCall(function()
        return ItemContainerGrid.FindInstance(container, playerObj:getPlayerNum())
    end, nil)

    if grid and grid.removeItem then
        safeCall(function() grid:removeItem(item) end, nil)
    end
end

local function queueAmmoBoxToExistingStack(playerObj, boxItem, reason)
    if not boxItem or not itemLooksLikeAmmoBox(boxItem) then
        return false
    end

    if not canReturnAmmoBoxItem(playerObj, boxItem) then
        debugLog("box output left in main inventory: no existing assigned stack", getItemName(boxItem))
        return false
    end

    return MagStorage.queueReturn(playerObj, boxItem, reason or "pack ammo box")
end

local PackAmmoBoxFromStackAction = ISBaseTimedAction:derive("PackAmmoBoxFromStackAction")

function PackAmmoBoxFromStackAction:isValid()
    if not self.character or self.character:isDead() then
        return false
    end

    local liveItems = getRememberedStackItems(self.character, self.selectedItem, self.neededCount)
    return liveItems ~= nil and #liveItems >= self.neededCount
end

function PackAmmoBoxFromStackAction:start()
    if self.setJobType then
        safeCall(function() self:setJobType("Pack Ammo Box") end, nil)
    end

    if self.setActionAnim then
        safeCall(function() self:setActionAnim("Loot") end, nil)
    end
end

function PackAmmoBoxFromStackAction:perform()
    local liveItems = getRememberedStackItems(self.character, self.selectedItem, self.neededCount)
    if not liveItems or #liveItems < self.neededCount then
        ISBaseTimedAction.perform(self)
        return
    end

    local favorite = false
    for i = 1, self.neededCount do
        local item = liveItems[i]
        if item and item:isFavorite() then
            favorite = true
        end
    end

    for i = 1, self.neededCount do
        local item = liveItems[i]
        if item and item:getContainer() then
            removeExactItemFromTetris(self.character, item)
            safeCall(function() item:getContainer():Remove(item) end, nil)
        end
    end

    local box = safeCall(function() return self.character:getInventory():AddItem(self.boxType) end, nil)
    if box then
        if favorite and box.setFavorite then
            safeCall(function() box:setFavorite(true) end, nil)
        end
        queueAmmoBoxToExistingStack(self.character, box, "pack ammo box")
    end

    debugLog("pack-stack complete", tostring(self.ammoType), "count=" .. tostring(self.neededCount), "box=" .. tostring(self.boxType), "routed=" .. tostring(box and canReturnAmmoBoxItem(self.character, box)))
    ISBaseTimedAction.perform(self)
end

function PackAmmoBoxFromStackAction:new(character, selectedItem, data)
    local o = ISBaseTimedAction.new(self, character)
    o.selectedItem = selectedItem
    o.ammoType = getFullType(selectedItem)
    o.boxType = data.box
    o.neededCount = data.count
    o.maxTime = 150
    o.stopOnWalk = true
    o.stopOnRun = true
    return o
end

local function tryQueuePackAmmoBoxFromRememberedStack(selectedItem, recipe, player, all)
    if all == true then
        return false
    end

    local playerObj = getSpecificPlayer(player)
    local data = getPackAmmoBoxData(selectedItem, recipe)
    if not playerObj or not data then
        return false
    end

    local stackItems = getRememberedStackItems(playerObj, selectedItem, data.count)
    if not stackItems or #stackItems < data.count then
        debugLog("pack-stack fallback vanilla", getItemName(selectedItem), "need=" .. tostring(data.count), "remembered=" .. tostring(stackItems and #stackItems or 0))
        return false
    end

    debugLog("pack-stack queued", getItemName(selectedItem), "count=" .. tostring(data.count), "box=" .. tostring(data.box))
    ISTimedActionQueue.add(PackAmmoBoxFromStackAction:new(playerObj, selectedItem, data))
    return true
end

local function startPackingAmmoCraftWatch(playerObj, selectedItem, recipe)
    if not isEnabled() or not playerObj or not selectedItem or not getPackAmmoBoxData(selectedItem, recipe) then
        return false
    end

    local inventory = playerObj:getInventory()
    if not inventory then
        return false
    end

    local key = getPlayerWatchKey(playerObj)
    MagStorage._craftWatches[key] = {
        playerObj = playerObj,
        beforeIds = snapshotMagStorageItems(inventory),
        expires = (MagStorage._tick or 0) + 2400,
        reason = "pack ammo box",
        source = getItemName(selectedItem),
        recipe = getRecipeName(recipe)
    }

    debugLog("craft-watch start", "source=" .. tostring(MagStorage._craftWatches[key].source), "recipe=" .. tostring(MagStorage._craftWatches[key].recipe), "reason=pack ammo box", "expires=" .. tostring(MagStorage._craftWatches[key].expires))
    return true
end


local function postStackReturnedLooseItem(action, item)
    if not action or not action._tetrisMagStorageReturn or not action._tetrisMagStorageTargetStack then
        return false
    end

    if not item or itemLooksLikeAmmoBox(item) or not isMagStorageItem(item) then
        return false
    end

    if item:getContainer() ~= action.destContainer then
        return false
    end

    local target = action._tetrisMagStorageTargetStack
    if target.fullType and getFullType(item) ~= target.fullType then
        return false
    end

    local playerObj = action.character
    local destContainer = action.destContainer
    local gridContainer = safeCall(function()
        return ItemContainerGrid.GetOrCreate(destContainer, playerObj:getPlayerNum())
    end, nil)

    if not gridContainer then
        return false
    end

    local ok = false
    safeCall(function()
        gridContainer:removeItem(item)
    end, nil)

    ok = safeCall(function()
        return gridContainer:insertItem(item, target.x, target.y, target.gridIndex, target.isRotated, target.secondaryTarget)
    end, false) == true

    if not ok then
        local disorganized = safeCall(function()
            return playerObj:hasTrait(CharacterTrait.DISORGANIZED)
        end, false) == true
        ok = safeCall(function()
            return gridContainer:attemptToInsertItem(item, target.isRotated, disorganized)
        end, false) == true
    end

    debugLog("post-stack loose ammo", getItemName(item), "ok=" .. tostring(ok), "x=" .. tostring(target.x), "y=" .. tostring(target.y), "grid=" .. tostring(target.gridIndex))
    return ok
end

Events.OnTick.Add(function()
    MagStorage._tick = (MagStorage._tick or 0) + 1

    for key, watch in pairs(MagStorage._craftWatches) do
        if not watch or not watch.playerObj or MagStorage._tick > (watch.expires or 0) then
            if watch then
                debugLog("craft-watch expired", tostring(watch.reason), tostring(watch.source))
            end
            MagStorage._craftWatches[key] = nil
        else
            scanNewMagStorageItems(watch.playerObj, watch.beforeIds, watch.reason)
        end
    end
end)

Events.OnGameBoot.Add(function()
    if MagStorage._patched then
        return
    end

    debugLog("boot", "enabled=" .. tostring(isEnabled()), "debug=" .. tostring(MagStorage.DEBUG), "multiEMC=true", "instantBoxAmmo=true", "ISRackFirearm=" .. tostring(ISRackFirearm ~= nil), "ISInventoryTransferAction=" .. tostring(ISInventoryTransferAction ~= nil))

    local oldInsertDebugOptions = TetrisDevTool.insertDebugOptions
    function TetrisDevTool.insertDebugOptions(context, item, container, containerUi)
        local result = oldInsertDebugOptions(context, item, container, containerUi)
        addContextOption(context, item, container, containerUi)
        return result
    end

    if ISInventoryPaneContextMenu and ISInventoryPaneContextMenu.createMenu then
        local oldCreateMenu = ISInventoryPaneContextMenu.createMenu
        ISInventoryPaneContextMenu.createMenu = function(player, isInPlayerInventory, items, x, y, origin)
            rememberContextStackItems(items)
            return oldCreateMenu(player, isInPlayerInventory, items, x, y, origin)
        end
        debugLog("createMenu stack capture patched")
    end

    if ISInventoryTransferAction and ISInventoryTransferAction.start then
        local oldTransferStart = ISInventoryTransferAction.start
        function ISInventoryTransferAction:start(...)
            local result = oldTransferStart(self, ...)

            if self._tetrisMagStorageInstantReturn then
                self.maxTime = 0
                if self.action and self.action.setTime then
                    safeCall(function() self.action:setTime(0) end, nil)
                end
                debugLog("instant return start", getItemName(self.item), "dest=" .. getContainerDebugName(self.destContainer))
            end

            return result
        end
    end

    if ISInventoryTransferAction and ISInventoryTransferAction.transferItem then
        local oldTransferItem = ISInventoryTransferAction.transferItem
        function ISInventoryTransferAction:transferItem(item)
            local srcName = getContainerDebugName(self and self.srcContainer)
            local destName = getContainerDebugName(self and self.destContainer)
            local itemName = getItemName(item)
            local isAmmoItem = isAmmo(item)

            if isAmmoItem then
                debugLog("transferItem before", itemName, "src=" .. srcName, "dest=" .. destName, "ammoBoxSrc=" .. tostring(isAmmoBoxContainer(self and self.srcContainer)), "returnAction=" .. tostring(self and self._tetrisMagStorageReturn))
            end

            local result = oldTransferItem(self, item)

            if isAmmoItem then
                debugLog("transferItem after", itemName, "nowContainer=" .. getContainerDebugName(item and item:getContainer()), "shouldReturnUnpacked=" .. tostring(shouldReturnUnpackedAmmo(self, item)))
            end

            postStackReturnedLooseItem(self, item)

            if shouldReturnUnpackedAmmo(self, item) then
                MagStorage.queueReturn(self.character, item, "unpack ammo box")
            end

            return result
        end
    end

    if ISInventoryPaneContextMenu and ISInventoryPaneContextMenu.OnNewCraft then
        local oldOnNewCraft = ISInventoryPaneContextMenu.OnNewCraft
        ISInventoryPaneContextMenu.OnNewCraft = function(selectedItem, recipe, player, all, eatPercentage)
            local playerObj = getSpecificPlayer(player)

            if tryQueuePackAmmoBoxFromRememberedStack(selectedItem, recipe, player, all) then
                return
            end

            startAmmoBoxCraftWatch(playerObj, selectedItem, recipe, "open ammo box")
            startPackingAmmoCraftWatch(playerObj, selectedItem, recipe)
            return oldOnNewCraft(selectedItem, recipe, player, all, eatPercentage)
        end
        debugLog("OnNewCraft watch patched")
    end

    if ISInventoryPaneContextMenu and ISInventoryPaneContextMenu.OnCraft then
        local oldOnCraft = ISInventoryPaneContextMenu.OnCraft
        ISInventoryPaneContextMenu.OnCraft = function(selectedItem, recipe, player, all)
            local playerObj = getSpecificPlayer(player)

            if tryQueuePackAmmoBoxFromRememberedStack(selectedItem, recipe, player, all) then
                return
            end

            startAmmoBoxCraftWatch(playerObj, selectedItem, recipe, "open ammo box")
            startPackingAmmoCraftWatch(playerObj, selectedItem, recipe)
            return oldOnCraft(selectedItem, recipe, player, all)
        end
        debugLog("OnCraft watch patched")
    end

    if ISEjectMagazine and ISEjectMagazine.unloadAmmo then
        local oldUnloadAmmo = ISEjectMagazine.unloadAmmo
        function ISEjectMagazine:unloadAmmo()
            local magType = self.gun and self.gun:getMagazineType() or nil
            local before = snapshotInventoryIdsOfType(self.character:getInventory(), magType)

            local result = oldUnloadAmmo(self)

            local newMag = findNewItemOfType(self.character:getInventory(), magType, before)
            if newMag then
                MagStorage.queueReturn(self.character, newMag, "eject magazine")
            end

            return result
        end
    end

    if ISRackFirearm then
        debugLog("ISRackFirearm detected", "removeBullet=" .. tostring(type(ISRackFirearm.removeBullet)), "rackBullet=" .. tostring(type(ISRackFirearm.rackBullet)), "animEvent=" .. tostring(type(ISRackFirearm.animEvent)))
    else
        debugLog("ISRackFirearm NOT detected")
    end

    if ISRackFirearm and ISRackFirearm.start then
        local oldRackStart = ISRackFirearm.start
        function ISRackFirearm:start()
            local gun = self.gun
            local ammoFullType = nil
            if gun and gun.getAmmoType then
                local ammoType = gun:getAmmoType()
                ammoFullType = ammoType and ammoType:getItemKey() or nil
            end
            debugLog("rack start", "gun=" .. tostring(gun and getFullType(gun) or gun), "ammoType=" .. tostring(ammoFullType), "roundChambered=" .. tostring(gun and gun.isRoundChambered and gun:isRoundChambered()), "spentChambered=" .. tostring(gun and gun.isSpentRoundChambered and gun:isSpentRoundChambered()), "currentAmmo=" .. tostring(gun and gun.getCurrentAmmoCount and gun:getCurrentAmmoCount()))
            rememberActionAmmoSnapshot(self, ammoFullType)
            return oldRackStart(self)
        end
    end

    if ISRackFirearm and ISRackFirearm.removeBullet then
        local oldRackRemoveBullet = ISRackFirearm.removeBullet
        function ISRackFirearm:removeBullet()
            local gun = self.gun
            local ammoFullType = nil
            if gun and gun.getAmmoType then
                local ammoType = gun:getAmmoType()
                ammoFullType = ammoType and ammoType:getItemKey() or nil
            end

            debugLog("rack removeBullet before", "ammoType=" .. tostring(ammoFullType), "mainInv=" .. getContainerDebugName(self.character and self.character:getInventory()))
            rememberActionAmmoSnapshot(self, ammoFullType)

            local result = oldRackRemoveBullet(self)

            debugLog("rack removeBullet after", "ammoType=" .. tostring(ammoFullType))
            queueNewAmmoSinceSnapshot(self, "rack firearm ammo")
            return result
        end
    end

    if ISRackFirearm and ISRackFirearm.animEvent then
        local oldRackAnimEvent = ISRackFirearm.animEvent
        function ISRackFirearm:animEvent(event, parameter)
            debugLog("rack animEvent", tostring(event), tostring(parameter))
            local result = oldRackAnimEvent(self, event, parameter)
            if event == "rackBullet" or event == "unloadFinished" then
                queueNewAmmoSinceSnapshot(self, "rack firearm ammo animEvent")
            end
            return result
        end
    end

    if ISRackFirearm and ISRackFirearm.perform then
        local oldRackPerform = ISRackFirearm.perform
        function ISRackFirearm:perform()
            debugLog("rack perform")
            queueNewAmmoSinceSnapshot(self, "rack firearm ammo perform")
            return oldRackPerform(self)
        end
    end

    if ISUnloadBulletsFromMagazine and ISUnloadBulletsFromMagazine.start then
        local oldMagUnloadStart = ISUnloadBulletsFromMagazine.start
        function ISUnloadBulletsFromMagazine:start()
            if self.magazine and self.magazine.getAmmoType then
                local ammoType = self.magazine:getAmmoType()
                local ammoFullType = ammoType and ammoType:getItemKey() or nil
                rememberActionAmmoSnapshot(self, ammoFullType)
            end

            return oldMagUnloadStart(self)
        end
    end

    if ISUnloadBulletsFromMagazine and ISUnloadBulletsFromMagazine.animEvent then
        local oldMagUnloadAnimEvent = ISUnloadBulletsFromMagazine.animEvent
        function ISUnloadBulletsFromMagazine:animEvent(event, parameter)
            local result = oldMagUnloadAnimEvent(self, event, parameter)

            if event == "RemoveBullet" then
                queueNewAmmoSinceSnapshot(self, "unload magazine ammo")
            end

            return result
        end
    end

    if ISUnloadBulletsFromMagazine and ISUnloadBulletsFromMagazine.perform then
        local oldUnloadPerform = ISUnloadBulletsFromMagazine.perform
        function ISUnloadBulletsFromMagazine:perform()
            queueNewAmmoSinceSnapshot(self, "unload magazine ammo")
            local result = oldUnloadPerform(self)

            if self.magazine then
                if self._tetrisMagStoragePreferredContainer then
                    MagStorage.setPreferredReturnContainer(self.magazine, self._tetrisMagStoragePreferredContainer, "unload magazine preferred")
                end
                if self._itLoadAllMagsCompat then
                    debugLog("queueReturn deferred for LoadAll magazine", getItemName(self.magazine))
                else
                    MagStorage.queueReturn(self.character, self.magazine, "unload magazine")
                end
            end

            return result
        end
    end

    if ISUnloadBulletsFromFirearm and ISUnloadBulletsFromFirearm.new then
        local oldFirearmUnloadNew = ISUnloadBulletsFromFirearm.new
        function ISUnloadBulletsFromFirearm:new(character, gun, ...)
            local action = oldFirearmUnloadNew(self, character, gun, ...)

            if action and gun and gun.getAmmoType then
                local ammoType = gun:getAmmoType()
                local ammoFullType = ammoType and ammoType:getItemKey() or nil
                rememberActionAmmoSnapshot(action, ammoFullType)
            end

            return action
        end
    end

    if ISUnloadBulletsFromFirearm and ISUnloadBulletsFromFirearm.start then
        local oldFirearmUnloadStart = ISUnloadBulletsFromFirearm.start
        function ISUnloadBulletsFromFirearm:start()
            local gun = self.gun or self.weapon or self.firearm
            if gun and gun.getAmmoType then
                local ammoType = gun:getAmmoType()
                local ammoFullType = ammoType and ammoType:getItemKey() or nil
                rememberActionAmmoSnapshot(self, ammoFullType)
            end

            return oldFirearmUnloadStart(self)
        end
    end

    if ISUnloadBulletsFromFirearm and ISUnloadBulletsFromFirearm.animEvent then
        local oldFirearmUnloadAnimEvent = ISUnloadBulletsFromFirearm.animEvent
        function ISUnloadBulletsFromFirearm:animEvent(event, parameter)
            local result = oldFirearmUnloadAnimEvent(self, event, parameter)

            if event == "RemoveBullet" or event == "RemoveRound" or event == "RemoveShell" then
                queueNewAmmoSinceSnapshot(self, "unload firearm ammo")
            end

            return result
        end
    end

    if ISUnloadBulletsFromFirearm and ISUnloadBulletsFromFirearm.perform then
        local oldFirearmUnloadPerform = ISUnloadBulletsFromFirearm.perform
        function ISUnloadBulletsFromFirearm:perform()
            queueNewAmmoSinceSnapshot(self, "unload firearm ammo")
            return oldFirearmUnloadPerform(self)
        end
    end

    if ISLoadBulletsInMagazine and ISLoadBulletsInMagazine.perform then
        local oldLoadPerform = ISLoadBulletsInMagazine.perform
        function ISLoadBulletsInMagazine:perform()
            local result = oldLoadPerform(self)

            if self.magazine then
                if self._tetrisMagStoragePreferredContainer then
                    MagStorage.setPreferredReturnContainer(self.magazine, self._tetrisMagStoragePreferredContainer, "load magazine preferred")
                end
                MagStorage.queueReturn(self.character, self.magazine, "load magazine")
            end

            return result
        end
    end

    MagStorage._patched = true
end)

return MagStorage
