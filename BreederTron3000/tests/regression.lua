-- Run from the repository root with Lua 5.2 or 5.3.
local function read(path)
    local file = assert(io.open("BreederTron3000/" .. path, "r"))
    local source = file:read("*a")
    file:close()
    return source
end

local function upvalue(fn, name)
    for i = 1, math.huge do
        local key, value = debug.getupvalue(fn, i)
        if key == name then return value end
        assert(key, name)
    end
end

local function testBreeding()
    local inventories = {storage = {}, breeder = {}, scanner = {}, output = {}, garbage = {}}
    local function bee(kind, trait, size)
        local species = {name = "target", uid = "target-uid"}
        local allele = {species = species, fertility = 2, trait = trait}
        return {name = "Forestry:bee" .. kind .. "GE", size = size or 1,
            individual = {displayName = "target", active = allele, inactive = allele}}
    end
    local t = 0
    local warnings = 0
    local sleepAction
    local inputBlocked = false
    local garbageBlocked = false
    local garbageWarnings = 0
    local pulses = 0
    local recoverFromAdjuster
    local transposer = {
        getInventorySize = function() return 16 end,
        getStackInSlot = function(side, slot) return inventories[side][slot] end,
        transferItem = function(from, to, amount, slot, dest)
            local item = inventories[from][slot]
            if not item or (to == "scanner" and (inputBlocked or inventories[to][dest or 1]))
                or (to == "garbage" and garbageBlocked) then
                return 0
            end
            inventories[from][slot] = nil
            if not dest and to == "breeder" then
                dest = item.name == "Forestry:beeDroneGE" and 2 or 1
            end
            dest = dest or 1
            if to == "output" then
                while inventories[to][dest] do dest = dest + 1 end
            end
            inventories[to][dest] = item
            return amount
        end
    }
    local cfg = {
        offspringScanTimeout = 2,
        imprintToleranceCycleLimit = 1,
        queenToleranceAdjustmentLimit = 3,
        port = 3001,
        robotPort = 3000,
        blockBreakerRedstoneInterval = 0.1,
        slot = {scanner = {ToBeAcc = 10, TempAcc = 11, HumAcc = 12}},
        preference = {target = {"left", "right"}}
    }
    local messages = {}
    local modem = {address = "computer"}
    modem.broadcast = function(port, command, id)
        assert(port == 3000 and command == "check")
        messages = {
            {"modem_message", "computer", "other", 3001, 0, command, "old", true},
            {"modem_message", "computer", "other", 3000, 0, command, id, true},
            {"modem_message", "computer", "robot", 3001, 0, command, id, true},
        }
    end
    modem.send = function(address, port, command, id, argument)
        assert(address == "robot" and port == 3000 and command == "place" and argument == "Block (A)-2")
        messages = {{"modem_message", "computer", "other", 3001, 0, command, id, true}}
    end
    local modules = {
        filesystem = {},
        event = {pull = function(timeout)
            local message = table.remove(messages, 1)
            if message then return table.unpack(message) end
            t = t + timeout
        end},
        component = {transposer = transposer, modem = modem, list = function() return {modem = true} end,
            redstone = {setOutput = function(direction, level)
                if direction == "adjuster" then
                    recoverFromAdjuster(level)
                elseif level == 15 then
                    pulses = pulses + 1
                    inventories.output[1], inventories.breeder[1] = inventories.breeder[1], nil
                end
            end}},
        computer = {uptime = function() return t end},
        os = {sleep = function(seconds)
            t = t + seconds
            assert(t < 40, "unexpected permanent wait")
            if sleepAction then sleepAction(seconds) end
        end},
        ["lib.config"] = cfg,
        ["lib.beeGenes"] = assert(load(read("lib/beeGenes.lua")))(),
    }
    local env = setmetatable({
        require = function(name) return modules[name] or {} end,
        print = function(message)
            if message:find("扫描仪扫描超时", 1, true) then warnings = warnings + 1 end
            if message:find("杂物箱无法接收蜂箱产物", 1, true) then garbageWarnings = garbageWarnings + 1 end
        end
    }, {__index = _G})
    local util = assert(load(read("lib/utility.lua"), "utility", "t", env))()
    local side = {storage = "storage", breeder = "breeder", scanner = "scanner", output = "output", garbage = "garbage"}
    inventories.output[8] = {name = "Forestry:beeDroneGE"}
    assert(not util.checkOutputChest(side))
    inventories.output[8] = nil
    assert(util.checkOutputChest(side))

    inventories.breeder[3] = bee("Princess", 1)
    inventories.breeder[4] = bee("Drone", 1)
    inventories.breeder[5] = bee("Drone", 1)
    local leftoverComb = {name = "Forestry:beeCombs", size = 1}
    inventories.breeder[6] = leftoverComb
    garbageBlocked = true
    for slot = 3, 5 do
        inventories.breeder[slot].individual.active = nil
    end
    inputBlocked = true
    local originalOutputRead = transposer.getStackInSlot
    local fullOutputReads = 0
    transposer.getStackInSlot = function(sideName, slot)
        if sideName == side.output and slot == 6 then fullOutputReads = fullOutputReads + 1 end
        return originalOutputRead(sideName, slot)
    end
    sleepAction = function(seconds)
        if t >= 3 and t < 5 then
            assert(warnings == 1)
            inputBlocked = false
        elseif t >= 6 then
            assert(warnings == 2 and seconds == 1)
            inventories.output[1] = bee("Princess", 1)
            inventories.output[9] = bee("Drone", 1, 2)
        end
    end
    local collect = upvalue(util.populateBee, "getScannedOffspring")
    local offspring = collect(side)
    assert(offspring[1] and offspring[9].size == 2 and warnings == 2)
    assert(fullOutputReads <= 8, "waiting for scans should throttle whole output inventory reads")
    transposer.getStackInSlot = originalOutputRead
    assert(inventories.breeder[6] == leftoverComb, "blocked debris prevented collecting offspring")
    inventories.breeder[6] = nil
    garbageBlocked = false
    inventories.output, inventories.scanner = {}, {}
    sleepAction = nil

    inventories.storage[1] = bee("Princess", 1)
    inventories.storage[2] = bee("Drone", 1, 6)
    assert(util.listBeesInStorage(side, true))
    do
        local getStack, transfer = transposer.getStackInSlot, transposer.transferItem
        transposer.getStackInSlot = function() error("sufficient stock should use the existing snapshot") end
        assert(util.populateBee("target", side, 6))
        assert(util.populateBee("target", side, 6))
        assert(util.listBeesInStorage(side, true).target.Drone == 6)
        transposer.getStackInSlot = getStack
        local move = upvalue(upvalue(util.convertPrincess, "safeTransfer"), "transferItem")
        assert(move(side.storage, side.garbage, 1, 2) == 1)
        assert(not util.listBeesInStorage(side, true).target.Drone)
        assert(transfer(side.garbage, side.storage, 1, 1, 2) == 1)
        assert(util.listBeesInStorage(side, true, true, true).target.Drone == 6)
    end
    local target = inventories.storage[1].individual.active
    assert(util.hasImprintedPair("target", side, target))
    inventories.storage[2] = bee("Drone", 2, 6)
    assert(not util.hasImprintedPair("target", side, target))

    inventories.garbage[1] = bee("Princess", 1)
    inventories.garbage[13] = bee("Drone", 1)
    local reserve = upvalue(util.breed, "getBestBreedReserve")
    local score, slot = reserve("target", side)
    assert(score == 2 and slot == 13)

    local pair = {allele1 = {name = "right"}, allele2 = {name = "left"}}
    local other = {allele1 = {name = "x"}, allele2 = {name = "y"}}
    assert(util.processBee("target", {getBeeParents = function() return {other, pair} end}) == pair)

    local routeInputs = {"text", "1.5", "3", "1"}
    local oldIO = env.io
    env.io = {read = function() return table.remove(routeInputs, 1) end}
    assert(util.processBee("Certus", {getBeeParents = function() return {other, pair} end}, "Diamond") == other)
    assert(#routeInputs == 0)
    env.io = oldIO

    inventories.breeder[1] = bee("Queen", 1)
    inventories.breeder[1].individual = {displayName = "target"}
    local climateTransfers = {}
    local originalClimateTransfer = transposer.transferItem
    transposer.transferItem = function(from, to, amount, slot, dest)
        if from == "scanner" and to == "scanner" then
            assert(slot == cfg.slot.scanner.ToBeAcc)
            assert(dest == cfg.slot.scanner.TempAcc or dest == cfg.slot.scanner.HumAcc)
            local queen = assert(inventories.scanner[slot])
            assert(not queen.individual.active and not inventories.output[1])
            climateTransfers[#climateTransfers + 1] = dest
            inventories.scanner[slot], inventories.output[1] = nil, queen
            return amount
        end
        return originalClimateTransfer(from, to, amount, slot, dest)
    end
    local log = {}
    local previousPrint = env.print
    env.print = function(message)
        log[#log + 1] = message
        previousPrint(message)
    end
    local canBreed = false
    local polls = 0
    local adjustmentSettings = {useAcclimatiser = true, timeout = 1}
    sleepAction = function(seconds)
        if seconds == 1 then
            polls = polls + 1
            canBreed = polls == 3
        end
    end
    assert(util.adjustToleranceIfNeeded({canBreed = function() return canBreed end}, side, adjustmentSettings))
    assert(polls == 3 and pulses == 3 and inventories.breeder[1])
    assert(#climateTransfers == 6)
    for slot = 1, #climateTransfers, 2 do
        assert(climateTransfers[slot] == cfg.slot.scanner.TempAcc and climateTransfers[slot + 1] == cfg.slot.scanner.HumAcc)
    end
    assert(table.concat(log, "\n"):find("蜂后无法繁育", 1, true))
    local _, interventionWarnings = table.concat(log, "\n"):gsub("仍无法繁育", "")
    assert(interventionWarnings == 1)

    log = {}
    local finishedPrincess = {name = "Forestry:beePrincessGE", size = 1}
    local apiary = {canBreed = function()
        -- Checking canBreed may flush a princess into the output inventory.
        inventories.breeder[9] = finishedPrincess
        return false
    end}
    assert(not util.adjustToleranceIfNeeded(apiary, side, {}))
    assert(inventories.breeder[9] == finishedPrincess and pulses == 3)
    assert(#log == 0, "a finished cycle should not be reported as blocked")

    inventories.breeder = {[1] = bee("Queen", 1)}
    inventories.breeder[1].individual = {displayName = "target"}
    sleepAction = function(seconds)
        assert(seconds < 1, "a finished cycle should not wait for intervention")
    end
    local climateChecks = 0
    apiary = {canBreed = function()
        climateChecks = climateChecks + 1
        if climateChecks == 2 then
            inventories.breeder[1], inventories.breeder[9] = nil, finishedPrincess
        end
        return false
    end}
    assert(util.adjustToleranceIfNeeded(apiary, side, adjustmentSettings))
    assert(climateChecks == 2 and pulses == 4)
    assert(#climateTransfers == 8)
    assert(not table.concat(log, "\n"):find("仍无法繁育", 1, true))
    local originalForceImprint = util.forceImprintIfNeeded
    local waitForCycle = upvalue(util.populateBee, "waitForBeeCycle")
    for _, dies in ipairs({false, true}) do
        local queen = bee("Queen", 1)
        queen.individual = {displayName = "target"}
        inventories.breeder = {[1] = queen}
        local imprints, oldPulses = 0, pulses
        util.forceImprintIfNeeded = function(output, slot, layout, force)
            assert(output == side.output and layout == side and force)
            assert(inventories.output[slot] == queen and pulses == oldPulses + 4)
            imprints = imprints + 1
            if dies then inventories.output[slot] = nil end
            return dies
        end
        sleepAction = function()
            if imprints > 0 and inventories.breeder[1] == queen then
                inventories.breeder = {[9] = finishedPrincess}
            end
        end
        local adjusted, reason = waitForCycle(side, {canBreed = function() return false end}, adjustmentSettings,
            nil, nil, nil, true)
        assert(imprints == 1 and not next(inventories.output))
        if dies then
            assert(not adjusted and reason == "retry" and not next(inventories.breeder))
        else
            assert(adjusted and not reason and inventories.breeder[9] == finishedPrincess)
        end
    end
    util.forceImprintIfNeeded = originalForceImprint
    pulses = 1
    env.print = previousPrint
    transposer.transferItem = originalClimateTransfer

    local configPath = "/home/acclimatiserConfig.lua"
    local oldSettings = {useAcclimatiser = true, timeout = 10, temperature = 1, humidity = -1}
    modules.acclimatiserConfig = oldSettings
    local configFs = modules.filesystem
    configFs.exists = function(path)
        assert(path == configPath)
        return true
    end
    assert(util.getOrCreateAcclimatiserConfig() == oldSettings)

    local inputs = {"y", "10"}
    env.io = {read = function() return table.remove(inputs, 1) end}
    configFs.exists = function() return false end
    local configLines = {}
    configFs.open = function(path, mode)
        assert(path == configPath and mode == "w")
        return {
            write = function(_, line) configLines[#configLines + 1] = line end,
            close = function() end
        }
    end
    local newSettings = util.getOrCreateAcclimatiserConfig()
    local written = assert(load(table.concat(configLines)))()
    assert(newSettings.useAcclimatiser and newSettings.timeout == 10 and #inputs == 0)
    assert(written.useAcclimatiser and written.timeout == 10 and not written.temperature and not written.humidity)

    local sideConfigPath = "/home/sideConfig.lua"
    local saved = {[sideConfigPath] = "old directions", [configPath] = "old adjustments"}
    configFs.exists = function(path) return saved[path] ~= nil end
    configFs.open = function(path, mode)
        assert(saved[path] and mode == "w")
        local lines = {}
        return {
            write = function(_, line) lines[#lines + 1] = line end,
            close = function() saved[path] = table.concat(lines) end
        }
    end
    modules["lib.utility"] = util
    modules.shell = {parse = function(option)
        assert(option == "--configure")
        return {}, {configure = true}
    end}
    local previousList = modules.component.list
    local installedBreeder = "tile_for_apiculture_0_name"
    modules.component.list = function(kind)
        assert(kind == "for_alveary_0" or kind == "tile_for_apiculture_0_name")
        return kind == installedBreeder and {true} or {}
    end
    local configure = assert(load(read("BreederTron3000.lua"), "CLI", "t", env))
    inputs = {"1", "2", "3", "4", "5", "6", "n", "20"}
    configure("-configure")
    local directions = assert(load(saved[sideConfigPath]))()
    local adjustment = assert(load(saved[configPath]))()
    assert(directions.storage == 0 and directions.scanner == 1 and directions.output == 2 and directions.garbage == 3)
    assert(directions.apiaryBreaker == 4 and directions.acclimatiserBreaker == 5)
    assert(adjustment.useAcclimatiser == false and adjustment.timeout == 20 and #inputs == 0)

    installedBreeder = "for_alveary_0"
    local savedAdjustment = saved[configPath]
    inputs = {"2", "3", "4", "5", "6", "1"}
    configure("-configure")
    assert(assert(load(saved[sideConfigPath]))().storage == 1 and #inputs == 0)
    assert(saved[configPath] == savedAdjustment)

    local savedDirections = saved[sideConfigPath]
    inputs = {"1"}
    assert(not pcall(configure, "-configure"))
    assert(saved[sideConfigPath] == savedDirections and saved[configPath] == savedAdjustment)
    modules.component.list = previousList
    env.io = nil

    t = 0
    inventories.breeder, inventories.garbage, inventories.storage = {}, {}, {}
    local original = bee("Princess", 1)
    original.individual.displayName = "other"
    inventories.storage[1] = original
    inventories.storage[4], inventories.storage[5] = bee("Drone", 1), bee("Drone", 1)
    for _, slot in ipairs({4, 5}) do
        inventories.storage[slot].individual.active.temperatureTolerance = "NONE"
        inventories.storage[slot].individual.active.humidityTolerance = "BOTH_5"
    end
    local lowFertilityDrone = bee("Drone", 1)
    lowFertilityDrone.individual.active.fertility = 1
    inventories.storage[2] = lowFertilityDrone
    local wrongSpecies = bee("Drone", 1)
    wrongSpecies.individual.active.species.uid = "other-target-uid"
    inventories.storage[3], inventories.storage[160] = wrongSpecies, bee("Drone", 1)
    local findConversionDrones = upvalue(util.convertPrincess, "findConversionDrones")
    local lookups = 0
    local snapshot = setmetatable({}, {__index = function(_, slot)
        lookups = lookups + 1
        return inventories.storage[slot]
    end})
    local candidates, count = findConversionDrones(snapshot, 160, "target")
    assert(lookups == 159 and count == 2 and table.concat(candidates, ",") == "4,5")
    local oldSize, oldRead, oldTransfer = transposer.getInventorySize, transposer.getStackInSlot, transposer.transferItem
    local storageReads = 0
    transposer.getInventorySize = function(sideName) return sideName == side.storage and 160 or oldSize(sideName) end
    transposer.getStackInSlot = function(sideName, slot)
        if sideName == side.storage then storageReads = storageReads + 1 end
        return oldRead(sideName, slot)
    end
    local generation = 0
    transposer.transferItem = function(from, to, amount, slot, dest)
        local moved = oldTransfer(from, to, amount, slot, dest)
        if inventories.breeder[1] and inventories.breeder[2] then
            generation = generation + 1
            inventories.breeder[1], inventories.breeder[2] = nil, nil
            inventories.breeder[3] = bee("Princess", 1)
            inventories.breeder[3].individual.active.temperatureTolerance = "BOTH_5"
            inventories.breeder[3].individual.active.humidityTolerance = "BOTH_5"
            if generation == 1 then
                -- The species is already pure, but the failed cross left fertility 1.
                inventories.breeder[3].individual.active.fertility = 1
            end
        end
        return moved
    end
    sleepAction = function() error("an already finished conversion should not wait") end
    assert(util.convertPrincess("target", side, 2))
    assert(generation == 2 and inventories.storage[1].individual.displayName == "target")
    assert(not inventories.storage[4] and not inventories.storage[5])
    assert(inventories.storage[2] == lowFertilityDrone)
    assert(inventories.storage[1].individual.active.fertility == 2
        and inventories.storage[1].individual.inactive.fertility == 2)
    assert(inventories.storage[1].individual.active.temperatureTolerance == "BOTH_5")
    assert(inventories.storage[3] == wrongSpecies and inventories.storage[160])
    assert(storageReads <= 165, "conversion should read the large inventory only once")
    generation = 0
    inventories.storage[1] = original
    inventories.storage[4] = bee("Drone", 1)
    inventories.storage[4].individual.active.temperatureTolerance = "NONE"
    assert(util.convertPrincess("target", side, 1, nil, nil, true))
    assert(generation == 1 and inventories.storage[1].individual.displayName == "target")
    assert(inventories.storage[1].individual.active.fertility == 1)
    transposer.getInventorySize, transposer.getStackInSlot, transposer.transferItem = oldSize, oldRead, oldTransfer
    assert(not util.breed("target", pair, side))

    inventories.breeder, inventories.storage = {}, {[1] = bee("Princess", 1), [2] = bee("Drone", 1)}
    assert(util.listBeesInStorage(side, true, true, true))
    local fullStockReads = 0
    local readStock = transposer.getStackInSlot
    transposer.getStackInSlot = function(sideName, slot)
        if sideName == side.storage and slot == 16 then fullStockReads = fullStockReads + 1 end
        return readStock(sideName, slot)
    end
    local requested = 0
    cfg.imprintToleranceCycleLimit = 2
    sleepAction = function()
        if inventories.breeder[1] and inventories.breeder[2] then
            requested = requested + 1
            inventories.breeder[1], inventories.breeder[2] = nil, nil
            inventories.breeder[3], inventories.breeder[4] = bee("Princess", 1), bee("Drone", 2)
        end
    end
    assert(not util.populateBee("target", side, 16) and requested == 2)
    assert(fullStockReads == 0, "population rounds should reuse the storage view after scanning")
    assert(util.listBeesInStorage(side, true).target.Drone == 1 and fullStockReads == 1)
    transposer.getStackInSlot = readStock
    cfg.imprintToleranceCycleLimit = 1
    assert(util.findRobot() == "robot")
    local requestRobot = upvalue(util.findRobot, "requestRobot")
    assert(not requestRobot("robot", "place", "Block (A)-2"))
    util.returnRobotSupplies("robot") -- An older robot must not receive the new command.

    modem.broadcast = function(port, command, id)
        messages = {{"modem_message", "computer", "robot", 3001, 0, command, id, true, "inspect", true}}
    end
    local routeCondition = "Requires Stone as a foundation."
    local route = {allele1 = {name = "A"}, allele2 = {name = "B"}, specialConditions = {routeCondition, "Requires the Moon."}}
    local calls, notices = {}, {}
    local prepared, returnRequests = 0, 0
    modem.send = function(address, port, command, id, name, blockName, condition, otherCondition, parents)
        assert(address == "robot" and port == 3000)
        if command == "returnSupplies" then
            returnRequests = returnRequests + 1
            messages = {{"modem_message", "computer", "robot", 3001, 0, command, id, false, "", false, "AE 未接收物品。"}}
            return
        end
        assert(name == "target" and blockName == "Stone" and condition == routeCondition)
        if otherCondition ~= "Requires the Moon." then parents = otherCondition end
        assert(parents == "foundationParents:A\nB" or parents == "foundationParents:left\nright")
        calls[#calls + 1] = command
        if command == "inspect" then
            messages = {{"modem_message", "computer", "robot", 3001, 0, command, id, true, "",
                "missing", "请手动制造基底并放入 AE：Stone"}}
        elseif command == "prepare" then
            prepared = prepared + 1
            local ready = prepared >= 3
            messages = {{"modem_message", "computer", "robot", 3001, 0, command, id, ready, "",
                ready, prepared == 2 and "药水不可用" or "", prepared == 1 and "missing" or ""}}
        else
            error("unexpected robot command")
        end
    end
    assert(util.findRobot() == "robot")
    local originalPrint = env.print
    env.print = function(message) notices[#notices + 1] = message end
    env.io = {read = function() return "ok" end}
    assert(util.confirmBreedingPlan({target = route}, "robot", false))
    assert(table.concat(calls, ",") == "inspect")
    assert(table.concat(notices, "\n"):find("请手动制造基底并放入 AE：Stone", 1, true))
    assert(table.concat(notices, "\n"):find("Requires the Moon.", 1, true))
    util.returnRobotSupplies("robot")
    assert(returnRequests == 1 and table.concat(notices, "\n"):find("AE 未接收物品。", 1, true))
    t, sleepAction = 0, nil
    env.print = originalPrint

    t = 0
    local waitForBeeCycle = upvalue(util.populateBee, "waitForBeeCycle")
    local drone = bee("Drone", 1)
    local unscannedDrone = {name = "Forestry:beeDroneGE", size = 1}
    local comb = {name = "Forestry:beeCombs", size = 2}
    local brood = {[3] = comb, [4] = drone, [5] = unscannedDrone}
    for slot = 6, 9 do brood[slot] = bee("Drone", 1) end
    inventories.breeder, inventories.garbage = brood, {}
    garbageBlocked = true
    local blockedPolls = 0
    local princess = bee("Princess", 1)
    sleepAction = function(seconds)
        assert(brood[4] == drone and brood[5] == unscannedDrone)
        if brood[3] == comb then
            assert(seconds == 1 and garbageWarnings == 1)
            blockedPolls = blockedPolls + 1
            garbageBlocked = blockedPolls < 2
        else
            assert(brood[3] == nil and inventories.garbage[1] == comb)
            brood[3] = princess
        end
    end
    waitForBeeCycle(side)
    assert(blockedPolls == 2 and garbageWarnings == 1 and brood[3] == princess)
    assert(brood[4] == drone and brood[5] == unscannedDrone)

    t = 0
    local oldDrone, otherOldDrone = bee("Drone", 2), bee("Drone", 3)
    local unrelated = bee("Drone", 5)
    unrelated.individual.displayName = "another species"
    local matching = bee("Drone", 1)
    local template = bee("Drone", 3)
    inventories.storage = {[1] = oldDrone, [2] = otherOldDrone, [3] = unrelated, [4] = matching, [16] = template}
    inventories.output = {[1] = princess, [2] = bee("Drone", 1, 2)}
    local originalTransfer = transposer.transferItem
    local blockFirst = true
    local snapshots = 0
    transposer.getAllStacks = function(sideName)
        assert(sideName == "storage")
        snapshots = snapshots + 1
        return {getAll = function()
            local slots = {}
            for slot, item in pairs(inventories.storage) do slots[slot - 1] = item end
            return slots
        end}
    end
    transposer.transferItem = function(from, to, amount, slot, dest)
        if from == "storage" and to == "garbage" and slot == 1 and blockFirst then
            return 0
        end
        if from == "output" and to == "storage" then
            assert(dest ~= 3 and dest ~= 16, "tried to stack incompatible drones or use template slot")
            if slot == 2 then
                assert(dest == 4)
                matching.size = matching.size + amount
                inventories.output[2] = nil
                return amount
            end
        end
        return originalTransfer(from, to, amount, slot, dest)
    end
    sleepAction = function()
        assert(not inventories.storage[2], "a blocked slot prevented cleanup of another slot")
        blockFirst = false
    end
    local clean = upvalue(util.imprintFromTemplate, "cleanImprintStorage")
    local archive = upvalue(util.imprintFromTemplate, "storeRecoveredBee")
    local view = clean(side, princess, "target")
    archive(side, 1, 1, view)
    archive(side, 2, 2, view)
    assert(snapshots == 1 and not next(inventories.output))
    assert(inventories.storage[1] == princess and matching.size == 3)
    assert(inventories.storage[3] == unrelated and inventories.storage[16] == template)

    local continueImprinting = upvalue(util.imprintFromTemplate, "continueImprinting")
    transposer.transferItem = function(from, to, amount, slot, dest)
        if from == "output" and to == "breeder" then
            local item = inventories.output[slot]
            assert(dest == (item.name == "Forestry:beeDroneGE" and 2 or 1))
        end
        return originalTransfer(from, to, amount, slot, dest)
    end
    local previousSnapshots = snapshots
    inventories.storage = {}
    view = nil
    for round = 1, 2 do
        local reserveDrone = bee("Drone", round + 4)
        local scannedOffspring = {[1] = princess, [2] = drone, [3] = reserveDrone}
        inventories.output = {[1] = princess, [2] = drone, [3] = reserveDrone}
        inventories.breeder = {}
        view = continueImprinting(side, 1, 2, scannedOffspring, view)
        assert(inventories.breeder[1] == princess and inventories.breeder[2] == drone)
        assert(not next(inventories.output))
        assert(inventories.storage[round] == reserveDrone)
    end
    assert(snapshots == previousSnapshots + 1, "each round reread storage")

    local templateSpecies = {name = "template", uid = "template-uid"}
    local templateChild = bee("Drone", 1)
    templateChild.individual.displayName = templateSpecies.name
    templateChild.individual.active.species = templateSpecies
    local existingTemplate = bee("Drone", 1)
    existingTemplate.individual.displayName = templateSpecies.name
    existingTemplate.individual.active.species = templateSpecies
    inventories.storage = {[16] = existingTemplate}
    inventories.garbage = {}
    local targetChild = bee("Drone", 1)
    inventories.output = {[1] = princess, [2] = drone, [3] = templateChild, [4] = targetChild}
    inventories.breeder = {}
    local offspring = {[1] = princess, [2] = drone, [3] = templateChild, [4] = targetChild}
    continueImprinting(side, 1, 2, offspring, nil, templateSpecies)
    assert(inventories.garbage[1] == templateChild)
    assert(inventories.storage[1] == targetChild and inventories.storage[16] == existingTemplate)
    assert(not next(inventories.output))

    -- The template's species may also need imprinting, with the only drones in the template slot.
    cfg.activeBonus, cfg.geneWeights, cfg.targetSum = 1, {trait = 1}, 2.0
    inventories.storage = {[1] = bee("Princess", 2), [16] = bee("Drone", 1)}
    inventories.breeder, inventories.output = {}, {}
    transposer.transferItem = function() error("the last template drone must be retained") end
    assert(not util.imprintFromTemplate("target", side))
    inventories.storage[16].size = 2
    local templateUsed = false
    transposer.transferItem = function(from, to, amount, slot, dest)
        if from == "storage" and to == "breeder" and slot == 16 then
            assert(amount == 1 and not templateUsed)
            inventories.storage[16].size = 1
            inventories.breeder[2] = bee("Drone", 1)
            templateUsed = true
            return 1
        end
        return originalTransfer(from, to, amount, slot, dest)
    end
    sleepAction = function()
        assert(templateUsed and inventories.breeder[1] and inventories.breeder[2])
        inventories.breeder = {[3] = bee("Princess", 1), [4] = bee("Drone", 1)}
    end
    transposer.getAllStacks = nil
    assert(util.imprintFromTemplate("target", side))
    assert(templateUsed and inventories.storage[16].size == 1)
    assert(util.hasImprintedPair("target", side, inventories.storage[16].individual.active))

    local oldStock = bee("Drone", 9)
    inventories.storage[8] = oldStock
    local previousPrincess = inventories.storage[1]
    local imprinted, matchingCount = util.imprintFromTemplate("target", side)
    assert(not imprinted and matchingCount == 1 and inventories.storage[8] == oldStock)
    imprinted, matchingCount = util.imprintFromTemplate("target", side, nil, nil, nil, true)
    assert(not imprinted and matchingCount == 1 and not inventories.storage[8])
    assert(inventories.storage[1] == previousPrincess and inventories.storage[16].size == 1)

    local function toleranceBee(kind, tempCopies, humidCopies)
        local item = bee(kind, 1)
        local active, inactive = {}, {}
        for gene, value in pairs(item.individual.active) do
            active[gene], inactive[gene] = value, value
        end
        active.temperatureTolerance = tempCopies >= 1 and "BOTH_5" or "NONE"
        inactive.temperatureTolerance = tempCopies == 2 and "BOTH_5" or "NONE"
        active.humidityTolerance = humidCopies >= 1 and "BOTH_5" or "NONE"
        inactive.humidityTolerance = humidCopies == 2 and "BOTH_5" or "NONE"
        item.individual.active, item.individual.inactive = active, inactive
        return item
    end

    local missingTolerance = upvalue(util.imprintFromTemplate, "getMissingTolerance")
    for mother = 0, 2 do
        for father = 0, 2 do
            local princess = toleranceBee("Princess", mother, father)
            local drone = toleranceBee("Drone", father, mother)
            assert((missingTolerance(princess, drone) == nil) == (mother + father >= 2))
        end
    end
    local missing = missingTolerance(toleranceBee("Princess", 0, 2), toleranceBee("Drone", 1, 0))
    assert(missing.temperatureTolerance and not missing.humidityTolerance)
    missing = missingTolerance(toleranceBee("Princess", 1, 0), toleranceBee("Drone", 1, 0))
    assert(not missing.temperatureTolerance and missing.humidityTolerance)

    -- A fast cycle can finish during the last parent transfer without exposing a queen.
    local parents = {toleranceBee("Princess", 1, 2), toleranceBee("Drone", 1, 2)}
    local fastTemplate = toleranceBee("Drone", 2, 2)
    inventories.storage = {[1] = parents[1], [2] = parents[2], [16] = fastTemplate}
    inventories.breeder, inventories.output, inventories.scanner = {}, {}, {}
    side.acclimatiserBreaker = "adjuster"
    local fastCycles, machineInputs = 0, 0
    local levels = {}
    recoverFromAdjuster = function(level)
        levels[#levels + 1] = level
        if level == 15 then
            local machineSlot = cfg.slot.scanner.TempAcc
            local adjusted = assert(inventories.scanner[machineSlot])
            adjusted.individual.active.temperatureTolerance = "BOTH_5"
            adjusted.individual.inactive.temperatureTolerance = "BOTH_5"
            inventories.scanner[machineSlot], inventories.output[1] = nil, adjusted
        end
    end
    sleepAction = nil
    transposer.transferItem = function(from, to, amount, slot, dest)
        if from == "scanner" and to == "scanner" then
            assert(dest == cfg.slot.scanner.TempAcc and not next(inventories.output))
            assert(inventories.breeder[1] == nil and inventories.breeder[2])
            machineInputs = machineInputs + 1
        end
        local moved = originalTransfer(from, to, amount, slot, dest)
        if to == "breeder" and inventories.breeder[1] and inventories.breeder[2] then
            fastCycles = fastCycles + 1
            local copies = fastCycles == 1 and 0 or 2
            if fastCycles == 2 then
                assert(from == "scanner" and machineInputs == 1)
            end
            inventories.breeder = {[3] = toleranceBee("Princess", copies, 2), [4] = toleranceBee("Drone", copies, 2)}
        end
        return moved
    end
    cfg.imprintToleranceCycleLimit = 3
    assert(util.imprintFromTemplate("target", side, nil, {canBreed = function() error("no queen is visible") end},
        {useAcclimatiser = true, timeout = 1}))
    assert(fastCycles == 2 and machineInputs == 1 and table.concat(levels, ",") == "15,0")
    assert(not next(inventories.output) and not next(inventories.scanner) and pulses == 1)
    cfg.imprintToleranceCycleLimit = 1
    transposer.transferItem = originalTransfer

    local normalPrincess, normalDrone = toleranceBee("Princess", 0, 0), toleranceBee("Drone", 0, 0)
    local fullPrincess, fullDrone = toleranceBee("Princess", 2, 2), toleranceBee("Drone", 2, 2)
    for _, item in ipairs({normalDrone, fullDrone}) do
        item.individual.displayName = "other"
        item.individual.active.species = {name = "other"}
        item.individual.inactive.species = item.individual.active.species
    end
    inventories.storage = {normalPrincess, normalDrone, fullPrincess, fullDrone}
    local cross = {allele1 = {name = "target"}, allele2 = {name = "other"}}
    local pSlot, dSlot = util.findPair(cross, side)
    assert(pSlot == 1 and dSlot == 2)
    pSlot, dSlot = util.findPair(cross, side, true)
    assert(pSlot == 3 and dSlot == 4)

    -- Repeated imprint selection must not reread nonmatching stacks from the component.
    local originalGetStack = transposer.getStackInSlot
    local storageReads = 0
    transposer.getStackInSlot = function(which, slot)
        if which == side.storage then storageReads = storageReads + 1 end
        return originalGetStack(which, slot)
    end
    local indexStorage = upvalue(util.imprintFromTemplate, "indexStorage")
    local tolerancePrincess = toleranceBee("Princess", 0, 0)
    local toleranceDrone = toleranceBee("Drone", 0, 0)
    local targetGenes = toleranceBee("Drone", 2, 2).individual.active
    local inventory = {[16] = toleranceBee("Drone", 2, 2)}
    for slot = 1, 10 do inventory[slot] = toleranceBee("Drone", 0, 0) end
    inventories.storage = inventory
    local choose = upvalue(util.imprintFromTemplate, "chooseToleranceDrone")
    for _ = 1, 3 do
        local index = indexStorage(16, inventory)
        assert(not util.findImprintedStockDrone("target", side, targetGenes, tolerancePrincess, index))
        assert(choose(side, tolerancePrincess, toleranceDrone, 1, "target", true, index) == side.output)
    end
    assert(storageReads == 3, "only the best tolerance candidate should get a fresh slot read")
    inventory[11], inventory[12] = toleranceBee("Drone", 2, 2), toleranceBee("Drone", 2, 2)
    local index = indexStorage(16, inventory)
    assert(util.findImprintedStockDrone("target", side, targetGenes, tolerancePrincess, index) == 11)
    assert(storageReads == 5, "the two matching stacks must be rechecked")
    inventories.storage = {}
    assert(not util.findImprintedStockDrone("target", side, targetGenes, tolerancePrincess, index))
    transposer.getStackInSlot = originalGetStack

    local waitForMachineOutput = upvalue(util.breedByMutatron, "waitForMachineOutput")
    sleepAction = function()
        if t >= 5 then inventories.output[3] = drone end
    end
    assert(waitForMachineOutput(side, 3, "工业压印机") == drone)

    local safeTransfer = upvalue(collect, "safeTransfer")
    inventories.output[3] = bee("Drone", 1, 3)
    local amounts = {}
    transposer.transferItem = function(from, to, amount, slot)
        amounts[#amounts + 1] = amount
        local remaining = inventories[from][slot].size
        if remaining > 1 then
            inventories[from][slot].size = remaining - 1
        else
            inventories[from][slot] = nil
        end
        return 1
    end
    sleepAction = function() error("transfer slept despite progress") end
    safeTransfer("output", "garbage", 3, 3, "output", "garbage")
    assert(table.concat(amounts, ",") == "3,2,1" and not inventories.output[3])

    local loadPopulationPair = upvalue(util.populateBee, "loadPopulationPair")
    local parentPrincess, parentDrone = bee("Princess", 1), bee("Drone", 1)
    local transfers = {}
    transposer.transferItem = function(from, to, amount, slot, dest)
        assert(from == "breeder" and to == "breeder" and amount == 1)
        transfers[#transfers + 1] = dest
        return originalTransfer(from, to, amount, slot, dest)
    end
    inventories.breeder = {[3] = parentPrincess}
    sleepAction = function()
        assert(table.concat(transfers, ",") == "2")
        assert(inventories.breeder[3] == parentPrincess and not inventories.breeder[1])
        inventories.breeder[4] = parentDrone
    end
    loadPopulationPair(side, "breeder", 4, "breeder", 3)
    assert(table.concat(transfers, ",") == "2,2,1")
    assert(inventories.breeder[1] == parentPrincess and inventories.breeder[2] == parentDrone)

    transfers = {}
    inventories.breeder = {[3] = parentPrincess, [4] = parentDrone}
    local readStack = transposer.getStackInSlot
    local reads = 0
    transposer.getStackInSlot = function(sideName, slot)
        assert(sideName == "breeder" and slot == 2)
        reads = reads + 1
        return readStack(sideName, slot)
    end
    sleepAction = function() error("successful transfer should not sleep") end
    loadPopulationPair(side, "breeder", 4, "breeder", 3)
    transposer.getStackInSlot = readStack
    assert(table.concat(transfers, ",") == "2,1" and reads == 1)

    transfers = {}
    inventories.breeder = {[3] = parentPrincess, [4] = parentDrone}
    transposer.transferItem = function(from, to, amount, slot, dest)
        transfers[#transfers + 1] = dest
        if dest == 2 then
            inventories.breeder[4] = nil
            return 1
        end
        return originalTransfer(from, to, amount, slot, dest)
    end
    sleepAction = function()
        assert(table.concat(transfers, ",") == "2" and not inventories.breeder[1])
        inventories.breeder[2] = parentDrone
    end
    assert(not loadPopulationPair(side, "breeder", 4, "breeder", 3))
    assert(table.concat(transfers, ",") == "2,1" and inventories.breeder[1] == parentPrincess)

    local getStableBrood = upvalue(util.populateBee, "getStableBrood")
    inventories.breeder = {[3] = parentPrincess, [4] = unscannedDrone}
    transposer.transferItem = function() error("a bee without metadata was treated as debris") end
    assert(not getStableBrood(side, parentPrincess, "target"))
    assert(inventories.breeder[3] == parentPrincess and inventories.breeder[4] == unscannedDrone)
    inventories.breeder[4] = parentDrone
    local princessSlot, droneSlot = getStableBrood(side, parentPrincess, "target")
    assert(princessSlot == 3 and droneSlot == 4)

    inventories.breeder = {[1] = bee("Queen", 1)}
    sleepAction = function()
        inventories.breeder[1], inventories.breeder[9] = nil, finishedPrincess
    end
    waitForBeeCycle(side, {canBreed = function() error("known max tolerance should skip climate rescue") end},
        {useAcclimatiser = true}, true)
    assert(pulses == 1)

    transposer.transferItem = originalTransfer

    -- Ordinary breeding must check the queen again after reinserting hybrid offspring.
    local left = bee("Princess", 1)
    local right = bee("Drone", 1)
    left.individual.displayName = "left"
    right.individual.displayName = "right"
    local hybrid = bee("Princess", 2)
    hybrid.individual.inactive = left.individual.active
    hybrid.individual.inactive.species = {name = "left"}
    inventories.storage = {[1] = left, [2] = right}
    inventories.breeder, inventories.output = {}, {}
    t = 0
    local generation, checks = 0, 0
    local apiary = {}
    local acclimatiser = {useAcclimatiser = true}
    local originalAdjust = util.adjustToleranceIfNeeded
    util.adjustToleranceIfNeeded = function(device, layout, settings, missing)
        assert(device == apiary and layout == side and settings == acclimatiser and missing == nil)
        checks = checks + 1
        assert(generation == checks)
        inventories.breeder[1] = nil
        inventories.breeder[3] = generation == 1 and hybrid or bee("Princess", 3)
        inventories.breeder[4] = generation == 1 and right or bee("Drone", 3)
        return generation == 2
    end
    sleepAction = function()
        if inventories.breeder[1] and inventories.breeder[2] then
            generation = generation + 1
            inventories.breeder[1], inventories.breeder[2] = bee("Queen", generation), nil
        end
    end
    local breedingData = {allele1 = {name = "left"}, allele2 = {name = "right"},
        chance = 8, specialConditions = {routeCondition}}
    local confirmations = 0
    env.io = {read = function()
        confirmations = confirmations + 1
        assert(confirmations <= 2 and prepared == confirmations)
        assert(inventories.storage[1] == left and inventories.storage[2] == right)
        assert(not next(inventories.breeder) and not next(inventories.output))
        return "retry"
    end}
    assert(util.breed("target", breedingData, side, "robot", apiary, acclimatiser))
    assert(confirmations == 2 and table.concat(calls, ",") == "inspect,prepare,prepare,prepare")
    assert(generation == 2 and checks == 2 and not next(inventories.output))

    -- Failed manual offspring must trigger normal parent recovery and retry.
    local originalConvert, originalPopulate = util.convertPrincess, util.populateBee
    local converted, replenished = 0, 0
    cfg.breedingRetryLimit = 2
    inventories.storage = {[1] = left, [2] = right}
    inventories.breeder, inventories.scanner, inventories.garbage = {}, {}, {}
    local failedPrincess, failedDrone = bee("Princess", 4), bee("Drone", 4)
    failedPrincess.individual = {active = left.individual.active, inactive = left.individual.active, displayName = "left"}
    failedDrone.individual = failedPrincess.individual
    util.convertPrincess = function(name)
        assert(name == "left" and inventories.breeder[1] == failedPrincess)
        converted = converted + 1
        inventories.breeder[1], inventories.storage[1] = nil, left
        return true
    end
    util.populateBee = function(name, layout, count)
        assert(name == "left" and layout == side and count == 16)
        replenished = replenished + 1
        inventories.storage[2] = right
        return true
    end
    confirmations, generation, checks, t = 0, 1, 1, 0
    local originalSleepAction = sleepAction
    sleepAction = function()
        if inventories.scanner[1] then
            assert(inventories.scanner[1].name == "Forestry:beeDroneGE")
            inventories.scanner[1], inventories.output[6] = nil, bee("Drone", 3)
        else
            originalSleepAction()
        end
    end
    env.io = {read = function()
        confirmations = confirmations + 1
        if confirmations == 1 or confirmations == 3 then
            assert(inventories.storage[1] == left and inventories.storage[2] == right)
            return "manual"
        end
        assert(confirmations <= 4 and inventories.output[1] == left and inventories.output[2] == right)
        if confirmations == 2 then
            inventories.output = {failedPrincess, failedDrone}
        else
            inventories.output = {[3] = comb, [5] = hybrid, [6] = {name = "Forestry:beeDroneGE", size = 1}}
        end
        return "ok"
    end}
    -- On restart the robot can prepare the foundation, but cannot cover the additional condition.
    breedingData.specialConditions[2] = "Requires the Moon."
    assert(util.breed("target", breedingData, side, "robot", apiary, acclimatiser))
    assert(confirmations == 4 and converted == 1 and replenished == 1)
    assert(generation == 2 and checks == 2 and not next(inventories.scanner))
    assert(next(inventories.output) == 3 and inventories.output[3] == comb and not next(inventories.output, 3))
    util.adjustToleranceIfNeeded = originalAdjust
    util.convertPrincess, util.populateBee = originalConvert, originalPopulate

    -- A failed forced princess imprint must leave the machine output ready for a retry.
    local originalPair, originalTransferForMutation = util.findPair, transposer.transferItem
    util.findPair = function() return 1, 2 end
    cfg.forceImprintGenes = {}
    cfg.slot.scanner.Mutatron, cfg.slot.scanner.Imprinter, cfg.slot.scanner.cache = 13, 14, 15
    cfg.slot.output = {imprinted = 16}
    local mutations, imprintedBees = 0, {}
    local delayedOutput = false
    transposer.transferItem = function(from, to, amount, slot, dest)
        local item = inventories[from][slot]
        if to == "scanner" and dest == 13 then
            inventories[from][slot] = nil
            if slot == 2 then
                mutations = mutations + 1
                inventories.output[1] = bee("Queen", 1)
            end
            return 1
        end
        if from == "scanner" and to == "scanner" and dest == 14 then
            assert(not inventories.output[16], "imprinter must wait for the previous result to be removed")
            imprintedBees[#imprintedBees + 1] = item.name
            inventories.scanner[slot] = nil
            inventories.output[16] = delayedOutput and bee("Princess", 1) or {name = "gendustry:Waste", size = 1}
            return 1
        end
        local moved = originalTransferForMutation(from, to, amount, slot, dest)
        if delayedOutput and from == "output" and to == "scanner" and dest == 15
            and item and item.name == "Forestry:beePrincessGE" then
            inventories.output[16] = bee("Drone", 9)
        end
        if delayedOutput and from == "output" and to == "scanner" and dest == 14 then
            assert(amount == 2)
            inventories.scanner[14] = nil
            inventories.output[16] = bee("Drone", 1)
        end
        if to == "breeder" and item and item.name == "Forestry:beeQueenGE" then
            inventories.breeder = {[3] = bee("Princess", 1), [4] = bee("Drone", 1, delayedOutput and 2 or 1)}
        end
        return moved
    end
    sleepAction = function() error("unexpected wait during simulated machine cycle") end
    for _ = 1, 2 do
        inventories.storage = {bee("Princess", 1), bee("Drone", 1)}
        inventories.breeder, inventories.output, inventories.scanner = {}, {}, {}
        local bred, retry = util.breedByMutatron("target", {}, side, {}, nil, true)
        assert(not bred and retry == "retry" and not next(inventories.output))
    end
    assert(mutations == 2 and table.concat(imprintedBees, ",") == "Forestry:beePrincessGE,Forestry:beePrincessGE")
    delayedOutput = true
    inventories.storage = {bee("Princess", 1), bee("Drone", 1)}
    inventories.breeder, inventories.output, inventories.scanner = {}, {}, {}
    local waits = 0
    sleepAction = function()
        waits = waits + 1
        local item = assert(inventories.output[16])
        if waits == 1 then
            assert(item.individual.active.trait == 9)
            inventories.output[16] = nil
        else
            assert(waits == 2 and item.size == 1)
            item.size = 2
        end
    end
    local ensure = util.ensureGeneticEquivalence
    util.ensureGeneticEquivalence = function(princessSlot, droneSlot)
        assert(waits == 2 and inventories.output[princessSlot].name == "Forestry:beePrincessGE")
        assert(inventories.output[droneSlot].size == 2)
        return true
    end
    assert(util.breedByMutatron("target", {}, side, {}, nil, true) and waits == 2)
    util.ensureGeneticEquivalence = ensure
    util.findPair, transposer.transferItem = originalPair, originalTransferForMutation
end

local function testBatchImprint()
    local template = {individual = {active = {}}}
    local checked = {}
    local expectDeep = false
    local failStock = false
    local operations = {}
    local acclimatiser = {useAcclimatiser = true}
    local util = {
        getOrCreateSideConfig = function() return {storage = 0, scanner = 1, output = 2, garbage = 3, apiaryBreaker = 0, acclimatiserBreaker = 1} end,
        checkOutputChest = function() return true end,
        getOrCreateAcclimatiserConfig = function() return acclimatiser end,
        hasImprintedPair = function(name) return name == "template" end,
        findImprintedStockDrone = function() return nil end,
        populateBee = function(name, _, count, _, settings, stabiliseTolerance)
            assert(name == "other" and settings == acclimatiser)
            operations[#operations + 1] = count
            assert((count == 16 or count == 32) and stabiliseTolerance)
            return not failStock
        end,
        getImprintTargetGenes = function(genes) return genes end,
        listBeesInStorage = function()
            return {template = {Princess = 1, Drone = 16}, other = {Princess = 1, Drone = 10}}, template
        end,
        getItemName = function(bee) assert(bee == template); return "template", "Drone" end,
        imprintFromTemplate = function(name, _, genes, _, _, deepClean)
            assert(genes == template.individual.active and deepClean == expectDeep)
            checked[name] = (checked[name] or 0) + 1
            if name == "other" then
                assert(operations[1] == 16)
                operations[#operations + 1] = "imprint"
                return true
            end
            return false, 16
        end,
    }
    local modules = {
        ["lib.utility"] = util,
        ["lib.config"] = {slot = {scanner = {ToBeAcc = 10, TempAcc = 11, HumAcc = 12}}},
        shell = {parse = function(mode, option)
            assert(option == (expectDeep and "--deep" or nil))
            return {mode}, {deep = option == "--deep"}
        end},
        component = {
            list = function(kind) return kind == "tile_for_apiculture_0_name" and {true} or {} end,
            tile_for_apiculture_0_name = {},
            transposer = {getInventorySize = function(side) return side == 4 and 12 or 27 end},
        },
    }
    local env = setmetatable({require = function(name) return assert(modules[name]) end,
        print = function() end}, {__index = _G})
    local run = assert(load(read("BreederTron3000.lua"), "CLI", "t", env))
    run("imprint")
    assert(checked.template == 1 and checked.other == 1)
    assert(table.concat(operations, ",") == "16,imprint,32")
    for _, option in ipairs({"-deep", "--deep"}) do
        checked, operations, expectDeep = {}, {}, true
        run("imprint", option)
        assert(checked.template == 1 and checked.other == 1)
        assert(table.concat(operations, ",") == "16,imprint,32")
    end
    checked, operations, expectDeep, failStock = {}, {}, false, true
    run("imprint")
    assert(not next(checked) and #operations == 1 and operations[1] == 16)

    local bred, cleanup = false, false
    modules.shell.parse = function(mode, option) return {mode, "other"}, {noFinalImprint = option == "--noFinalImprint"} end
    modules["lib.config"].breedingRetryLimit = 0
    modules.component.transposer.getStackInSlot = function() return template end
    util.listBeesInStorage = function()
        local stock = {template = {Princess = 1, Drone = 32}}
        if bred then stock.other = {Princess = 1, Drone = 32} end
        return stock, template
    end
    util.createBreedingChain = function()
        return {other = {allele1 = {name = "template"}, allele2 = {name = "template"}}}
    end
    util.confirmBreedingPlan = function() return true end
    util.getStockFertility = function() return 2 end
    util.populateBee = function() return true end
    util.breed = function() bred = true; return true end
    util.returnRobotSupplies = function() end
    util.imprintFromTemplate = function(name, _, genes, _, _, cleanExisting)
        assert(name == "other" and genes == nil and cleanExisting)
        cleanup = true
        return false, 16
    end
    run("breed")
    assert(bred and cleanup)
    bred, cleanup = false, false
    run("breed", "-noFinalImprint")
    assert(bred and not cleanup)

    modules["lib.config"].breedingRetryLimit = 1
    template.size, template.individual.active.fertility = 8, 4
    local attempts, imprints, expanded = 0, 0, false
    local fertility
    util.breed = function()
        attempts, bred, fertility = attempts + 1, true, 1
        return true
    end
    util.getStockFertility = function(name) return name == "other" and fertility or 4 end
    util.imprintFromTemplate = function(name, _, genes, _, climate, clean, retry)
        assert(name == "other" and genes.fertility == 4 and climate == acclimatiser and clean and retry)
        imprints = imprints + 1
        if imprints == 1 then return false end
        fertility = 4
        return true
    end
    util.populateBee = function(name, _, count)
        if name == "other" then
            assert(fertility == 4 and count == 32)
            expanded = true
        end
        return true
    end
    bred = false
    run("breed")
    assert(attempts == 2 and imprints == 2 and expanded)

    modules["lib.config"].slot.scanner.Mutatron = 13
    modules["lib.config"].slot.scanner.Imprinter = 14
    modules["lib.config"].slot.scanner.cache = 15
    modules["lib.config"].slot.output = {imprinted = 16}
    modules.shell.parse = function(mode, name, ...)
        local flags = {noFinalImprint = true}
        for _, option in ipairs({...}) do
            flags[assert(option:match("^%-%-(.+)$"))] = true
        end
        return {mode, name}, flags
    end
    util.getStockFertility = function() return 4 end
    local calls = {}
    util.breed = function() calls[#calls + 1] = "natural"; bred = true; return true end
    util.breedByMutatron = function(_, _, _, _, _, force)
        calls[#calls + 1] = force and "forced" or "mutatron"
        if #calls == 1 then return false, "retry" end
        bred = true
        return true
    end
    bred = false
    run("breed", "other", "-forceImprint")
    assert(table.concat(calls, ",") == "natural")
    for _, options in ipairs({{"-mf"}, {"-mutatron", "-forceImprint"}, {"-mutatron"}, {"--mutatron"}}) do
        bred, calls = false, {}
        run("breed", "other", table.unpack(options))
        local expected = #options == 1 and options[1] ~= "-mf" and "mutatron" or "forced"
        assert(table.concat(calls, ",") == expected .. "," .. expected)
    end

    modules.shell.parse = function(mode, onlyFinal, completionist, swarm, separator, literal)
        assert(onlyFinal == "--onlyFinalImprint" and completionist == "--completionist" and swarm == "--swarm")
        assert(separator == "--" and literal == "-mutatron")
        return {mode}, {}
    end
    run("help", "-onlyFinalImprint", "-completionist", "-swarm", "--", "-mutatron")
end

local function testRobotPreparation()
    local now, selected, tool, jobRequested = 0, 1, "vajra", false
    local canRestore = true
    local deployed, canSend, consumeBrew = nil, true, true
    local cargo, operations = {}, {}
    local front, home, canReturn, action = true, true, true, "item_used"
    local block = {name = "minecraft:stone", damage = 1, label = "Stone", size = 4, hasTag = false}
    local brew = {name = "witchery:brewbottle", damage = 0, label = "Biome brew", hasTag = true, tag = "wanted"}
    local wrongBrew = {name = brew.name, damage = brew.damage, label = brew.label, hasTag = true, tag = "other"}
    local databaseSlots = {block, brew}
    local database = {address = "db", get = function(slot)
        assert(slot <= 5, "invalid database slot")
        return databaseSlots[slot]
    end}
    local function actionLog(name)
        operations[#operations + 1] = name
    end
    local me = {
        isLinked = function() return true end,
        getItemsInNetwork = function(filter)
            assert(filter.label == block.label)
            return {block}
        end,
        requestItems = function(address, entry, count)
            if type(address) == "table" then
                assert(address.name == block.name and address.damage == block.damage and address.size == 1 and not cargo[selected])
                cargo[selected] = block
                return 1
            end
            assert(address == database.address and count == 1 and not cargo[selected])
            if entry == 2 and not jobRequested then return 0 end
            cargo[selected] = database.get(entry)
            return 1
        end,
        sendItems = function(count)
            assert(count == 1 and (cargo[selected] == block or cargo[selected] == brew))
            if not canSend then return 0 end
            actionLog(cargo[selected] == block and "return block" or "return brew")
            cargo[selected] = nil
            return 1
        end,
        getCraftables = function(filter)
            assert(filter.name == brew.name and filter.damage == brew.damage)
            return {
                {getStack = function() return wrongBrew end, request = function() error("wrong brew ordered") end},
                {getStack = function() return brew end, request = function(count)
                    assert(count == 1)
                    jobRequested = true
                    return {isDone = function() return now >= 1 end, hasFailed = function() return false end,
                        isCanceled = function() return false end}
                end},
            }
        end,
    }
    local component = {database = database, upgrade_me = me, inventory_controller = {
        getStackInInternalSlot = function(slot) return cargo[slot] end,
        storeInternal = function(slot, address, entry)
            assert(slot == 1 and address == database.address and not databaseSlots[entry])
            databaseSlots[entry] = assert(cargo[slot])
            return false
        end,
        equip = function()
            if cargo[selected] == "vajra" and not canRestore then return false end
            tool, cargo[selected] = cargo[selected], tool
            return true
        end,
    }}
    component.isAvailable = function(name) return component[name] ~= nil end
    local robot = {
        inventorySize = function() return 4 end,
        count = function(slot) return cargo[slot] and 1 or 0 end,
        select = function(slot) selected = slot end,
        detect = function() return front end,
        swing = function()
            assert(tool == "vajra")
            if deployed then
                assert(not cargo[selected])
                cargo[selected], deployed = deployed, nil
            end
            front = false
            actionLog("break")
            return true
        end,
        forward = function() assert(home and not front); home = false; actionLog("forward"); return true end,
        useDown = function()
            assert(not home and tool == brew)
            if consumeBrew then tool = nil end
            selected = 4
            actionLog("throw")
            return true, action
        end,
        back = function()
            actionLog("back")
            home = canReturn
            return canReturn
        end,
        place = function()
            assert(home and cargo[selected] == block)
            actionLog("place")
            deployed, cargo[selected], front = cargo[selected], nil, true
            return true
        end,
    }
    local savedBindings
    local modules = {
        component = component, robot = robot,
        filesystem = {exists = function(path)
            return path == "/home/robotConfig.lua" or (path == "/home/robotBiomes.lua" and savedBindings ~= nil)
        end},
        computer = {uptime = function() return now end},
    }
    local settings = {useME = true,
        brews = {target = {slot = 2, label = brew.label, condition = "Requires a biome"}}}
    local env = setmetatable({
        require = function(name) return assert(modules[name]) end,
        loadfile = function(path)
            return function() return path == "/home/robotBiomes.lua" and savedBindings or settings end
        end,
        os = {sleep = function(seconds) now = now + seconds end},
        print = function() end,
    }, {__index = _G})
    local util = assert(load(read("lib/robotUtil.lua"), "robotUtil", "t", env))()
    local ok, condition, placed = util.prepare("target", "Stone")
    assert(ok and condition == "Requires a biome" and placed)
    assert(table.concat(operations, ",") == "break,forward,throw,back,place" and home and tool == "vajra")

    operations = {}
    assert(util.prepare("other", "Stone") and #operations == 0 and deployed == block)
    canSend = false
    assert(not util.returnSupplies())
    assert(table.concat(operations, ",") == "break" and not front and cargo[1] == block)
    canSend = true
    assert(util.returnSupplies() and util.returnSupplies())
    assert(table.concat(operations, ",") == "break,return block" and cargo[1] == nil)

    operations, action, consumeBrew = {}, "block_activated", false
    local playerItem = {name = "minecraft:stick", label = "Stick"}
    cargo[4] = playerItem
    assert(not util.prepare("target", "Stone"))
    assert(table.concat(operations, ",") == "forward,throw,back" and home and tool == "vajra")
    assert(util.returnSupplies() and cargo[4] == playerItem and not cargo[1] and not cargo[2])
    assert(#operations == 5)
    assert(operations[4]:match("^return ") and operations[5]:match("^return ") and operations[4] ~= operations[5])
    cargo[4] = nil

    operations, action, canReturn, consumeBrew = {}, "item_used", false, true
    assert(not util.prepare("target", "Stone"))
    assert(table.concat(operations, ",") == "forward,throw,back")
    assert(not util.prepare("target", "Stone") and #operations == 3)

    operations, front = {}, true
    component.database = nil
    home = true
    util = assert(load(read("lib/robotUtil.lua"), "robotUtil", "t", env))()
    assert(not util.prepare("target", "Stone"))
    assert(front and #operations == 0)
    cargo = {}
    assert(util.prepare("other", "Stone"))
    assert(table.concat(operations, ",") == "break,place")
    assert(util.returnSupplies())

    operations, front, cargo, deployed = {}, true, {}, nil
    local listItems = me.getItemsInNetwork
    me.getItemsInNetwork = function() return {} end
    local craftQuery = me.getCraftables
    me.getCraftables = function() error("foundation blocks must not be crafted automatically") end
    local inspected, _, stock, reason = util.inspect("other", "Stone")
    assert(inspected and stock == "missing" and reason:find("Stone", 1, true))
    local prepared, _, _, _, status = util.prepare("other", "Stone")
    assert(not prepared and status == "missing" and front and #operations == 0)
    me.getItemsInNetwork, me.getCraftables = listItems, craftQuery

    operations, front, cargo = {}, true, {}
    me.getItemsInNetwork = function()
        return {block, {name = block.name, label = block.label, damage = 2, size = 1, hasTag = false}}
    end
    assert(not util.prepare("other", "Stone"))
    assert(front and #operations == 0)

    local ic2Tin = {name = "IC2:blockMetal", damage = 1, label = "ic2.blockMetalTin", size = 1,
        hasTag = false, oreNames = {"blockTin"}}
    local gtTin = {name = "gregtech:gt.blockmetal", damage = 7, label = "锡块", size = 10,
        hasTag = false, oreNames = {"blockTin"}}
    local wrongTin = {name = "test:imitation", damage = 0, label = ic2Tin.label, size = 10,
        hasTag = false, oreNames = {"blockCopper"}}
    local requests = {}
    me.getItemsInNetwork = function(filter)
        assert(filter.hasTag == false and not filter.label)
        return {wrongTin, ic2Tin, gtTin}
    end
    local oldRequest, oldPlace, oldSend = me.requestItems, robot.place, me.sendItems
    me.requestItems = function(item)
        requests[#requests + 1] = item.name
        assert(item.size == 1 and not cargo[selected])
        if item.name == ic2Tin.name then return 0 end
        assert(item.name == gtTin.name and item.damage == gtTin.damage)
        cargo[selected] = gtTin
        return 1
    end
    robot.place = function()
        assert(cargo[selected] == gtTin)
        deployed, cargo[selected], front = gtTin, nil, true
        return true
    end
    me.sendItems = function(count)
        assert(count == 1 and cargo[selected] == gtTin)
        cargo[selected] = nil
        return 1
    end
    assert(select(3, util.inspect("Tin", ic2Tin.label)) == "ready" and #requests == 0)
    assert(util.prepare("Tin", ic2Tin.label) and deployed == gtTin)
    assert(table.concat(requests, ",") == ic2Tin.name .. "," .. gtTin.name)
    assert(util.prepare("Tin", ic2Tin.label) and #requests == 2)
    assert(util.returnSupplies() and not next(cargo) and not deployed)

    -- The first entry's label can differ from every available variant.
    local function checkOreFoundation(beeName, oreName, route)
        me.getItemsInNetwork = function(filter)
            if filter.label then return {} end
            return {{name = "example:ore_foundation", damage = 0, label = "Available variant",
                size = 1, hasTag = false, oreNames = {oreName}}}
        end
        return select(3, util.inspect(beeName, "Representative label", route))
    end
    assert(checkOreFoundation("Redstone Alloy", "blockRedstoneAlloy") == "ready")
    assert(checkOreFoundation("Gaia Spirit", "frameGtGaiaSpirit") == "ready")
    assert(checkOreFoundation("Windy", "treeLeaves") == "ready")
    assert(checkOreFoundation("Stannum", "blockTin") == "ready")
    assert(checkOreFoundation("Indium", "blockIndium", "foundationParents:Osmium\nLead") == "ready")
    assert(checkOreFoundation("Indium", "blockArcanite", "foundationParents:Silver\nOsmium") == "ready")
    assert(checkOreFoundation("Indium", "blockIndium", "foundationParents:Silver\nOsmium") == "missing")
    assert(checkOreFoundation("Diamond", "blockDiamond", "foundationParents:Certus\nCoal") == "ready")
    assert(checkOreFoundation("Diamond", "blockDiamond", "foundationParents:Other\nParents") == "missing")

    settings.foundationOreNames = {["Custom tin"] = "blockTin"}
    cargo[1] = gtTin
    assert(select(3, util.inspect("Other bee", "Custom tin")) == "ready")
    assert(util.prepare("Other bee", "Custom tin") and deployed == gtTin and #requests == 2)
    deployed = nil
    me.requestItems, robot.place, me.sendItems = oldRequest, oldPlace, oldSend

    operations, front = {}, true
    cargo[1] = block
    component.upgrade_me = nil
    settings.useME = false
    assert(util.prepare("target", "Stone"))
    assert(table.concat(operations, ",") == "break,place")
    assert(util.returnSupplies() and deployed == block)

    component.database, component.upgrade_me = database, me
    database.computeHash = function(slot) return tostring(slot) end
    brew.name = "witchery:brewbottle"
    local answers = {"y"}
    for index = 1, 14 do
        if index == 9 or index == 10 or index == 13 then
            answers[#answers + 1] = "y"
            answers[#answers + 1] = "y"
        else
            answers[#answers + 1] = ""
        end
    end
    local saved
    modules.serialization = {serialize = function(value)
        assert(value.useME and value.slots.savanna.slot == 4 and value.slots.savanna.hash == "4")
        assert(value.slots.jungleHills.slot == 3 and value.slots.undergarden.slot == 5)
        savedBindings = value
        return "{}"
    end}
    env.io = {read = function() return table.remove(answers, 1) end,
        open = function(path)
            assert(path == "/home/robotBiomes.lua")
            return {write = function(_, content) saved = content; return true end, close = function() end}
        end}
    canReturn, home, front, cargo, operations, deployed = true, true, false, {brew}, {}, nil
    util.configure()
    assert(saved and #answers == 0)
    assert(cargo[1] == brew and databaseSlots[1] == block and databaseSlots[2] == brew)
    local storeSample = upvalue(util.configure, "storeBrewSample")
    assert(not storeSample(database), "a full database must preserve all saved items")
    cargo[1] = nil
    for _, biome in ipairs({"plains", "nether"}) do
        local requirement = "Occurs within a " .. biome .. " biome."
        local ready, coverage = util.inspect("unknown", nil, requirement)
        assert(ready and coverage == requirement)
    end
    local savedSavanna = savedBindings.slots.savanna
    savedBindings.slots.savanna = nil
    local _, coverage, _, reason = util.inspect("Rural", nil, "Occurs within a plains biome.")
    assert(coverage == "" and reason:find("savanna", 1, true))
    savedBindings.slots.savanna = savedSavanna
    savedBindings.slots.thicket = {slot = 1, label = brew.label, hash = "stale"}
    local oldLabel = savedSavanna.label
    savedSavanna.label = "Old display name"
    local plains = "Occurs within a plains biome."
    local _, selectedCoverage = util.inspect("Rural", nil, plains)
    assert(selectedCoverage == plains, "an invalid Thicket slot must not hide a valid Savanna sample")
    local requestBrew = me.requestItems
    me.requestItems = function(address, entry, count)
        assert(entry == savedSavanna.slot)
        return requestBrew(address, entry, count)
    end
    ok, condition = util.prepare("Rural", nil, plains)
    assert(ok and condition == plains)
    me.requestItems = requestBrew
    savedSavanna.label = oldLabel
    savedBindings.slots.thicket = nil
    operations = {}
    assert(not util.prepare("unknown", nil, "Occurs within a River biome."))
    assert(#operations == 0)
    util.check()
    ok, condition = util.prepare("unknown", nil, "Occurs within a Plains biome.", "Requires temperature between Hot and Hellish.")
    assert(ok and condition == "Occurs within a Plains biome.\nRequires temperature between Hot and Hellish.")
    assert(table.concat(operations, ",") == "forward,throw,back")
    operations = {}
    local reused
    ok, condition, _, _, reused = util.prepare("Rural", nil, "Occurs within a plains biome.")
    assert(ok and condition == "Occurs within a plains biome." and reused == "climateReused" and #operations == 0)
    ok, condition = util.prepare("unknown", nil, "Requires Warm temperature.", "Requires Damp humidity.")
    assert(ok and condition == "Requires Warm temperature.\nRequires Damp humidity.")
    assert(table.concat(operations, ",") == "forward,throw,back")
    operations = {}
    ok, condition = util.prepare("unknown", nil, "Occurs within a Nether biome.", "Requires Hellish temperature.",
        "Requires Arid humidity.", "Required Biome Undergarden")
    assert(ok and condition == "Occurs within a Nether biome.\nRequires Hellish temperature.\nRequires Arid humidity.\nRequired Biome Undergarden")
    assert(table.concat(operations, ",") == "forward,throw,back")
    operations = {}
    assert(not util.prepare("unknown", nil, "Requires Hellish temperature.", "Requires Damp humidity."))
    assert(#operations == 0)

    local requestsBeforeBrew = me.requestItems
    local playerRequests = 0
    me.requestItems = function(address, entry, count)
        assert(address == database.address and entry == 3 and count == 1)
        playerRequests = playerRequests + 1
        return requestsBeforeBrew(address, entry, count)
    end
    local available, choices, free = util.brewOptions(4, 3)
    assert(available and choices:find("jungleHills\t", 1, true) and free == 4)
    assert(util.brew("jungleHills") and util.brew("jungleHills") and playerRequests == 2)
    assert(cargo[1] == brew and cargo[2] == brew and #operations == 0)
    assert(util.returnSupplies() and cargo[1] == brew and cargo[2] == brew)
    assert(not util.brew("unknown"))
    assert(playerRequests == 2)
    me.requestItems = requestsBeforeBrew
    cargo = {}

    -- Exercise the main computer's menu and wireless request sequence.
    local replies, requested = {}, 0
    local mainModem = {address = "computer", isWireless = function() return true end,
        open = function(port) assert(port == 3001) end}
    local function reply(command, id, ...)
        replies[1] = {"modem_message", "computer", "robot", 3001, 0, command, id, ...}
    end
    mainModem.broadcast = function(port, command, id)
        assert(port == 3000 and command == "check")
        reply(command, id, true, "inspect", true)
    end
    mainModem.send = function(address, port, command, id, first, second)
        assert(address == "robot" and port == 3000)
        if command == "brewOptions" then
            assert(first == 4 and second == 3)
            reply(command, id, util.brewOptions(first, second))
        else
            assert(command == "brew" and first == "jungleHills")
            requested = requested + 1
            local success, reason = util.brew(first)
            reply(command, id, success, "", false, reason or "")
        end
    end
    local mainModules = {
        shell = {parse = function(mode) return {mode}, {} end},
        component = {modem = mainModem, list = function() return {true} end},
        computer = {uptime = function() return now end},
        event = {pull = function() return table.unpack(table.remove(replies, 1)) end},
        ["lib.config"] = {port = 3001, robotPort = 3000},
        ["lib.beeGenes"] = assert(load(read("lib/beeGenes.lua")))(),
    }
    local menuInputs = {"4", "3", "1", "2"}
    local mainEnv = setmetatable({
        require = function(name) return mainModules[name] or {} end,
        io = {read = function() return table.remove(menuInputs, 1) end},
        print = function() end
    }, {__index = _G})
    mainModules["lib.utility"] = assert(load(read("lib/utility.lua"), "utility", "t", mainEnv))()
    assert(assert(load(read("BreederTron3000.lua"), "CLI", "t", mainEnv))("brew"))
    assert(requested == 2 and #menuInputs == 0 and cargo[1] == brew and cargo[2] == brew)
    cargo = {}

    canRestore = false
    assert(not util.prepare("unknown", nil, "Occurs within a Plains biome."))
    assert(home and cargo[1] == "vajra" and table.concat(operations, ",") == "forward,throw,back")
    front, operations = true, {}
    assert(not util.prepare("other", "Stone"))
    assert(front and #operations == 0)
end

local function testInstaller()
    local files = {["/home/lib/config.lua"] = "original config", ["/home/lib/utility.lua"] = "original utility"}
    local dirs = {["/home"] = true, ["/home/lib"] = true}
    local stage = "/home/.breedertron-install"
    local downloads, interruption, observedRecovery = true, nil, false
    local filesystem = {
        concat = function(a, b) return a .. "/" .. b end,
        exists = function(path) return dirs[path] or files[path] ~= nil end,
        isDirectory = function(path) return dirs[path] end,
        makeDirectory = function(path)
            dirs[path] = true
            if path == interruption then coroutine.yield("interrupted") end
            return true
        end,
        remove = function(path) files[path], dirs[path] = nil, nil; return true end,
        rename = function(from, to)
            assert(files[from] and not files[to], from .. " -> " .. to)
            files[to], files[from] = files[from], nil
            if to == interruption then coroutine.yield("interrupted") end
            return true
        end,
        list = function(path)
            local names = {}
            for _, tree in ipairs({files, dirs}) do
                for name in pairs(tree) do
                    local entry = name:match("^" .. path:gsub("%W", "%%%0") .. "/([^/]+)$")
                    if entry then names[#names + 1] = entry end
                end
            end
            local size, i = #names, 0
            return function()
                i = i + 1
                if i <= size then return names[i] end
            end
        end
    }
    local shell = {
        getWorkingDirectory = function() return "/home" end,
        parse = function(...)
            local args, flags = {}, {}
            for _, arg in ipairs({...}) do
                local flag = arg:match("^%-%-(.+)$")
                if flag then flags[flag] = true else args[#args + 1] = arg end
            end
            return args, flags
        end,
        execute = function(command)
            if command == "reboot" then return true end
            local path = assert(command:match("'([^']+)'$"))
            if not downloads then
                assert(files["/home/lib/config.lua"] == "original config")
                assert(files["/home/lib/utility.lua"] == "original utility")
                assert(not files["/home/lib/beeGenes.lua"])
                observedRecovery = true
                return false
            end
            files[path] = "return true"
            return true
        end
    }
    local env = setmetatable({
        require = function(name) return ({shell = shell, filesystem = filesystem})[name] end,
        print = function() end,
        loadfile = function(path)
            if path == "/bin/wget.lua" then
                return function(_, url, dest)
                    assert(url:match("/git/ref/heads/test$"))
                    files[dest] = '{"ref":"refs/heads/test","object":{"sha":"' .. string.rep("a", 40) .. '"}}'
                    return true
                end
            end
            return load(assert(files[path]))
        end,
        io = {
            stderr = {write = function() end},
            open = function(path, mode)
                if mode == "r" and not files[path] then return nil end
                return {
                    read = function() return files[path] end,
                    write = function(_, value) files[path] = value; return true end,
                    flush = function() return true end,
                    close = function() end
                }
            end
        }
    }, {__index = _G})
    local install = assert(load(read("setup.lua"), "setup", "t", env))
    local sha = string.rep("a", 40)
    local function interruptAt(path)
        interruption = path
        local co = coroutine.create(install)
        local ok, result = coroutine.resume(co, "test", sha)
        assert(ok, result)
        assert(result == "interrupted")
        interruption = nil
    end
    interruptAt("/home/lib/beeGenes.lua")
    downloads = false
    assert(install("test", sha) == 1 and observedRecovery and not dirs[stage])
    downloads = true
    interruptAt(stage .. "/committed")
    assert(install("test", sha) == nil)
    assert(files["/home/lib/config.lua.previous"] == "original config")
    assert(files["/home/.breedertron-version"] == "test " .. sha .. "\n")
    assert(files["/home/update.lua"] and files["/home/setup.lua"])
    assert(install("-robot", "-no-reboot", "-verify-head", "test", string.rep("b", 40)) == 1)
    assert(not files["/home/.breedertron-robot-version"])
    assert(install("-robot", "-no-reboot", "-verify-head", "test", sha) == sha)
    assert(files["/home/.breedertron-robot-version"] == "test " .. sha .. "\n")
    assert(not dirs[stage])
end

local function testUpdateCommand()
    local sha = string.rep("b", 40)
    local branch, notified
    local env = setmetatable({
        package = {loaded = {}},
        print = function() end,
        io = {stderr = {write = function() end}},
        loadfile = function(path)
            assert(path == "setup.lua")
            return function(requested, flag)
                assert(flag == "-no-reboot")
                branch = requested
                return sha
            end
        end,
        require = function(name)
            assert(name == "lib.utility")
            return {updateRobot = function(requested, revision)
                assert(requested == branch and revision == sha)
                notified = true
                return true
            end}
        end
    }, {__index = _G})
    local update = assert(load(read("update.lua"), "update", "t", env))
    assert(update("-test") == nil and branch == "test" and notified)
    notified = false
    assert(update() == nil and branch == "main" and notified)
    notified = false
    assert(update("-other") == 1 and not notified)

    local replied = false
    local modem = {address = "robot", isWireless = function() return true end,
        open = function(port) assert(port == 3000) end,
        send = function(address, port, command, id, ok, revision)
            assert(address == "computer" and port == 3001 and command == "update" and id == "request" and ok and revision == sha)
            replied = true
        end}
    local modules = {
        component = {robot = {}, modem = modem},
        event = {pull = function()
            return "modem_message", "robot", "computer", 3000, 0, "update", "request", "test", sha
        end},
        ["lib.robotUtil"] = {port = 3000, computerPort = 3001, returnSupplies = function() return true end,
            configure = function() return "configured" end}
    }
    env.require = function(name) return assert(modules[name]) end
    env.loadfile = function(path)
        if path == "robot.lua" then return function() assert(replied); return "restarted" end end
        assert(path == "setup.lua")
        return function(robot, noReboot, verifyHead, requested, revision)
            assert(robot == "-robot" and noReboot == "-no-reboot" and verifyHead == "-verify-head")
            assert(requested == "test" and revision == sha)
            return revision
        end
    end
    local robot = assert(load(read("robot.lua"), "robot", "t", env))
    assert(robot("-configure") == "configured")
    assert(robot() == "restarted")
end

testBreeding()
testBatchImprint()
testRobotPreparation()
testInstaller()
testUpdateCommand()
print("BreederTron3000 regression checks passed")
