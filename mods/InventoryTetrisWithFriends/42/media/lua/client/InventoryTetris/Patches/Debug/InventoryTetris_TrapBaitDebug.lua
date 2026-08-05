--[[
    Trap bait diagnostic - TEMPORARY, client only.

    Logs the whole "Add Bait" path so a silent failure can be located instead
    of guessed at. Prefix [BAITdiag], so:

        grep -a "\[BAITdiag\]" console.txt

    Set DEBUG_TRAP_BAIT = false before publishing. Left in the repo as a
    fourth Patches/Debug/ file, matching the convention of the three that
    were already here (all default-off with an early return).
]]

local DEBUG_TRAP_BAIT = false

if not DEBUG_TRAP_BAIT then return end

local P = "[BAITdiag]"

local function say(msg) print(P .. " " .. tostring(msg)) end

local function safe(default, fn)
    local ok, res = pcall(fn)
    if ok then return res end
    return default
end

local function containerText(c, mainInv)
    if not c then return "nil" end
    local t = safe("?", function() return tostring(c:getType()) end)
    local holder = safe(nil, function() return c:getContainingItem() end)
    local esMain = (mainInv ~= nil and c == mainInv) and "  <-- INVENTARIO PRINCIPAL" or ""
    if holder then
        return t .. " dentro de " .. safe("?", function() return tostring(holder:getFullType()) end) .. esMain
    end
    return t .. esMain
end

local function dumpQueue(character, label)
    local q = safe(nil, function() return ISTimedActionQueue.getTimedActionQueue(character) end)
    if not q or not q.queue then say("  cola " .. label .. " = vacia") return end
    local names = {}
    for i = 1, #q.queue do names[#names + 1] = tostring(q.queue[i].Type) end
    say("  cola " .. label .. " n=" .. #q.queue .. " [" .. table.concat(names, ", ") .. "]")
end

-- Se instala en el PRIMER tick, no en OnGameStart, y no por capricho: el
-- arreglo (InventoryTetris_TrapBaitMPFix.lua) reemplaza isValid entero desde
-- su propio OnGameStart. Si envolviesemos ahi, el orden de carga decidiria
-- quien gana y podriamos acabar midiendo la version de vanilla en vez de la
-- parcheada. En el primer tick ya han corrido todos los OnGameStart.
local instalado = false

local function instalar()
    if instalado then return end
    instalado = true
    Events.OnTick.Remove(instalar)

    pcall(require, "Traps/ISUI/ISTrapMenu")
    pcall(require, "Traps/TimedActions/ISAddBaitAction")

    say("=== diagnostico de cebo activo ===")
    say("  isClient=" .. tostring(safe("?", isClient))
        .. "  isServer=" .. tostring(safe("?", isServer)))
    say("  STrapSystem=" .. type(STrapSystem)
        .. "  instance=" .. tostring(STrapSystem and STrapSystem.instance))
    say("  CTrapSystem=" .. type(CTrapSystem)
        .. "  instance=" .. tostring(CTrapSystem and CTrapSystem.instance))

    ---------------------------------------------------------------- el clic
    if ISTrapMenu and ISTrapMenu.onAddBait then
        local og = ISTrapMenu.onAddBait
        ISTrapMenu.onAddBait = function(worldobjects, bait, trap, player)
            say("---------- clic en Anadir cebo ----------")
            local inv = safe(nil, function() return player:getInventory() end)
            local id = safe(nil, function() return bait:getID() end)
            local cont = safe(nil, function() return bait:getContainer() end)

            say("  item      = " .. safe("?", function() return bait:getFullType() end))
            say("  id        = " .. tostring(id))
            say("  contenedor= " .. containerText(cont, inv))
            say("  contains()           = " .. tostring(safe("ERR", function() return inv:contains(bait) end)))
            say("  containsRecursive()  = " .. tostring(safe("ERR", function() return inv:containsRecursive(bait) end)))
            say("  containsID()         = " .. tostring(safe("ERR", function() return inv:containsID(id) end)))
            say("  getItemById()        = " .. tostring(safe("ERR", function() return inv:getItemById(id) ~= nil end)))

            dumpQueue(player, "ANTES")
            local r = og(worldobjects, bait, trap, player)
            dumpQueue(player, "DESPUES")
            return r
        end
        say("  envuelto ISTrapMenu.onAddBait")
    else
        say("  AVISO: no existe ISTrapMenu.onAddBait")
    end

    ------------------------------------------------------------- la accion
    if not ISAddBaitAction then
        say("  AVISO: no existe ISAddBaitAction")
        return
    end

    local og_isValid = ISAddBaitAction.isValid
    ---@diagnostic disable-next-line: duplicate-set-field
    function ISAddBaitAction:isValid()
        local r = safe("PETO", function() return og_isValid(self) end)
        local cont = safe(nil, function() return self.bait:getContainer() end)
        local inv = safe(nil, function() return self.character:getInventory() end)
        say("isValid -> " .. tostring(r) .. "   (cebo en " .. containerText(cont, inv) .. ")")
        return r == true
    end

    for _, name in ipairs({ "start", "perform", "stop" }) do
        local og = ISAddBaitAction[name]
        if og then
            ISAddBaitAction[name] = function(self, ...)
                say("accion:" .. name)
                return og(self, ...)
            end
        end
    end

    local og_complete = ISAddBaitAction.complete
    ---@diagnostic disable-next-line: duplicate-set-field
    function ISAddBaitAction:complete()
        say("accion:complete ENTRA")
        local ok, res = pcall(og_complete, self)
        if ok then
            say("accion:complete SALE ok  devuelve=" .. tostring(res))
            return res
        end
        say("accion:complete PETO -> " .. tostring(res))
        return false
    end

    say("  envuelto el ciclo de vida de ISAddBaitAction")
end

Events.OnTick.Add(instalar)
