local component = require("component")
local computer = require("computer")
local config = require("lib.config")
local genes = require("lib.beeGenes")
local filesystem = require("filesystem")
local event = require("event")
local os = require("os")
local serialization = require("serialization")
local utility = {
    areGenesEqual = genes.areGenesEqual,
    isGeneticallyEquivalent = genes.isGeneticallyEquivalent,
    hasTargetGenes = genes.hasTargetGenes,
    getBeePureness = genes.getBeePureness,
}
function utility.getGeneticScore(bee, targetGenes, speciesTarget, weightTable)
    return genes.getGeneticScore(bee, targetGenes, speciesTarget, weightTable, config.activeBonus)
end

local transposer = component.transposer
local modem = nil
local inventoryPollInterval = 0.1
local recoveryPollInterval = 1
local beeTypes = {
    ["Forestry:beeQueenGE"] = "Queen",
    ["Forestry:beePrincessGE"] = "Princess",
    ["Forestry:beeDroneGE"] = "Drone",
}
local breederOutputBlocked = "杂物箱无法接收蜂箱产物，请腾出空间，或手动取出蜂箱输出槽里的杂物。"
local scanTimeoutMessage = "扫描仪扫描超时，请检查蜂蜜是否充足，同时检查供电和物品输送。程序将等待本轮扫描结果。"

local function waitForScannedBee(sideConfig, slot)
    local deadline = computer.uptime() + config.offspringScanTimeout
    local warned = false
    while true do
        local bee = transposer.getStackInSlot(sideConfig.output, slot)
        if bee and bee.individual and bee.individual.active and bee.individual.inactive then
            return bee
        end
        if not warned and computer.uptime() >= deadline then
            print(scanTimeoutMessage)
            print("请将本轮已扫描的蜜蜂放回输出箱；若回箱后基因仍不可读，请重新扫描。")
            warned = true
        end
        os.sleep(warned and recoveryPollInterval or inventoryPollInterval)
    end
end

local function waitForMachineOutput(sideConfig, slot, machine, expectedName, count)
    local deadline = computer.uptime() + config.offspringScanTimeout
    local warned = false
    while true do
        local item = transposer.getStackInSlot(sideConfig.output, slot)
        if item and (not expectedName or (item.name == expectedName and item.size >= count)
            or (count == 1 and item.name == "gendustry:Waste")) then
            return item
        end
        if not warned and computer.uptime() >= deadline then
            print(string.format("%s长时间没有返回产物，请检查耗材、供电和输送。程序将继续等待输出箱第 %d 槽。", machine, slot))
            warned = true
        end
        os.sleep(recoveryPollInterval)
    end
end

local function waitForImprinterSlot(sideConfig)
    local slot = config.slot.output.imprinted
    local warned = false
    while transposer.getStackInSlot(sideConfig.output, slot) do
        if not warned then
            print("工业压印机输出槽仍有上一批产物，请取出输出箱第 " .. slot .. " 槽的物品。")
            warned = true
        end
        os.sleep(recoveryPollInterval)
    end
end

function utility.checkOutputChest(sideConfig)
    local output = sideConfig.output
    for slot = 1, transposer.getInventorySize(output) do
        local item = transposer.getStackInSlot(output, slot)
        local name = item and item.name
        if name and beeTypes[name] then
            print(string.format("输出箱第 %d 槽仍有蜜蜂，请先取回上一轮的蜜蜂，再重新运行。", slot))
            return false
        end
    end
    return true
end
local indexedStorageSide, storageIndex
local getBestReserve, getBestBreedReserve, dumpOutput, safeTransfer, cycleIsDone, IsBeeCycleStarted, indexInTable
local adjustStagedPrincess

local function getInventorySnapshot(side, size, readSlotsDirectly)
    local slots = {}
    -- getAll uses zero-based keys, including empty entries, on GTNH OpenComputers.
    if not readSlotsDirectly and size <= 108 and transposer.getAllStacks then
        local snapshot = transposer.getAllStacks(side)
        if snapshot and snapshot.getAll then
            for index, item in pairs(snapshot.getAll()) do
                if item.name then
                    slots[index + 1] = item
                end
            end
            return slots
        end
    end
    for slot = 1, size do
        slots[slot] = transposer.getStackInSlot(side, slot)
    end
    return slots
end

local function indexStorage(size, slots)
    local index = {size = size, slots = slots, species = {}}
    for slot = 1, size do
        local bee = slots[slot]
        local name, kind = utility.getItemName(bee)
        if name and kind then
            local group = index.species[name] or {}
            local matches = group[kind] or {}
            matches[#matches + 1] = slot
            group[kind] = matches
            index.species[name] = group
        end
    end
    return index
end

local function readStorage(side, size)
    local slots = getInventorySnapshot(side, size)
    for slot, bee in pairs(slots) do
        local individual = bee.individual
        if (bee.name == "Forestry:beePrincessGE" or bee.name == "Forestry:beeDroneGE")
            and (not individual or (individual.isAnalyzed and not (individual.active and individual.inactive))) then
            slots[slot] = transposer.getStackInSlot(side, slot)
        end
    end
    return slots
end

local function getStorageIndex(sideConfig)
    local side = sideConfig.storage
    if side == indexedStorageSide and storageIndex then
        return storageIndex
    end
    local size = transposer.getInventorySize(side)
    local index = indexStorage(size, readStorage(side, size))
    if side == indexedStorageSide then
        storageIndex = index
    end
    return index
end

local function getBeeSlots(index, beeName, kind)
    local group = index.species[beeName]
    return group and group[kind] or {}
end

local function transferItem(sideIn, sideOut, amount, slot, slotOut)
    local moved
    if slotOut then
        moved = transposer.transferItem(sideIn, sideOut, amount, slot, slotOut)
    else
        moved = transposer.transferItem(sideIn, sideOut, amount, slot)
    end
    if moved > 0 and (sideIn == indexedStorageSide or sideOut == indexedStorageSide) then
        storageIndex = nil
    end
    return moved
end

if next(component.list("modem")) ~= nil then
    modem = component.modem
end

function utility.createBreedingChain(beeName, breeder, sideConfig, existingBees)
    local startingParents = utility.processBee(beeName, breeder, "目标蜂种")
    if(startingParents == nil) then
        print("找不到该蜂种的亲本！")
        return {}
    end
    if(existingBees[beeName]) then
        print("仓库中已有 " .. beeName .. " 蜂！")
        return {}
    end
    local breedingChain = {[beeName] = startingParents}
    local queue = {[beeName] = startingParents}
    local current = {}

    while next(queue) ~= nil do
        for child,parentPair in pairs(queue) do
            local leftName = parentPair.allele1.name
            local rightName = parentPair.allele2.name
            print("正在处理杂交的迭代种群 " .. child .. "，其父代种群为: " .. leftName .. " 和 " .. rightName)

            local leftParents = utility.processBee(leftName, breeder, child)
            local rightParents = utility.processBee(rightName, breeder, child)

            if leftParents ~= nil then
                print(leftName .. ": " .. leftParents.allele1.name .. " + " .. leftParents.allele2.name)
                current[leftName] = leftParents
            end
            if rightParents ~= nil then
                print(rightName .. ": " .. rightParents.allele1.name .. " + " .. rightParents.allele2.name)
                current[rightName] = rightParents
            end
        end
        queue = {}
        for child,parents in pairs(current) do
            --Skip the bee if it's already present in the breeding chain, the queue or in storage
            if breedingChain[child] == nil and queue[child] == nil and existingBees[child] == nil then
                queue[child] = parents
            end
            if breedingChain[child] == nil and existingBees[child] == nil then
                breedingChain[child] = parents
            end
        end
        current = {}
    end
    return table.unpack({breedingChain,existingBees})
end

function utility.processBee(beeName, breeder, child)
    local parentPairs = breeder.getBeeParents(beeName)
    if #parentPairs == 0 then
        return nil
    elseif #parentPairs == 1 then
        return table.unpack(parentPairs)
    else
        local preference = config.preference[beeName]
        if preference then
            for _, pair in ipairs(parentPairs) do
                local first, second = pair.allele1.name, pair.allele2.name
                if (first == preference[1] and second == preference[2])
                    or (first == preference[2] and second == preference[1]) then
                    return pair
                end
            end
        end
        return utility.resolveConflict(beeName, parentPairs, child)
    end
end

function utility.resolveConflict(beeName, parentPairs, child)
    local choice = nil

    print("发现蜜蜂重名，请检查NEI确定是蜜蜂种 " .. beeName .. "是以下哪个路线培育上来的  (关于后续" .. child .. " 子代的突变):")
    for i,pair in pairs(parentPairs) do
        print(i .. ": " .. pair.allele1.name .. " + " .. pair.allele2.name)
    end

    while(choice == nil or choice < 1 or choice > #parentPairs) do
        print("请选择正确的突变路线方案")
        local input = assert(io.read(), "输入已结束，停止选择突变路线。")
        choice = tonumber(input)
        if choice and choice % 1 ~= 0 then
            choice = nil
        end
    end

    print("已选择：" .. parentPairs[choice].allele1.name .. " + " .. parentPairs[choice].allele2.name)
    return parentPairs[choice]
end

function utility.listBeesInStorage(sideConfig, useIndex, readOnly, refresh)
    local stock
    if useIndex then
        if refresh or indexedStorageSide ~= sideConfig.storage then
            storageIndex = nil
        end
        indexedStorageSide = sideConfig.storage
        stock = getStorageIndex(sideConfig)
    end
    local size = stock and stock.size or transposer.getInventorySize(sideConfig.storage)
    local bees = {}
    local slots = stock and stock.slots
    local scanned = false

    for i=1,size do
        local bee
        if useIndex then
            bee = slots[i]
        else
            bee = transposer.getStackInSlot(sideConfig.storage, i)
        end
        if bee then
            if not readOnly and bee.individual ~= nil and bee.individual.active == nil then
                scanned = true
                print(string.format("在第%d个栏位的蜜蜂还没有扫描，正在送去扫描", i))
                safeTransfer(sideConfig.storage, sideConfig.scanner, 64, i, "storage", "scanner")
                bee = waitForScannedBee(sideConfig, 1)
                print("送回存储箱")
                safeTransfer(sideConfig.output, sideConfig.storage, 64, 1, "output", "storage")
            end
            if not useIndex then
                local species, kind = utility.getItemName(bee)
                if species and kind then
                    local counts = bees[species] or {}
                    counts[kind] = (counts[kind] or 0) + bee.size
                    bees[species] = counts
                end
            end
        end
    end
    if useIndex then
        if scanned then
            storageIndex = nil
            stock = getStorageIndex(sideConfig)
        end
        for name, group in pairs(stock.species) do
            bees[name] = {}
            for kind, matches in pairs(group) do
                local count = 0
                for _, slot in ipairs(matches) do
                    count = count + stock.slots[slot].size
                end
                bees[name][kind] = count
            end
        end
        return bees, stock.slots[stock.size]
    end
    return bees
end

--Converts a princess to the given bee type
--Assumes bee is scanned (Only scanned bees expose genes)
local waitForBeeCycle
local maxTolerance = "BOTH_5"

local function getConversionDroneSpecies(bee, beeName, targetSpecies)
    local _, kind = utility.getItemName(bee)
    if kind == "Drone" then
        local active = bee.individual.active
        local species = active and active.species
        local uid = targetSpecies and targetSpecies.uid or (species and species.uid)
        if species and utility.getBeePureness(beeName, bee, uid) == 2 then
            return species
        end
    end
end

local function findConversionDrones(storage, size, beeName, targetSpecies, targetGenes)
    local selectTarget = not targetGenes
    local candidates, total = {}, 0
    for slot = 1, size - 1 do
        local bee = storage[slot]
        local species = getConversionDroneSpecies(bee, beeName, targetSpecies)
        if species and selectTarget and (not targetGenes
            or (bee.individual.active.fertility or 0) > (targetGenes.fertility or 0))
            and utility.areGenesEqual(bee.individual) then
            targetSpecies, targetGenes = species, bee.individual.active
            candidates, total = {}, 0
        end
        if species and targetGenes and utility.isGeneticallyEquivalent(bee, bee, targetGenes, false) then
            candidates[#candidates + 1] = slot
            targetSpecies = targetSpecies or species
            total = total + bee.size
        end
    end
    return candidates, total, targetSpecies, targetGenes
end

function utility.convertPrincess(beeName, sideConfig, droneReq, breeder, acclimatiserConfig, forImprint)
    print("正在将公主蜂转换为 " .. beeName)
    local princess = transposer.getStackInSlot(sideConfig.breeder, 1)
    local storageSize = transposer.getInventorySize(sideConfig.storage)
    local storage = readStorage(sideConfig.storage, storageSize)
    local princessSlot
    if not princess then
        for slot = 1, storageSize do
            local bee = storage[slot]
            local species, kind = utility.getItemName(bee)
            if kind == "Princess" and species ~= beeName then
                princess, princessSlot = bee, slot
                break
            end
        end
    end
    if not princess then
        print("找不到公主蜂，停止转换。")
        return false
    end

    droneReq = droneReq or config.convertDroneReq
    local candidates, total, targetSpecies, targetGenes = findConversionDrones(storage, storageSize, beeName)
    storage = nil
    local candidateIndex = 1
    local function nextDroneSlot()
        while candidates[candidateIndex] do
            local slot = candidates[candidateIndex]
            local bee = transposer.getStackInSlot(sideConfig.storage, slot)
            if getConversionDroneSpecies(bee, beeName, targetSpecies)
                and utility.isGeneticallyEquivalent(bee, bee, targetGenes, false) then
                return slot
            end
            candidateIndex = candidateIndex + 1
        end
    end
    local function refreshDroneSlot()
        local size = transposer.getInventorySize(sideConfig.storage)
        candidates = findConversionDrones(readStorage(sideConfig.storage, size), size, beeName, targetSpecies, targetGenes)
        candidateIndex = 1
        return nextDroneSlot()
    end
    local droneSlot = nextDroneSlot()
    if not droneSlot or total < droneReq then
        print(string.format("找不到雄蜂，或雄蜂数量不足（需要 %d 只）。停止转换。", droneReq))
        return false
    end

    -- Climate rescue may change tolerance while the princess is being converted.
    local conversionGenes
    if not forImprint then
        conversionGenes = {}
        for gene, allele in pairs(targetGenes) do
            if (gene ~= "temperatureTolerance" and gene ~= "humidityTolerance") or allele == maxTolerance then
                conversionGenes[gene] = allele
            end
        end
    end

    local princessName = utility.getItemName(princess)
    print("正在将 " .. princessName .. " 公主蜂转换为 " .. beeName)
    safeTransfer(sideConfig.storage, sideConfig.breeder, 1, droneSlot, "storage", "breeder", 2)
    if not transposer.getStackInSlot(sideConfig.breeder, 2) and not IsBeeCycleStarted(sideConfig) and not cycleIsDone(sideConfig) then
        print("雄蜂未进入蜂箱，停止转换。")
        return false
    end
    if princessSlot then
        safeTransfer(sideConfig.storage, sideConfig.breeder, 1, princessSlot, "storage", "breeder", 1)
    end

    while true do
        waitForBeeCycle(sideConfig, breeder, acclimatiserConfig)
        local converted, slot = utility.checkPrincess(sideConfig, beeName, targetSpecies.uid, conversionGenes)
        if slot then
            for i = 3, 9 do
                local item = transposer.getStackInSlot(sideConfig.breeder, i)
                if item then
                    safeTransfer(sideConfig.breeder, sideConfig.garbage, item.size, i, "breeder", "garbage")
                end
            end
            if converted then
                safeTransfer(sideConfig.output, sideConfig.storage, 1, slot, "output", "storage")
                print("完成公主蜂的目标种群转换工作")
                print(beeName .. " 公主蜂已移至存储箱。")
                return true
            end
            print("公主蜂尚未达到目标基因，继续转换。")
            droneSlot = nextDroneSlot() or refreshDroneSlot()
            if not droneSlot then
                print("转换用雄蜂已用完。请补充与本轮目标雄蜂基因完全一致的已扫描纯合雄蜂。公主蜂保留在输出箱。")
                repeat
                    os.sleep(5)
                    droneSlot = refreshDroneSlot()
                until droneSlot
            end
            safeTransfer(sideConfig.output, sideConfig.breeder, 1, slot, "output", "breeder", 1)
            while true do
                safeTransfer(sideConfig.storage, sideConfig.breeder, 1, droneSlot, "storage", "breeder", 2)
                if transposer.getStackInSlot(sideConfig.breeder, 2) or IsBeeCycleStarted(sideConfig) or cycleIsDone(sideConfig) then
                    break
                end
                print("雄蜂未进入蜂箱，请将转换用的雄蜂放回存储箱。")
                repeat
                    os.sleep(5)
                    droneSlot = nextDroneSlot() or refreshDroneSlot()
                until droneSlot
            end
        end
    end
end

waitForBeeCycle = function(sideConfig, breeder, acclimatiserConfig, verifiedMaxTolerance, excludedDroneSpecies, archiveStorage, imprintBlockedQueen)
    local checkTolerance = not verifiedMaxTolerance and breeder and acclimatiserConfig and acclimatiserConfig.useAcclimatiser
    local adjusted
    local warned = false
    while true do
        local done, hadProducts, blocked = cycleIsDone(sideConfig, true)
        if done then
            return adjusted
        end
        if blocked and not warned then
            print(breederOutputBlocked)
        end
        warned = blocked
        if checkTolerance and not hadProducts and IsBeeCycleStarted(sideConfig) then
            local reason
            adjusted, reason = utility.adjustToleranceIfNeeded(
                breeder, sideConfig, acclimatiserConfig, excludedDroneSpecies, archiveStorage, imprintBlockedQueen)
            if reason then return adjusted, reason end
            checkTolerance = false
        else
            os.sleep(blocked and recoveryPollInterval or inventoryPollInterval)
        end
    end
end

local function countMaxToleranceAlleles(bee, gene)
    local individual = bee and bee.individual
    if not individual then
        return 0
    end
    return (individual.active and individual.active[gene] == maxTolerance and 1 or 0)
        + (individual.inactive and individual.inactive[gene] == maxTolerance and 1 or 0)
end

local function getMissingTolerance(princess, drone)
    local temperature = countMaxToleranceAlleles(princess, "temperatureTolerance")
        + countMaxToleranceAlleles(drone, "temperatureTolerance") < 2
    local humidity = countMaxToleranceAlleles(princess, "humidityTolerance")
        + countMaxToleranceAlleles(drone, "humidityTolerance") < 2
    if temperature or humidity then
        return {temperatureTolerance = temperature, humidityTolerance = humidity}
    end
end

local function placeBreedingPrincess(sideConfig, sourceSide, slot, sourceName, missingTolerance)
    if missingTolerance then
        -- Stage the princess until the rest of the brood has cleared the machine's output chest.
        safeTransfer(sourceSide, sideConfig.scanner, 1, slot, sourceName, "ToBeAcc", config.slot.scanner.ToBeAcc)
    else
        safeTransfer(sourceSide, sideConfig.breeder, 1, slot, sourceName, "breeder", 1)
    end
end

local function getToleranceCoverage(princess, drone)
    local missing = getMissingTolerance(princess, drone)
    return missing and (2 - (missing.temperatureTolerance and 1 or 0) - (missing.humidityTolerance and 1 or 0)) or 2
end

local function parseTolerance(tolerance)
    local direction, magnitude = tolerance:match("^(%u+)_(%d+)$")
    local value = tonumber(magnitude) or 0
    return (direction == "UP" or direction == "BOTH") and value or 0,
        (direction == "DOWN" or direction == "BOTH") and value or 0
end

local function getToleranceScore(bee)
    local score = 0
    for _, genes in ipairs({bee.individual.active, bee.individual.inactive}) do
        local tempUp, tempDown = parseTolerance(genes.temperatureTolerance)
        local humidUp, humidDown = parseTolerance(genes.humidityTolerance)
        score = score + tempUp + tempDown + humidUp + humidDown
    end
    return score
end

local function countMaxTolerance(bee)
    return countMaxToleranceAlleles(bee, "temperatureTolerance") + countMaxToleranceAlleles(bee, "humidityTolerance")
end

local function archiveView(sideConfig, stock)
    stock = stock or (sideConfig.storage == indexedStorageSide and storageIndex)
    if not stock then
        local size = transposer.getInventorySize(sideConfig.storage)
        return {size = size, slots = getInventorySnapshot(sideConfig.storage, size)}
    end
    -- A batch updates its own view. Transfers invalidate the storage index.
    local slots = {}
    for slot, item in pairs(stock.slots) do
        slots[slot] = item
    end
    return {size = stock.size, slots = slots}
end

local function mightStack(item, bee)
    if item.name ~= bee.name or item.damage ~= bee.damage or (item.maxSize and item.size >= item.maxSize) then
        return false
    end
    local first, second = item.individual, bee.individual
    if first and first.active and first.inactive and second and second.active and second.inactive then
        return utility.areGenesEqual({active = first.active, inactive = second.active})
            and utility.areGenesEqual({active = first.inactive, inactive = second.inactive})
    end
    return true
end

local function storeRecoveredBee(sideConfig, outputSlot, count, storage)
    storage = storage or archiveView(sideConfig)
    local warned = false
    while count > 0 do
        local bee = transposer.getStackInSlot(sideConfig.output, outputSlot)
        if not bee then
            return
        end
        for _, tryEmpty in ipairs({false, true}) do
            for slot = 1, storage.size - 1 do
                local item = storage.slots[slot]
                if (tryEmpty and not item) or (not tryEmpty and item and mightStack(item, bee)) then
                    local moved = transferItem(sideConfig.output, sideConfig.storage, count, outputSlot, slot)
                    if moved > 0 then
                        storage.slots[slot] = transposer.getStackInSlot(sideConfig.storage, slot)
                        count = count - moved
                        if count == 0 then
                            return
                        end
                    end
                end
            end
        end
        if transposer.getStackInSlot(sideConfig.output, outputSlot) == nil then
            return
        end
        if not warned then
            print("存储箱没有足够空间收回留种蜜蜂，请腾出空位。")
            warned = true
        end
        os.sleep(recoveryPollInterval)
        storageIndex = nil
        local refreshed = archiveView(sideConfig)
        storage.size, storage.slots = refreshed.size, refreshed.slots
    end
end

local function isExcludedDrone(bee, species)
    if not species or not bee or beeTypes[bee.name] ~= "Drone" then
        return false
    end
    local individual = bee.individual
    local active = individual and individual.active and individual.active.species
    return active and (species.uid and active.uid == species.uid
        or not species.uid and active.name == species.name)
end

local function storeStableOffspring(sideConfig, offspring, reserveDroneSlot, storage, excludedDroneSpecies)
    for slot in pairs(offspring) do
        local bee = transposer.getStackInSlot(sideConfig.output, slot)
        local _, beeType = utility.getItemName(bee)
        if beeType == "Princess" or (beeType == "Drone" and
            (not isExcludedDrone(bee, excludedDroneSpecies) and (slot == reserveDroneSlot or utility.areGenesEqual(bee.individual)))) then
            storage = storage or archiveView(sideConfig)
            storeRecoveredBee(sideConfig, slot, bee.size, storage)
        elseif beeType == "Drone" then
            safeTransfer(sideConfig.output, sideConfig.garbage, bee.size, slot, "output", "garbage")
        end
    end
    return storage
end

local function readScanResults(output, outputSize, readSlotsDirectly)
    local offspring = {}
    local scanned = {Princess = 0, Drone = 0}
    local returned = {Princess = 0, Drone = 0}
    for slot, bee in pairs(getInventorySnapshot(output, outputSize, readSlotsDirectly)) do
        local beeType = bee.name == "Forestry:beePrincessGE" and "Princess"
            or bee.name == "Forestry:beeDroneGE" and "Drone"
        if beeType then
            returned[beeType] = returned[beeType] + bee.size
            if bee.individual and bee.individual.active and bee.individual.inactive then
                offspring[slot] = bee
                scanned[beeType] = scanned[beeType] + bee.size
            end
        end
    end
    return offspring, scanned, returned
end

local function getScannedOffspring(sideConfig, fromManualOutput)
    local outputSize = transposer.getInventorySize(sideConfig.output)
    local scannerSlots = math.min(5, transposer.getInventorySize(sideConfig.scanner))
    local expected = {Princess = 0, Drone = 0}
    local pending = {}
    local products = {}
    local source = fromManualOutput and sideConfig.output or sideConfig.breeder
    local firstSlot, lastSlot = 3, 9
    if fromManualOutput then
        firstSlot, lastSlot = 1, outputSize
    end
    for slot = firstSlot, lastSlot do
        local item = transposer.getStackInSlot(source, slot)
        if item then
            local beeType = beeTypes[item.name]
            if beeType == "Princess" or beeType == "Drone" then
                expected[beeType] = expected[beeType] + item.size
                if not (item.individual and item.individual.active and item.individual.inactive) then
                    pending[slot] = item.size
                elseif not fromManualOutput then
                    repeat
                        safeTransfer(sideConfig.breeder, sideConfig.output, item.size, slot, "breeder", "output")
                        item = transposer.getStackInSlot(sideConfig.breeder, slot)
                    until item == nil
                end
            elseif not fromManualOutput and not beeType then
                products[slot] = item.size
            end
        end
    end
    if expected.Princess + expected.Drone == 0 then
        return {}
    end

    -- Let the scanner start before clearing products from the breeder.
    for slot, count in pairs(products) do
        transferItem(sideConfig.breeder, sideConfig.garbage, count, slot)
    end

    local lastSubmission = computer.uptime()
    local submissionWarned = false
    while next(pending) do
        for slot, count in pairs(pending) do
            for scannerSlot = 1, scannerSlots do
                local moved = transposer.transferItem(source, sideConfig.scanner, count, slot, scannerSlot)
                if moved > 0 then
                    lastSubmission = computer.uptime()
                    submissionWarned = false
                    count = count - moved
                end
                if count == 0 then
                    break
                end
            end
            pending[slot] = count > 0 and count or nil
        end
        if next(pending) then
            if not submissionWarned and computer.uptime() - lastSubmission >= config.offspringScanTimeout then
                print(scanTimeoutMessage)
                print("扫描输入槽尚未接收完本轮蜜蜂，请腾出输入空间。")
                submissionWarned = true
            end
            os.sleep(submissionWarned and recoveryPollInterval or inventoryPollInterval)
        end
    end

    local lastProgress = computer.uptime()
    local nextReport = lastProgress + 5
    local nextFullRead = lastProgress
    local nextFullDirectRead = nextReport
    local lastCount = 0
    local warned = false
    local regularSlots = math.min(outputSize, 5)
    while true do
        local offspring, scanned, returned = readScanResults(sideConfig.output, regularSlots, true)
        if scanned.Princess >= expected.Princess and scanned.Drone >= expected.Drone then
            return offspring
        end
        local now = computer.uptime()
        if regularSlots < outputSize and now >= nextFullRead then
            local direct = now >= nextFullDirectRead
            local allOffspring, allScanned, allReturned = readScanResults(sideConfig.output, outputSize, direct)
            if allScanned.Princess >= expected.Princess and allScanned.Drone >= expected.Drone then
                return allOffspring
            end
            if allScanned.Princess + allScanned.Drone >= scanned.Princess + scanned.Drone then
                scanned, returned = allScanned, allReturned
            end
            if direct then
                nextFullDirectRead = computer.uptime() + 5
            end
            nextFullRead = computer.uptime() + 0.5
        end
        local count = math.min(scanned.Princess, expected.Princess) + math.min(scanned.Drone, expected.Drone)
        if count > lastCount then
            lastCount = count
            lastProgress = now
        end
        if not warned and now - lastProgress >= config.offspringScanTimeout then
            print(scanTimeoutMessage)
            print("请将本轮已扫描的蜜蜂放回输出箱；若回箱后基因仍不可读，请重新扫描。")
            warned = true
        end
        if now >= nextReport then
            local status = string.format("扫描结果：公主蜂 %d/%d，雄蜂 %d/%d，已回箱但基因不可读 %d 只。",
                scanned.Princess, expected.Princess, scanned.Drone, expected.Drone,
                returned.Princess + returned.Drone - scanned.Princess - scanned.Drone)
            print(status)
            nextReport = now + (warned and 30 or 5)
        end
        os.sleep(warned and recoveryPollInterval or inventoryPollInterval)
    end
end

local function isMatchingPair(princess, drone, beeName)
    return utility.getBeePureness(beeName, princess) == 2
        and utility.isGeneticallyEquivalent(princess, drone, princess.individual.active, false)
end

local function readStockBee(sideConfig, slot, beeName, kind)
    if not slot then
        return
    end
    local bee = transposer.getStackInSlot(sideConfig.storage, slot)
    local species, beeType = utility.getItemName(bee)
    if species == beeName and beeType == kind and bee.individual.active and bee.individual.inactive then
        return bee
    end
    storageIndex = nil
end

local function countStockDrones(sideConfig, princess, beeName, limit, snapshot)
    local stock = snapshot or getStorageIndex(sideConfig)
    local total = 0
    for _, slot in ipairs(getBeeSlots(stock, beeName, "Drone")) do
        local bee
        if slot ~= stock.size then
            bee = snapshot and stock.slots[slot] or readStockBee(sideConfig, slot, beeName, "Drone")
        end
        if bee and bee.individual.active and bee.individual.inactive and isMatchingPair(princess, bee, beeName) then
            total = total + bee.size
            if limit and total >= limit then
                break
            end
        end
    end
    return total
end

local function getDroneToleranceRank(princess, drone, beeName)
    -- Lower-priority scores fit within one unit of the next priority.
    local alleleScore = countMaxTolerance(drone) * 41 + getToleranceScore(drone)
    return (utility.getBeePureness(beeName, drone) * 3 + getToleranceCoverage(princess, drone)) * 205 + alleleScore
end

local function findStockDrone(sideConfig, princess, beeName, preferMaxTolerance, stock)
    local bestSlot, bestScore = nil, -1
    local useSnapshot = stock ~= nil
    stock = stock or getStorageIndex(sideConfig)
    for _, slot in ipairs(getBeeSlots(stock, beeName, "Drone")) do
        local bee = slot ~= stock.size and stock.slots[slot]
        if bee and (not useSnapshot or not (bee.individual.active and bee.individual.inactive)) then
            bee = readStockBee(sideConfig, slot, beeName, "Drone")
        end
        if bee then
            local score = (preferMaxTolerance and getDroneToleranceRank(princess, bee, beeName) or 0) * 2
                + (isMatchingPair(princess, bee, beeName) and 1 or 0)
            if score > bestScore then
                bestSlot, bestScore = slot, score
            end
        end
    end
    local best = readStockBee(sideConfig, bestSlot, beeName, "Drone")
    if best then
        return bestSlot, best
    end
end

local function chooseToleranceDrone(sideConfig, princess, drone, outputSlot, beeName, stabiliseTolerance, stockIndex)
    if stabiliseTolerance and getMissingTolerance(princess, drone) then
        local stockSlot, stock = findStockDrone(sideConfig, princess, beeName, true, stockIndex)
        if stock and utility.getBeePureness(beeName, stock) == 2
            and getToleranceCoverage(princess, stock) > getToleranceCoverage(princess, drone) then
            return sideConfig.storage, stockSlot, "storage", stock
        end
    end
    return sideConfig.output, outputSlot, "output", drone
end

local function getStableBrood(sideConfig, parent, beeName)
    local princessSlot, droneSlot
    local droneCount = 0
    for slot = 3, 9 do
        local bee = transposer.getStackInSlot(sideConfig.breeder, slot)
        if bee then
            local beeType = beeTypes[bee.name]
            if beeType == "Princess" or beeType == "Drone" then
                local individual = bee.individual
                if not individual or individual.displayName ~= beeName
                    or (individual.active and individual.inactive and not isMatchingPair(parent, bee, beeName)) then
                    return
                end
                if beeType == "Princess" then
                    if princessSlot then
                        return
                    end
                    princessSlot = slot
                else
                    droneSlot = droneSlot or slot
                    droneCount = droneCount + bee.size
                end
            elseif not beeType then
                safeTransfer(sideConfig.breeder, sideConfig.garbage, bee.size, slot, "breeder", "garbage")
            end
        end
    end
    return princessSlot, droneSlot, droneCount
end

local function putPopulationParent(sideConfig, sourceSide, sourceSlot, inputSlot, kind, label)
    local breederSide = sideConfig.breeder
    local moved = transferItem(sourceSide, breederSide, 1, sourceSlot, inputSlot)
    local warned = false
    while true do
        if moved == 1 and inputSlot == 1 then
            return not warned
        end
        local input = transposer.getStackInSlot(breederSide, inputSlot)
        if input and (beeTypes[input.name] == kind or (inputSlot == 1 and beeTypes[input.name] == "Queen")) then
            return moved == 1 and not warned
        end
        local source = transposer.getStackInSlot(sourceSide, sourceSlot)
        if not warned then
            local sourceName = sourceSide == breederSide and "蜂箱输出槽"
                or (sourceSide == sideConfig.storage and "存储箱" or "输出箱")
            local reason = moved == 1 and "转运返回成功，目标槽未发现雄蜂"
                or (not source and "源槽为空" or (beeTypes[source.name] ~= kind and "源槽物品类型不符" or "转运器返回 0"))
            print(string.format("补蜂用的%s未进入蜂箱第 %d 槽（%s第 %d 槽，%s）。请恢复来源，或手动将本轮%s放入蜂箱对应槽位。",
                label, inputSlot, sourceName, sourceSlot, reason, label))
            warned = true
            os.sleep(recoveryPollInterval)
        elseif moved == 0 and not input and source and beeTypes[source.name] == kind then
            moved = transferItem(sourceSide, breederSide, 1, sourceSlot, inputSlot)
            if moved == 0 then
                os.sleep(recoveryPollInterval)
            end
        else
            os.sleep(recoveryPollInterval)
        end
    end
end

local function loadPopulationPair(sideConfig, droneSide, droneSlot, princessSide, princessSlot, missingTolerance)
    local droneLoaded = putPopulationParent(sideConfig, droneSide, droneSlot, 2, "Drone", "雄蜂")
    if missingTolerance then
        local princessSource = princessSide == sideConfig.storage and "storage" or "output"
        placeBreedingPrincess(sideConfig, princessSide, princessSlot, princessSource, missingTolerance)
        return false
    end
    local princessLoaded = putPopulationParent(sideConfig, princessSide, princessSlot, 1, "Princess", "公主蜂")
    return droneLoaded and princessLoaded
end

function utility.populateBee(beeName, sideConfig, targetCount, breeder, acclimatiserConfig, stabiliseTolerance)
    local stock = getStorageIndex(sideConfig)
    local useAcclimatiser = stabiliseTolerance and breeder and acclimatiserConfig and acclimatiserConfig.useAcclimatiser
    local princessSlot
    -- The shared index stays valid until a transfer changes storage.
    for _, slot in ipairs(getBeeSlots(stock, beeName, "Princess")) do
        local candidate = stock.slots[slot]
        if candidate.individual.active and candidate.individual.inactive then
            princessSlot = slot
            if (not useAcclimatiser or countMaxTolerance(candidate) == 4)
                and countStockDrones(sideConfig, candidate, beeName, targetCount, stock) >= targetCount then
                return true
            end
            break
        end
    end
    local princess = readStockBee(sideConfig, princessSlot, beeName, "Princess")
    if not princess then
        print("留种公主蜂已被移走或尚未扫描。")
        return false
    end
    local droneSlot, drone = findStockDrone(sideConfig, princess, beeName, useAcclimatiser, stock)
    if not droneSlot then
        print("找不到已扫描的留种雄蜂，停止补充雄蜂。")
        return false
    end
    local genes = princess.individual.active
    if genes.fertility == 1 then
        print("该蜂种的繁殖力为 1，无法补充雄蜂。")
        return
    end
    local missingTolerance = useAcclimatiser and getMissingTolerance(princess, drone)
    if cycleIsDone(sideConfig) or transposer.getStackInSlot(sideConfig.breeder, 1) ~= nil
        or transposer.getStackInSlot(sideConfig.breeder, 2) ~= nil then
        error("蜂箱里仍有上一轮的蜜蜂。请先收回公主蜂和雄蜂，再重新运行。", 0)
    end
    print("正在繁殖 " .. beeName .. " 的雄蜂，保证种群不会断代.")
    local storage = archiveView(sideConfig, stock)
    local loadedPair = loadPopulationPair(sideConfig, sideConfig.storage, droneSlot, sideConfig.storage, princessSlot, missingTolerance)
    storage.slots[droneSlot] = transposer.getStackInSlot(sideConfig.storage, droneSlot)
    storage.slots[princessSlot] = transposer.getStackInSlot(sideConfig.storage, princessSlot)
    local stableParent = (not useAcclimatiser or countMaxTolerance(princess) == 4)
        and loadedPair and isMatchingPair(princess, drone, beeName) and princess
    local stableStock = stableParent and countStockDrones(sideConfig, stableParent, beeName, nil,
        indexStorage(storage.size, storage.slots))
    local bestTotal, stalled = stableStock or 0, 0
    while stalled < config.imprintToleranceCycleLimit do
        if missingTolerance then
            adjustStagedPrincess(sideConfig, acclimatiserConfig, missingTolerance)
            missingTolerance = nil
        end
        local adjusted = waitForBeeCycle(sideConfig, breeder, acclimatiserConfig,
            stableParent and countMaxTolerance(stableParent) == 4, nil, storage)
        if stableParent and not adjusted then
            local nextPrincess, nextDrone, droneCount = getStableBrood(sideConfig, stableParent, beeName)
            local total = stableStock + (droneCount or 0)
            if nextPrincess and nextDrone and total > bestTotal and total < targetCount then
                bestTotal, stalled = total, 0
                print("繁殖进度: " .. total .. "/" .. targetCount .. "（批量扫描前）")
                if not loadPopulationPair(sideConfig, sideConfig.breeder, nextDrone, sideConfig.breeder, nextPrincess) then
                    stableParent = nil
                end
                goto continue
            end
        end
        do
            local offspring = getScannedOffspring(sideConfig)
            local princessOutput, bestDroneOutput, bestScore = nil, nil, -1
            for slot, bee in pairs(offspring) do
                local _, beeType = utility.getItemName(bee)
                if beeType == "Princess" then
                    princessOutput = slot
                    princess = bee
                end
            end
            assert(princessOutput, "未找到繁育产出的公主蜂。")

            local total = 0
            for slot, bee in pairs(offspring) do
                local _, beeType = utility.getItemName(bee)
                if beeType == "Drone" then
                    local matchingPair = isMatchingPair(princess, bee, beeName)
                    if matchingPair then
                        total = total + bee.size
                    end
                    local rank = useAcclimatiser and getDroneToleranceRank(princess, bee, beeName) or utility.getBeePureness(beeName, bee)
                    local score = rank * 3
                        + (matchingPair and 2 or (utility.areGenesEqual(bee.individual) and 1 or 0))
                    if score > bestScore then
                        bestDroneOutput, bestScore = slot, score
                    end
                end
            end
            assert(bestDroneOutput, "未找到繁育产出的雄蜂。")
            local roundStock = indexStorage(storage.size, storage.slots)
            total = total + countStockDrones(sideConfig, princess, beeName, nil, roundStock)
            local done = total >= targetCount and (not useAcclimatiser or countMaxTolerance(princess) == 4)
            print("繁殖进度: " .. total .. "/" .. targetCount)
            if total > bestTotal and (not useAcclimatiser or countMaxTolerance(princess) == 4) then
                bestTotal, stalled = total, 0
            else
                stalled = stalled + 1
            end
            if not done and stalled < config.imprintToleranceCycleLimit then
                local droneSide, nextDroneSlot, _, nextDrone = chooseToleranceDrone(
                    sideConfig, princess, offspring[bestDroneOutput], bestDroneOutput, beeName, useAcclimatiser, roundStock)
                missingTolerance = useAcclimatiser and getMissingTolerance(princess, nextDrone)
                stableParent = (not useAcclimatiser or countMaxTolerance(princess) == 4)
                    and isMatchingPair(princess, nextDrone, beeName) and princess
                if not loadPopulationPair(sideConfig, droneSide, nextDroneSlot, sideConfig.output, princessOutput, missingTolerance) then
                    stableParent = nil
                end
                if droneSide == sideConfig.storage then
                    storage.slots[nextDroneSlot] = transposer.getStackInSlot(sideConfig.storage, nextDroneSlot)
                end
            end
            storeStableOffspring(sideConfig, offspring, stalled == config.imprintToleranceCycleLimit and bestDroneOutput or nil, storage)
            stableStock = not done and stableParent and countStockDrones(sideConfig, stableParent, beeName, nil,
                indexStorage(storage.size, storage.slots))
            if done then
                print("扫描完成， " .. beeName .. " 种群的蜜蜂已被送回存储箱")
                return true
            end
        end
        ::continue::
    end
    print("多轮繁殖后仍未达到留种数量，已保留公主蜂和候选雄蜂。")
    return false
end


local robotRequestId = 0
local function requestRobot(address, command, ...)
    robotRequestId = robotRequestId + 1
    local id = tostring(computer.uptime()) .. "/" .. robotRequestId
    if address then
        modem.send(address, config.robotPort, command, id, ...)
    else
        modem.broadcast(config.robotPort, command, id)
    end
    local timeout = command == "update" and 180
        or (command == "prepare" or command == "brew") and 120
        or command == "returnSupplies" and 30 or 5
    local deadline = computer.uptime() + timeout
    local remaining = deadline - computer.uptime()
    while remaining > 0 do
        local signal, receiver, sender, port, _, reply, replyId, success, extra, placed, reason, status =
            event.pull(remaining, "modem_message")
        if not signal then
            break
        end
        if receiver == modem.address and port == config.port and (not address or address == sender)
            and reply == command and replyId == id and type(success) == "boolean" then
            return success, sender, extra, placed, reason, status
        end
        remaining = deadline - computer.uptime()
    end
    return nil
end

local robotCanPrepare = {}
local robotCanReturnSupplies = {}
function utility.findRobot()
    local found, address, capability, canReturnSupplies = requestRobot(nil, "check")
    if found then
        robotCanPrepare[address] = capability
        robotCanReturnSupplies[address] = canReturnSupplies
        return address
    end
end

function utility.updateRobot(branch, revision)
    if not modem or not modem.isWireless() then
        return false, "主电脑没有可用的无线网卡。"
    end
    modem.open(config.port)
    local address = utility.findRobot()
    if not address then return false, "未找到正在运行的机器人。" end
    print("正在等待机器人更新……")
    local ok, _, installed, _, reason = requestRobot(address, "update", branch, revision)
    if ok and installed == revision then return true end
    return false, reason or "机器人未确认更新，请检查连接和机器人脚本版本。"
end

local function chooseNumber(prompt, options)
    print(prompt)
    for i, option in ipairs(options) do print(i .. ". " .. option) end
    while true do
        local input = io.read()
        if not input or input == "0" then return end
        local number = tonumber(input)
        if number and options[number] then return number end
        print("请输入有效编号，输入 0 取消。")
    end
end

function utility.orderBrew()
    if not modem or not modem.isWireless() then
        print("需要无线网卡与机器人通信。")
        return false
    end
    modem.open(config.port)
    local address = utility.findRobot()
    if not address then print("未找到机器人。"); return false end
    local temp = chooseNumber("请选择温度（0 取消）：", {"冰冷", "寒冷", "普通", "温暖", "炎热", "地狱"})
    if not temp then return end
    local humidity = chooseNumber("请选择湿度（0 取消）：", {"干燥", "普通", "潮湿"})
    if not humidity then return end
    local ok, _, choices, free, reason = requestRobot(address, "brewOptions", temp, humidity)
    if not ok then print(reason or "机器人未回应，请检查机器人脚本版本及连接。"); return false end
    local keys, labels = {}, {}
    for key, label in choices:gmatch("([^\t\n]+)\t([^\n]+)") do
        keys[#keys + 1], labels[#labels + 1] = key, label
    end
    if #keys == 0 then print("没有该温湿度的已绑定药水，请在机器人上运行 robot -configure。"); return false end
    if free < 1 then print("机器人背包没有空槽。"); return false end
    local choice = chooseNumber("请选择群系（0 取消）：", labels)
    if not choice then return end
    print("请输入药水数量（1-" .. free .. "，0 取消）：")
    local quantity
    repeat
        local input = io.read()
        if not input or input == "0" then return end
        quantity = tonumber(input)
        if not quantity or quantity % 1 ~= 0 or quantity < 1 or quantity > free then
            quantity = nil
            print("请输入有效数量。")
        end
    until quantity
    local received = 0
    for i = 1, quantity do
        print("正在等待机器人获取药水 " .. i .. "/" .. quantity)
        local success, _, _, _, failure = requestRobot(address, "brew", keys[choice])
        if not success then print(failure or "等待机器人回复超时，请检查背包。"); break end
        received = received + 1
    end
    print("已确认获取 " .. received .. " 瓶药水，请从机器人背包取走。")
    return received == quantity
end

function utility.returnRobotSupplies(address)
    if not address or not robotCanReturnSupplies[address] then return end
    local returned, _, _, _, reason = requestRobot(address, "returnSupplies")
    if not returned then
        print("机器人未完成 AE 物品回收：" .. (reason and reason ~= "" and reason or "请检查机器人连接。"))
    end
end

local function foundationFor(requirements)
    local foundation, condition
    for _, requirement in ipairs(requirements) do
        local block = requirement:match("^Requires (.+) as a foundation%.?$")
        if block then
            if foundation and foundation ~= block then
                return nil, nil, true
            end
            foundation, condition = block, requirement
        end
    end
    return foundation, condition, false
end

local function markCovered(handled, conditions)
    if type(conditions) == "string" then
        for condition in conditions:gmatch("[^\n]+") do
            handled[condition] = true
        end
    end
end

local function requestBreedingPreparation(robotAddress, command, beeName, foundation, requirements, step)
    local arguments = {}
    for index, condition in ipairs(requirements) do
        arguments[index] = condition
    end
    if foundation then
        arguments[#arguments + 1] = "foundationParents:" .. step.allele1.name .. "\n" .. step.allele2.name
    end
    return requestRobot(robotAddress, command, beeName, foundation or "", table.unpack(arguments))
end

function utility.confirmBreedingPlan(chain, robotAddress, useMutatron)
    local names = {}
    for name in pairs(chain) do names[#names + 1] = name end
    table.sort(names)
    print("计划育种列表：")
    for _, name in ipairs(names) do
        local step = chain[name]
        local requirements = step.specialConditions or {}
        print(string.format("%s（%s + %s）", name, step.allele1.name, step.allele2.name))
        if useMutatron and utility.isBeeSpeciesBlacklistedInMutatron(name) then
            print("  该步骤需要人工育种。请在收到亲本后自行突变，再把本轮产出的公主蜂和雄蜂放回输出箱。")
            for _, requirement in ipairs(requirements) do print("  " .. requirement) end
        elseif not useMutatron and #requirements > 0 then
            local foundation, foundationCondition, multipleFoundations = foundationFor(requirements)
            local handled = {}
            if robotAddress and robotCanPrepare[robotAddress] == "inspect" and not multipleFoundations then
                local inspected, _, covered, status, reason =
                    requestBreedingPreparation(robotAddress, "inspect", name, foundation, requirements, step)
                if inspected then
                    markCovered(handled, covered)
                    if covered and covered ~= "" then
                        print("  有匹配的群系药水绑定，执行时检查成品和配方。")
                    end
                    if foundation and (status == "ready" or status == "missing") then
                        handled[foundationCondition] = true
                    end
                    if reason and reason ~= "" then print("  " .. reason) end
                    if status == "missing" then
                        print("  到达这一步时若仍缺货，请在 AE 补货后输入 retry。")
                    end
                else
                    print("  未能查询机器人库存和群系绑定。")
                end
            elseif robotAddress and foundation and not multipleFoundations then
                print("  当前机器人版本无法预查基底库存，请确认背包中已备货。")
            end
            local manual = false
            for _, requirement in ipairs(requirements) do
                if not handled[requirement] then
                    print("  需人工确认或满足：" .. requirement)
                    manual = true
                end
            end
            if manual then
                print("  无法自动满足条件时，可领取亲本进行人工育种，再放回本轮产出。")
            end
        end
    end
    print("输入 ok 确认开始杂交，输入 cancel 取消。")
    while true do
        local answer = io.read()
        if answer == "ok" then return true end
        if not answer or answer == "cancel" then return false end
        print("请输入 ok 或 cancel。")
    end
end

local function prepareBreedingStep(robotAddress, beeName, foundation, foundationCondition, requirements, step)
    local handled = {}
    if robotCanPrepare[robotAddress] then
        print("正在等待机器人准备突变条件……")
        local success, _, covered, placed, reason, status =
            requestBreedingPreparation(robotAddress, "prepare", beeName, foundation, requirements, step)
        if success == nil then
            print("机器人准备超时，请检查机器人位置和连接。")
            return false
        end
        if not success then
            print("机器人未能完成准备：" .. tostring(reason or "请检查机器人。"))
            return false
        end
        if placed and foundationCondition then
            print("机器人已放置：" .. foundation)
            handled[foundationCondition] = true
        end
        if type(covered) == "string" and covered ~= "" then
            print(status == "climateReused" and "沿用机器人最近设置的群系。" or "机器人已投掷季节变迁之酿。")
            markCovered(handled, covered)
        end
    elseif foundation then
        print("正在让机器人放置：" .. foundation)
        if not requestRobot(robotAddress, "place", foundation) then
            print("机器人无法放置 " .. foundation .. "，请检查基底。")
            return false
        end
        print("机器人已放置：" .. foundation)
        handled[foundationCondition] = true
    end
    for _, requirement in ipairs(requirements) do
        if not handled[requirement] then return false end
    end
    print("机器人已处理全部突变条件，继续育种。")
    return true
end

local function handOffBreeding(beeName, sideConfig, princessSlot, droneSlot)
    local size = transposer.getInventorySize(sideConfig.output)
    local empty = {}
    for slot = 1, size do
        if not transposer.getStackInSlot(sideConfig.output, slot) then
            empty[#empty + 1] = slot
            if #empty == 2 then break end
        end
    end
    if #empty < 2 then
        print("请先为人工育种在输出箱腾出两个空槽。")
        return false
    end
    if transferItem(sideConfig.storage, sideConfig.output, 1, princessSlot, empty[1]) ~= 1 then
        print("公主蜂未能送到输出箱，请检查库存。")
        return false
    end
    if transferItem(sideConfig.storage, sideConfig.output, 1, droneSlot, empty[2]) ~= 1 then
        local storage = archiveView(sideConfig)
        storeRecoveredBee(sideConfig, empty[1], 1, storage)
        print("雄蜂未能送到输出箱，已尝试收回公主蜂。")
        return false
    end
    print(string.format("请取走输出箱第 %d、%d 槽的亲本，手动培育 %s。取走剩余亲本，将本轮产出的一只公主蜂和雄蜂放回输出箱，再输入 ok。",
        empty[1], empty[2], beeName))
    while true do
        local answer = io.read()
        if not answer then return false end
        if answer == "ok" then
            local found = {}
            for slot = 1, size do
                local bee = transposer.getStackInSlot(sideConfig.output, slot)
                local kind = bee and beeTypes[bee.name]
                if kind then found[kind] = (found[kind] or 0) + bee.size end
            end
            if found.Princess == 1 and found.Drone and not found.Queen then
                return true
            end
        end
        print("请确认输出箱中有本轮产出的一只公主蜂和雄蜂，并取走蜂后，再输入 ok。")
    end
end

function utility.breed(beeName, breedData, sideConfig, robotAddress, breeder, acclimatiserConfig, restarts, manualOnly)
    print("正在尝试杂交 " .. beeName .. " 的蜜蜂.")
    local basePrincessSlot, baseDroneSlot = utility.findPair(breedData, sideConfig, acclimatiserConfig and acclimatiserConfig.useAcclimatiser)
    if basePrincessSlot == -1 or baseDroneSlot == -1 then
        print("找不到 " .. beeName .. " 蜂的亲本，停止育种。")
        return false
    end
    local basePrincess = transposer.getStackInSlot(sideConfig.storage, basePrincessSlot) --In case princess needs to be converted
    local basePrincessSpecies,_ = utility.getItemName(basePrincess)
    local chance = breedData.chance

    local breederSize = transposer.getInventorySize(sideConfig.breeder)
    if(breederSize == 12) then --Apiary exclusive.
        for i=10,12 do
            local frame = transposer.getStackInSlot(sideConfig.breeder,i)
            if frame ~= nil and frame.name == "MagicBees:item.frenziedFrame"then
                chance = math.min(100, chance*10)
            end
        end
    end
    if chance ~= breedData.chance then
        print("检测到会改变突变概率的框架。")
    end
    
    print("本次杂交突变概率：".. breedData.chance .. "%")
    if breederSize == 12 then
        print("实际突变概率: " .. chance .. "%，有概率产生其它非目标种群的突变")
    else
        print("使用蜂箱组时无法确定实际突变概率，可能产生其他品种。")
    end
    local requirements = breedData.specialConditions or {}
    local manual = manualOnly
    if #requirements > 0 then
        print("该目标种群的突变有如下特殊要求：")
        for _, requirement in ipairs(requirements) do
            print("突变条件：" .. requirement)
        end
        local foundation, foundationCondition, multipleFoundations = foundationFor(requirements)
        if not manualOnly and robotAddress and not multipleFoundations then
            while not prepareBreedingStep(robotAddress, beeName, foundation, foundationCondition, requirements, breedData) do
                print("突变条件尚未满足。补齐方块或药水后输入 retry 重新检查，输入 manual 领取亲本进行人工育种。")
                local answer = io.read()
                while answer and answer ~= "retry" and answer ~= "manual" do
                    print("请输入 retry 或 manual。")
                    answer = io.read()
                end
                if not answer then return false end
                if answer == "manual" then
                    manual = true
                    break
                end
            end
        else
            manual = true
        end
    end

    local fromManualOutput = false
    if manual then
        if not handOffBreeding(beeName, sideConfig, basePrincessSlot, baseDroneSlot) then
            return false
        end
        fromManualOutput = true
    else
        safeTransfer(sideConfig.storage,sideConfig.breeder, 1, basePrincessSlot, "storage", "breeder")
        safeTransfer(sideConfig.storage,sideConfig.breeder, 1, baseDroneSlot, "storage", "breeder")
    end
    local isPure = false
    local isGeneticallyPerfect = false --In this case genetic perfection refers to the bee having the same active and inactive genes
    local messageSent = false --About mutation frames

    local princess = nil
    local princessPureness = 0
    local princessSlot = nil
    local bestDrone = nil
    local bestDronePureness = -1
    local bestDroneSlot = nil
    local offspring

    local function discardRemainingOffspring()
        for slot in pairs(offspring) do
            safeTransfer(sideConfig.output, sideConfig.garbage, 64, slot, "output", "garbage")
        end
    end

    while(not isPure) or (not isGeneticallyPerfect) do
        if not fromManualOutput then
            waitForBeeCycle(sideConfig, breeder, acclimatiserConfig)
        end
        print("扫描蜜蜂中")
        offspring = getScannedOffspring(sideConfig, fromManualOutput)
        fromManualOutput = false
        local scanCount = 0
        for slot in pairs(offspring) do
            scanCount = math.max(scanCount, slot)
        end
        if scanCount == 0 then
            print("蜂箱中的蜜蜂已被取出，请放回一只公主蜂和一只雄蜂。")
            waitForBeeCycle(sideConfig, breeder, acclimatiserConfig)
            print("正在继续育种……")
            goto continue
        end
        print("分析中")
        princess = nil
        princessPureness = 0
        princessSlot = nil
        bestDrone = nil
        bestDronePureness = -1
        bestDroneSlot = nil
        for i=1,scanCount do
            local item = offspring[i]
            if not item then
                goto nextOffspring
            end
            local _,type = utility.getItemName(item)
            if type == "Princess" then
                princessSlot = i
                princess = item
                if item.individual.active.species.name == beeName then
                    princessPureness = princessPureness + 1
                end
                if item.individual.inactive.species.name == beeName then
                    princessPureness = princessPureness + 1
                end
            else
                local dronePureness = 0
                if item.individual.active.species.name == beeName then
                    dronePureness = dronePureness + 1
                end
                if item.individual.inactive.species.name == beeName then
                    dronePureness = dronePureness + 1
                end
                if dronePureness > bestDronePureness then
                    bestDronePureness = dronePureness
                    bestDroneSlot = i
                    bestDrone = item
                end
            end
            ::nextOffspring::
        end

        if (princessPureness + bestDronePureness) == 4 then
            print("目标蜜蜂的种群信息为纯合子")
            isPure = true
            isGeneticallyPerfect = utility.ensureGeneticEquivalence(princessSlot, bestDroneSlot, sideConfig) --Makes sure all genes are equal. will move genetically equivalent bee to storage
            if not isGeneticallyPerfect then
                print("目标蜜蜂的其它等位基因为杂合子，需要继续繁育提纯")
                safeTransfer(sideConfig.output, sideConfig.breeder, 1, princessSlot, "output", "breeder") --Send princess to breeding slot
                safeTransfer(sideConfig.output, sideConfig.breeder, 1, bestDroneSlot, "output", "breeder") --Send drone to breeding slot
                discardRemainingOffspring()
            end
        elseif (princessPureness + bestDronePureness) > 0 then
            if (not messageSent) then
                messageSent = true
                print("目标种群已出现")
                print("我们强烈建议您此时拿出带有突变效果的框架，以防该基因消失")
                os.sleep(5)
            end
            local princessSpecies = princess.individual.active.species.name .. "/" .. princess.individual.inactive.species.name
            local droneSpecies = bestDrone.individual.active.species.name .. "/" .. bestDrone.individual.inactive.species.name
            print("正在将" .. princessSpecies .. " 公主蜂和" .. droneSpecies .. " 雄蜂进行杂交")
            safeTransfer(sideConfig.output, sideConfig.breeder, 1, princessSlot, "output", "breeder") --Send princess to breeding slot
            safeTransfer(sideConfig.output, sideConfig.breeder, 1, bestDroneSlot, "output", "breeder") --Send drone to breeding slot
            discardRemainingOffspring()
        else
            print("目标种群未找到（杂交失败）")
            print("正在搜索备用的雄蜂")
            local bestReserveScore, bestReserveSlot, bestReserveDrone = getBestBreedReserve(beeName, sideConfig)
            if bestReserveDrone ~= nil then
                print("已找到备用雄蜂，蜂种纯度：" .. bestReserveScore .. "/" .. "2")
                safeTransfer(sideConfig.garbage, sideConfig.breeder, 1, bestReserveSlot, "garbage", "breeder")
                safeTransfer(sideConfig.output, sideConfig.breeder, 1, princessSlot, "output", "breeder")
                discardRemainingOffspring()
            else
                print("找不到一个好的备用雄蜂！准备重新从父代种开始杂交。")
                safeTransfer(sideConfig.output,sideConfig.breeder, 1, princessSlot, "output", "breeder") -- Move to breeder for conversion
                discardRemainingOffspring()
                if (restarts or 0) >= config.breedingRetryLimit then
                    print("已达到育种重试上限。公主蜂留在蜂箱，请检查亲本和突变条件。")
                    return false
                end
                if not utility.convertPrincess(basePrincessSpecies, sideConfig, nil, breeder, acclimatiserConfig) then
                    return false
                end
                local stabiliseTolerance = acclimatiserConfig and acclimatiserConfig.useAcclimatiser
                local populated = utility.populateBee(basePrincessSpecies, sideConfig, 16, breeder, acclimatiserConfig, stabiliseTolerance)
                if stabiliseTolerance and not populated then
                    print("亲本的全 5 耐受培育尚未完成，停止重新杂交。")
                    return false
                end
                return utility.breed(beeName, breedData, sideConfig, robotAddress, breeder, acclimatiserConfig, (restarts or 0) + 1, manualOnly)
            end
        end
        ::continue::
    end
    for i in pairs(offspring) do
        if i ~= bestDroneSlot and i ~= princessSlot then
            safeTransfer(sideConfig.output,sideConfig.garbage, 64, i, "output", "garbage") --Move irrelevant drones to garbage
        end
    end
    print("育种完成。" .. beeName .. " 公主蜂及其雄蜂已移至存储。")
    return true
end

---breed with mutatron and imprinter
---@param beeName string bee name.
---@param breedData table breedData object.
---@param sideConfig table config object.
---@param breeder table breeder object.
---@param acclimatiserConfig table acclimatiserConfig object.
---@param forceImprintPrincess boolean? Whether to imprint the first princess after mutation.
---@return boolean success, string? reason
function utility.breedByMutatron(beeName, breedData, sideConfig, breeder, acclimatiserConfig, forceImprintPrincess)
    assert(breeder ~= nil, "未检测到蜂箱组件。")
    print("正在使用诱变机培育 " .. beeName .. " 蜂。")
    if utility.isBeeSpeciesBlacklistedInMutatron(beeName) then
        print("该蜂种无法通过诱变机培育。")
        return utility.breed(beeName, breedData, sideConfig, nil, breeder, acclimatiserConfig, nil, true)
    end

    local basePrincessSlot, baseDroneSlot = utility.findPair(breedData, sideConfig)
    if basePrincessSlot == -1 or baseDroneSlot == -1 then
        print("找不到 " .. beeName .. " 蜂的亲本，停止育种。")
        return false
    end

    safeTransfer(sideConfig.storage,sideConfig.scanner, 1, basePrincessSlot, "storage", "mutatron", config.slot.scanner.Mutatron, true)
    safeTransfer(sideConfig.storage,sideConfig.scanner, 1, baseDroneSlot, "storage", "mutatron", config.slot.scanner.Mutatron, true)
    -- princess and drone transferred to mutatron

    -- wait until mutatron done, transfer queen to breeder
    local mutation = waitForMachineOutput(sideConfig, 1, "诱变机")
    if mutation.name == "gendustry:Waste" then
        print("诱变失败，公主蜂和雄蜂已死亡，可以重试。")
        safeTransfer(sideConfig.output, sideConfig.garbage, 64, 1, "output", "garbage")
        return false, "retry"
    end
    -- successfuly mutated
    -- still need to check if the bee's gene is dangerous, force to imprint it if so
    -- queen in output#1
    local killed = utility.forceImprintIfNeeded(sideConfig.output, 1, sideConfig)
    if killed then
        print("蜂后在压印时死亡，可以重试。")
        return false, "retry"
    end

    -- mutation work done, move queen to breeder
    safeTransfer(sideConfig.output, sideConfig.breeder, 64, 1, "output", "breeder")


    local isPure = false
    local isGeneticallyPerfect = false --In this case genetic perfection refers to the bee having the same active and inactive genes

    local princessPureness = 0
    local princessSlot = nil
    local bestDronePureness = -1
    local bestDroneSlot = nil
    local scanCount = 0
    local firstQueen = true

    while(not isPure) or (not isGeneticallyPerfect) do
        local _, reason = waitForBeeCycle(sideConfig, breeder, acclimatiserConfig, nil, nil, nil,
            firstQueen and forceImprintPrincess)
        if reason then return false, reason end
        firstQueen = false
        print("扫描蜜蜂中")
        local offspring = getScannedOffspring(sideConfig)
        scanCount = 0
        for slot in pairs(offspring) do
            scanCount = math.max(scanCount, slot)
        end
        if scanCount == 0 then
            print("蜂箱中的蜜蜂已被取出，请放回一只公主蜂和一只雄蜂。")
            waitForBeeCycle(sideConfig, breeder, acclimatiserConfig)
            print("正在继续育种……")
            goto continueMutatron
        end
        print("分析中")
        princessPureness = 0
        princessSlot = nil
        bestDronePureness = -1
        bestDroneSlot = nil
        for i=1,scanCount do
            local item = offspring[i]
            if not item then
                goto nextOffspring
            end
            local _,type = utility.getItemName(item)
            if type == "Princess" then
                princessSlot = i
                if item.individual.active.species.name == beeName then
                    princessPureness = princessPureness + 1
                end
                if item.individual.inactive.species.name == beeName then
                    princessPureness = princessPureness + 1
                end
            else
                local dronePureness = 0
                if item.individual.active.species.name == beeName then
                    dronePureness = dronePureness + 1
                end
                if item.individual.inactive.species.name == beeName then
                    dronePureness = dronePureness + 1
                end
                if dronePureness > bestDronePureness then
                    bestDronePureness = dronePureness
                    bestDroneSlot = i
                end
            end
            ::nextOffspring::
        end

        assert(bestDroneSlot ~= nil, "诱变结果异常，未找到预期的纯种蜜蜂。")
        assert(princessSlot ~= nil, "诱变结果异常，未找到预期的纯种蜜蜂。")

        -- Later generations still use the configured forced-gene checks.
        killed = utility.forceImprintIfNeeded(sideConfig.output, princessSlot, sideConfig, forceImprintPrincess)
        forceImprintPrincess = false
        if killed then
            print("公主蜂在压印时死亡，可以重试。")
            for i=1,scanCount do
                safeTransfer(sideConfig.output,sideConfig.garbage, 64, i, "output", "garbage") --Move all bees to garbage
            end
            return false, "retry"
        end

        local droneCount = offspring[bestDroneSlot].size
        waitForImprinterSlot(sideConfig)
        safeTransfer(sideConfig.output, sideConfig.scanner, droneCount, bestDroneSlot, "output", "imprinter", config.slot.scanner.Imprinter)
        bestDroneSlot = config.slot.output.imprinted
        -- The machine may return drones individually after processing a stack.
        local drone = waitForMachineOutput(sideConfig, bestDroneSlot, "工业压印机", "Forestry:beeDroneGE", droneCount)
        local princess = transposer.getStackInSlot(sideConfig.output, princessSlot)
        local princessPureness = utility.getBeePureness(beeName, princess)
        bestDronePureness = utility.getBeePureness(beeName, drone)

        if (princessPureness + bestDronePureness) == 4 then
            print("目标蜜蜂的种群信息为纯合子")
            isPure = true
            isGeneticallyPerfect = utility.ensureGeneticEquivalence(princessSlot, bestDroneSlot, sideConfig) --Makes sure all genes are equal. will move genetically equivalent bee to storage
            if not isGeneticallyPerfect then
                print("目标蜜蜂的其它等位基因为杂合子，需要继续繁育提纯")
                safeTransfer(sideConfig.output, sideConfig.breeder, 1, princessSlot, "output", "breeder") --Send princess to breeding slot
                safeTransfer(sideConfig.output, sideConfig.breeder, 1, bestDroneSlot, "output", "breeder") --Send drone to breeding slot
                dumpOutput(sideConfig, scanCount, bestDroneSlot)
            end
        else
            local princessName = utility.getItemName(princess)
            local droneName = utility.getItemName(drone)
            print(string.format("压印结果未组成 %s 纯种配对。公主蜂：%s（%d/2），雄蜂：%s（%d/2）。本轮蜜蜂保留在输出箱。",
                beeName, princessName or "未知", princessPureness, droneName or "未知", bestDronePureness))
            return false
        end
        ::continueMutatron::
    end
    for i=1,scanCount do
        if i ~= bestDroneSlot and i ~= princessSlot then
            safeTransfer(sideConfig.output,sideConfig.garbage, 64, i, "output", "garbage") --Move irrelevant drones to garbage
        end
    end
    print("育种完成。" .. beeName .. " 公主蜂及其雄蜂已移至存储。")

    return true
end

function utility.ensureGeneticEquivalence(princessSlot, droneSlot, sideConfig)
    local princess = transposer.getStackInSlot(sideConfig.output,princessSlot)
    local drone = transposer.getStackInSlot(sideConfig.output,droneSlot)
    local targetGenes = princess.individual.active
    local isEquivalent = utility.isGeneticallyEquivalent(princess, drone, princess.individual.active, false)
    if isEquivalent then
        print("目标蜜蜂的所有基因都是纯合子了！")
        safeTransfer(sideConfig.output, sideConfig.storage, 1, princessSlot, "output", "storage")
        safeTransfer(sideConfig.output, sideConfig.storage, 64, droneSlot, "output", "storage")
        return true
    end
    return false
end

function utility.getImprintTargetGenes(templateGenes, acclimatiserConfig)
    if not (acclimatiserConfig and acclimatiserConfig.useAcclimatiser) then
        return templateGenes
    end
    local target = {}
    for gene, value in pairs(templateGenes) do
        target[gene] = value
    end
    target.temperatureTolerance = maxTolerance
    target.humidityTolerance = maxTolerance
    return target
end

local function continueImprinting(sideConfig, princessSlot, droneSlot, offspring, storage, excludedDroneSpecies, missingTolerance)
    safeTransfer(sideConfig.output, sideConfig.breeder, 1, droneSlot, "output", "breeder", 2)
    placeBreedingPrincess(sideConfig, sideConfig.output, princessSlot, "output", missingTolerance)
    if offspring[princessSlot].size == 1 then
        offspring[princessSlot] = nil
    end
    if offspring[droneSlot].size == 1 then
        offspring[droneSlot] = nil
    end
    return storeStableOffspring(sideConfig, offspring, nil, storage, excludedDroneSpecies)
end

local function discardOldImprintDrones(sideConfig, side, princess, beeName, inventory, lastSlot)
    local species = princess.individual.active.species
    local pending = {}
    for slot, item in pairs(inventory) do
        if slot <= lastSlot and item.name == "Forestry:beeDroneGE"
            and (not item.individual or not item.individual.displayName or item.individual.displayName == beeName) then
            pending[slot] = true
        end
    end
    local warned = false
    while next(pending) do
        for slot in pairs(pending) do
            local bee = transposer.getStackInSlot(side, slot)
            local name, kind = utility.getItemName(bee)
            local individual = bee and bee.individual
            local activeSpecies = individual and individual.active and individual.active.species
            if kind == "Drone" and name == beeName and activeSpecies and individual.inactive
                and (not species.uid or activeSpecies.uid == species.uid) and not isMatchingPair(princess, bee, beeName) then
                local moved = transferItem(side, sideConfig.garbage, bee.size, slot)
                if moved == bee.size then
                    bee = nil
                    pending[slot] = nil
                elseif moved > 0 then
                    bee = transposer.getStackInSlot(side, slot)
                end
            else
                pending[slot] = nil
            end
            inventory[slot] = bee
        end
        if next(pending) then
            if not warned then
                print("杂物箱暂时无法接收旧雄蜂，请腾出空间。")
                warned = true
            end
            os.sleep(recoveryPollInterval)
        end
    end
end

local function cleanImprintStorage(sideConfig, princess, beeName)
    print("正在清理存储箱中该蜂种的旧雄蜂……")
    local size = transposer.getInventorySize(sideConfig.storage)
    local slots = getInventorySnapshot(sideConfig.storage, size)
    discardOldImprintDrones(sideConfig, sideConfig.storage, princess, beeName, slots, size - 1)
    return {size = size, slots = slots}
end

function utility.hasImprintedPair(beeName, sideConfig, targetGenes, princess, countLimit)
    if not princess then
        local stock = getStorageIndex(sideConfig)
        princess = readStockBee(sideConfig, getBeeSlots(stock, beeName, "Princess")[1], beeName, "Princess")
    end
    if princess and princess.individual.active and princess.individual.inactive
        and utility.isGeneticallyEquivalent(princess, princess, targetGenes, true) then
        local count = countStockDrones(sideConfig, princess, beeName, countLimit or 1)
        return count > 0, count
    end
    return false
end

function utility.findImprintedStockDrone(beeName, sideConfig, targetGenes, princess, stock)
    stock = stock or getStorageIndex(sideConfig)
    if not princess then
        princess = readStockBee(sideConfig, getBeeSlots(stock, beeName, "Princess")[1], beeName, "Princess")
    end
    if not (princess and princess.individual and princess.individual.active) then
        return
    end
    local species = princess.individual.active.species
    local count, firstSlot, first = 0, nil, nil
    local function matches(drone)
        return utility.getBeePureness(beeName, drone, species.uid) == 2
            and utility.isGeneticallyEquivalent(drone, drone, targetGenes, true)
    end
    for _, slot in ipairs(getBeeSlots(stock, beeName, "Drone")) do
        local drone = slot ~= stock.size and stock.slots[slot]
        if drone and (not (drone.individual.active and drone.individual.inactive) or matches(drone)) then
            drone = readStockBee(sideConfig, slot, beeName, "Drone")
            if drone and matches(drone) then
                if not first then firstSlot, first = slot, drone end
                count = count + drone.size
                -- Use one drone for the cross and keep at least one in storage.
                if count >= 2 then return firstSlot, first end
            end
        end
    end
end

local function templateMatches(bee, genes)
    local _, kind = utility.getItemName(bee)
    return kind == "Drone" and bee.individual.active and (not genes
        or utility.areGenesEqual({active = genes, inactive = bee.individual.active}))
end

function utility.getStockFertility(beeName, sideConfig)
    local stock = getStorageIndex(sideConfig)
    for _, slot in ipairs(getBeeSlots(stock, beeName, "Princess")) do
        local princess = stock.slots[slot]
        if princess.individual.active and princess.individual.inactive then
            return princess.individual.active.fertility
        end
    end
end

function utility.imprintFromTemplate(beeName, sideConfig, templateGenes, breeder, acclimatiserConfig, deepClean, retryOnFailure)
    local stock = getStorageIndex(sideConfig)
    local size = stock.size
    local templateDrone = transposer.getStackInSlot(sideConfig.storage, size)
    if not templateMatches(templateDrone, templateGenes) then
        print("找不到与本次目标基因相符的已扫描模板雄蜂。请检查存储箱最后一格。")
        return false
    end

    local basePrincessSlot = getBeeSlots(stock, beeName, "Princess")[1]
    if not basePrincessSlot or #getBeeSlots(stock, beeName, "Drone") == 0 then
        print("存储箱缺少该蜂种的公主蜂或雄蜂，停止压印。")
        return false
    end

    local basePrincess = readStockBee(sideConfig, basePrincessSlot, beeName, "Princess")
    if not basePrincess then
        print("原公主蜂已被移走或尚未扫描，请检查存储箱。")
        return false
    end
    if templateGenes == nil then
        templateGenes = templateDrone.individual.active
    end
    local excludedDroneSpecies = templateGenes.species
    local originalSpecies = basePrincess.individual.active.species
    local sameTemplateSpecies = excludedDroneSpecies and (excludedDroneSpecies.uid and excludedDroneSpecies.uid == originalSpecies.uid
        or not excludedDroneSpecies.uid and excludedDroneSpecies.name == originalSpecies.name)
    if sameTemplateSpecies then
        excludedDroneSpecies = nil
    end
    local targetGenes = utility.getImprintTargetGenes(templateGenes, acclimatiserConfig)
    local stabiliseTolerance = targetGenes ~= templateGenes
    local alreadyImprinted, matchingDroneCount = utility.hasImprintedPair(beeName, sideConfig, targetGenes, basePrincess, 16)
    if alreadyImprinted then
        if deepClean then
            cleanImprintStorage(sideConfig, basePrincess, beeName)
        end
        print("该蜂种已有模板基因，跳过压印。")
        return false, matchingDroneCount
    end

    print("正在将模板基因压印到 " .. beeName .. " 蜂。")
    local stockSlot, stockDrone = utility.findImprintedStockDrone(beeName, sideConfig, targetGenes, basePrincess, stock)
    local baseDroneSlot, baseDrone = stockSlot, stockDrone
    if not baseDroneSlot then
        baseDroneSlot, baseDrone = findStockDrone(sideConfig, basePrincess, beeName, stabiliseTolerance, stock)
    end
    if not baseDroneSlot and sameTemplateSpecies and templateDrone.size > 1 then
        baseDroneSlot, baseDrone = size, templateDrone
    end
    if not baseDroneSlot then
        if sameTemplateSpecies then
            print("请补充同种雄蜂，或在模板槽放入至少两只模板雄蜂，以保留一只模板。")
            return false
        end
        print("找不到已扫描的留种雄蜂，停止压印。")
        return false
    end
    local pairHasMaxTolerance = stabiliseTolerance and countMaxTolerance(basePrincess) == 4 and countMaxTolerance(baseDrone) == 4
    local stabilisingTolerance = stabiliseTolerance and not pairHasMaxTolerance
    local toleranceCycles = 0
    local imprintCycles = 0

    local useBaseDrone = stabilisingTolerance or (pairHasMaxTolerance and utility.hasTargetGenes(basePrincess, baseDrone, targetGenes))
    local firstDroneSlot = stockSlot or (useBaseDrone and baseDroneSlot or size)
    local firstDrone = stockDrone or (useBaseDrone and baseDrone or templateDrone)
    if sameTemplateSpecies and firstDroneSlot == size and templateDrone.size == 1 then
        firstDroneSlot, firstDrone = baseDroneSlot, baseDrone
    end
    if retryOnFailure and firstDroneSlot == size and templateDrone.size <= 1 then
        print("模板槽至少需要两只雄蜂，以保留一只模板。")
        return false
    end
    if stockSlot then
        print("使用已压印的同种雄蜂配对。")
    end
    -- Reuse the initial inventory read for selection and offspring storage throughout this imprint.
    local archiveStorage = archiveView(sideConfig, stock)
    local function preserveOffspring(offspring)
        for slot, bee in pairs(offspring) do
            if isExcludedDrone(bee, excludedDroneSpecies) then
                safeTransfer(sideConfig.output, sideConfig.garbage, bee.size, slot, "output", "garbage")
            else
                storeRecoveredBee(sideConfig, slot, bee.size, archiveStorage)
            end
        end
    end
    local missingTolerance = stabiliseTolerance and getMissingTolerance(basePrincess, firstDrone)
    placeBreedingPrincess(sideConfig, sideConfig.storage, basePrincessSlot, "storage", missingTolerance)
    safeTransfer(sideConfig.storage, sideConfig.breeder, 1, firstDroneSlot, "storage", "breeder")
    archiveStorage.slots[basePrincessSlot] = transposer.getStackInSlot(sideConfig.storage, basePrincessSlot)
    archiveStorage.slots[firstDroneSlot] = transposer.getStackInSlot(sideConfig.storage, firstDroneSlot)

    while true do
        local princess, princessSlot, bestDrone, bestDroneSlot
        local princessScore, princessPureness = 0, 0
        local bestDroneScore, bestDronePureness, bestDroneTolerance = -1, 0, -1
        if missingTolerance then
            adjustStagedPrincess(sideConfig, acclimatiserConfig, missingTolerance)
            missingTolerance = nil
        end
        waitForBeeCycle(sideConfig, breeder, acclimatiserConfig, nil, excludedDroneSpecies, archiveStorage)
        print("正在扫描……")
        local offspring = getScannedOffspring(sideConfig)
        if next(offspring) == nil then
            print("蜂箱中的蜜蜂已被取出，请放回一只公主蜂和一只雄蜂。")
            print("正在继续育种……")
            goto continue
        end
        print("正在评估基因……")
        for i, bee in pairs(offspring) do
            local _, beeType = utility.getItemName(bee)
            if beeType == "Princess" then
                princess = bee
                princessScore = utility.getGeneticScore(bee, targetGenes, basePrincess.individual.active.species, config.geneWeights)
                princessPureness = utility.getBeePureness(beeName, bee)
                princessSlot = i
                break
            end
        end
        assert(princessSlot, "未找到可配对的公主蜂。")
        for i, bee in pairs(offspring) do
            local _, beeType = utility.getItemName(bee)
            if beeType == "Drone" then
                local droneScore = utility.getGeneticScore(bee, targetGenes, basePrincess.individual.active.species, config.geneWeights)
                local pureness = utility.getBeePureness(beeName, bee)
                local droneTolerance = stabilisingTolerance and getDroneToleranceRank(princess, bee, beeName) or 0
                if droneTolerance > bestDroneTolerance or (droneTolerance == bestDroneTolerance and droneScore > bestDroneScore) then
                    bestDrone = bee
                    bestDroneScore = droneScore
                    bestDroneTolerance = droneTolerance
                    bestDronePureness = pureness
                    bestDroneSlot = i
                end
            end
        end
        assert(bestDroneSlot, "未找到可配对的雄蜂。")

        pairHasMaxTolerance = stabiliseTolerance and countMaxTolerance(princess) == 4 and countMaxTolerance(bestDrone) == 4
        local stillStabilising = stabilisingTolerance and (not pairHasMaxTolerance or princessPureness + bestDronePureness < 4)
        if stabiliseTolerance and (not pairHasMaxTolerance or stillStabilising) then
            toleranceCycles = toleranceCycles + 1
            if toleranceCycles >= config.imprintToleranceCycleLimit then
                print("多轮自交后仍未固定温湿度耐受性，已将本轮后代送回存储箱。")
                preserveOffspring(offspring)
                return false
            end
        end
        if stillStabilising then
            local stockIndex = indexStorage(archiveStorage.size, archiveStorage.slots)
            local stockSlot, stockDrone
            if not utility.isGeneticallyEquivalent(bestDrone, bestDrone, targetGenes, true) then
                stockSlot, stockDrone = utility.findImprintedStockDrone(beeName, sideConfig, targetGenes, basePrincess, stockIndex)
            end
            local droneSide, droneSlot, droneContainer, nextDrone
            if stockSlot then
                droneSide, droneSlot, droneContainer, nextDrone = sideConfig.storage, stockSlot, "storage", stockDrone
            else
                droneSide, droneSlot, droneContainer, nextDrone = chooseToleranceDrone(
                    sideConfig, princess, bestDrone, bestDroneSlot, beeName, stabiliseTolerance, stockIndex)
            end
            missingTolerance = getMissingTolerance(princess, nextDrone)
            if not missingTolerance then
                print("正在选配同种后代，继续固定温湿度耐受性。")
            end
            safeTransfer(droneSide, sideConfig.breeder, 1, droneSlot, droneContainer, "breeder")
            if archiveStorage and droneSide == sideConfig.storage then
                archiveStorage.slots[droneSlot] = transposer.getStackInSlot(sideConfig.storage, droneSlot)
            end
            placeBreedingPrincess(sideConfig, sideConfig.output, princessSlot, "output", missingTolerance)
            archiveStorage = storeStableOffspring(sideConfig, offspring, nil, archiveStorage, excludedDroneSpecies)
            goto continue
        end
        if stabilisingTolerance then
            print("温度和湿度耐受性均已固定为全 5，继续压印其余基因。")
            stabilisingTolerance = false
        end

        local geneticSum = princessScore + bestDroneScore
        print("基因评分：" .. geneticSum .. "/" .. config.targetSum*2)
        if (not stabiliseTolerance or pairHasMaxTolerance) and tostring(geneticSum) == tostring(config.targetSum*2)
            and isMatchingPair(princess, bestDrone, beeName) then
            print("基因压印成功。")
            local storage = cleanImprintStorage(sideConfig, princess, beeName)
            print("正在归档压印后的留种蜂……")
            storeRecoveredBee(sideConfig, princessSlot, princess.size, storage)
            storeRecoveredBee(sideConfig, bestDroneSlot, bestDrone.size, storage)
            print("基因压印蜜蜂已移至存储箱。")
            discardOldImprintDrones(sideConfig, sideConfig.output, princess, beeName, offspring, math.huge)
            storeStableOffspring(sideConfig, offspring, nil, storage, excludedDroneSpecies)
            return true
        end
        imprintCycles = imprintCycles + 1
        if retryOnFailure and imprintCycles >= config.imprintToleranceCycleLimit then
            print("压印已达轮次上限，正在归档本轮后代。")
            preserveOffspring(offspring)
            return false
        end

        if (princessPureness + bestDronePureness) == 4 then
            print("公主蜂和雄蜂均为原品种的纯合子。")
            if utility.hasTargetGenes(princess, bestDrone, targetGenes, stabiliseTolerance) then
                print("现有亲本可繁育出目标基因，继续繁育。")
                missingTolerance = stabiliseTolerance and getMissingTolerance(princess, bestDrone)
                archiveStorage = continueImprinting(sideConfig, princessSlot, bestDroneSlot, offspring, archiveStorage, excludedDroneSpecies, missingTolerance)
            else
                local stockIndex = indexStorage(archiveStorage.size, archiveStorage.slots)
                local nextDroneSlot, nextDrone = utility.findImprintedStockDrone(beeName, sideConfig, targetGenes, basePrincess, stockIndex)
                if nextDroneSlot then
                    print("使用已压印的同种雄蜂配对。")
                else
                    print("现有亲本无法繁育出目标基因，改用模板雄蜂。")
                    nextDroneSlot = size
                    nextDrone = transposer.getStackInSlot(sideConfig.storage, size)
                    if retryOnFailure and (not templateMatches(nextDrone, templateGenes) or nextDrone.size <= 1) then
                        print("模板雄蜂余量不足，已保留本轮后代。")
                        preserveOffspring(offspring)
                        return false
                    end
                    if not templateMatches(nextDrone, templateGenes) or (sameTemplateSpecies and nextDrone.size <= 1) then
                        print("请补充与本轮目标基因相符的已扫描模板雄蜂。")
                        repeat
                            os.sleep(5)
                            nextDrone = transposer.getStackInSlot(sideConfig.storage, size)
                        until templateMatches(nextDrone, templateGenes) and (not sameTemplateSpecies or nextDrone.size > 1)
                    end
                end
                missingTolerance = stabiliseTolerance and getMissingTolerance(princess, nextDrone)
                placeBreedingPrincess(sideConfig, sideConfig.output, princessSlot, "output", missingTolerance)
                safeTransfer(sideConfig.storage, sideConfig.breeder, 1, nextDroneSlot, "storage", "breeder")
                if archiveStorage and nextDroneSlot < archiveStorage.size then
                    archiveStorage.slots[nextDroneSlot] = transposer.getStackInSlot(sideConfig.storage, nextDroneSlot)
                end
                archiveStorage = storeStableOffspring(sideConfig, offspring, nil, archiveStorage, excludedDroneSpecies)
            end

        elseif (princessPureness + bestDronePureness) == 0 then
            print("后代已失去原品种。")
            print("正在查找备用雄蜂……")
            local bestReserveScore, bestReserveSlot, bestReserveDrone = getBestReserve(beeName, sideConfig, targetGenes)
            if bestReserveDrone ~= nil then
                missingTolerance = stabiliseTolerance and getMissingTolerance(princess, bestReserveDrone)
                print("已找到备用雄蜂，基因评分：" .. bestReserveScore .. "/" .. config.targetSum)
                safeTransfer(sideConfig.garbage, sideConfig.breeder, 1, bestReserveSlot, "garbage", "breeder")
                placeBreedingPrincess(sideConfig, sideConfig.output, princessSlot, "output", missingTolerance)
                archiveStorage = storeStableOffspring(sideConfig, offspring, nil, archiveStorage, excludedDroneSpecies)
            else
                print("找不到备用雄蜂，改用原品种的雄蜂。")
                local nextDrone = transposer.getStackInSlot(sideConfig.storage, baseDroneSlot)
                if not nextDrone or (sameTemplateSpecies and baseDroneSlot == size and nextDrone.size <= 1) then
                    if retryOnFailure then
                        preserveOffspring(offspring)
                    else
                        storeStableOffspring(sideConfig, offspring, bestDroneSlot, archiveStorage, excludedDroneSpecies)
                    end
                    print("原品种的雄蜂已用完，程序终止。")
                    return false
                end
                missingTolerance = stabiliseTolerance and getMissingTolerance(princess, nextDrone)
                placeBreedingPrincess(sideConfig, sideConfig.output, princessSlot, "output", missingTolerance)
                safeTransfer(sideConfig.storage, sideConfig.breeder, 1, baseDroneSlot, "storage", "breeder")
                if archiveStorage and baseDroneSlot < archiveStorage.size then
                    archiveStorage.slots[baseDroneSlot] = transposer.getStackInSlot(sideConfig.storage, baseDroneSlot)
                end
                archiveStorage = storeStableOffspring(sideConfig, offspring, nil, archiveStorage, excludedDroneSpecies)
            end
        elseif (princessPureness + bestDronePureness) == 1 then
            print("后代可能失去原品种。")
            missingTolerance = stabiliseTolerance and getMissingTolerance(princess, bestDrone)
            archiveStorage = continueImprinting(sideConfig, princessSlot, bestDroneSlot, offspring, archiveStorage, excludedDroneSpecies, missingTolerance)
        else
            missingTolerance = stabiliseTolerance and getMissingTolerance(princess, bestDrone)
            archiveStorage = continueImprinting(sideConfig, princessSlot, bestDroneSlot, offspring, archiveStorage, excludedDroneSpecies, missingTolerance)
        end
        ::continue::
    end
    return true
end

local function findReserve(sideConfig, minimum, scoreBee)
    local size = transposer.getInventorySize(sideConfig.garbage)
    local inventory = readStorage(sideConfig.garbage, size)
    local bestScore, bestSlot = minimum, nil
    for slot = 1, size do
        local bee = inventory[slot]
        local _, kind = utility.getItemName(bee)
        if kind == "Drone" and bee.individual.active and bee.individual.inactive then
            local score = scoreBee(bee)
            if score > bestScore then
                bestScore, bestSlot = score, slot
            end
        end
    end
    if bestSlot then
        local bee = transposer.getStackInSlot(sideConfig.garbage, bestSlot)
        local _, kind = utility.getItemName(bee)
        if kind == "Drone" and bee.individual.active and bee.individual.inactive and scoreBee(bee) == bestScore then
            return bestScore, bestSlot, bee
        end
        print("选中的备用雄蜂已被移走，正在重新查找……")
        return findReserve(sideConfig, minimum, scoreBee)
    end
    return bestScore
end

getBestReserve = function(beeName, sideConfig, targetGenes)
    return findReserve(sideConfig, -1, function(bee)
        local individual = bee.individual
        local active, inactive = individual.active.species, individual.inactive.species
        if active and active.name == beeName then
            return utility.getGeneticScore(bee, targetGenes, active, config.geneWeights)
        elseif inactive and inactive.name == beeName then
            return utility.getGeneticScore(bee, targetGenes, inactive, config.geneWeights)
        end
        return -1
    end)
end

getBestBreedReserve = function(beeName, sideConfig)
    return findReserve(sideConfig, 0, function(bee)
        return utility.getBeePureness(beeName, bee)
    end)
end

dumpOutput = function(sideConfig, scanCount, additionalSlot)
    for i=1,scanCount do
        safeTransfer(sideConfig.output, sideConfig.garbage, 64, i, "output", "garbage")
    end
    if additionalSlot then
        safeTransfer(sideConfig.output, sideConfig.garbage, 64, additionalSlot, "output", "garbage")
    end
end
function utility.findBeeWithType(targetName, targetType, sideConfig)
    if sideConfig.storage == indexedStorageSide then
        local stock = getStorageIndex(sideConfig)
        for _, slot in ipairs(getBeeSlots(stock, targetName, targetType)) do
            if slot ~= stock.size then
                local bee = readStockBee(sideConfig, slot, targetName, targetType)
                if bee then
                    return slot, bee
                end
            end
        end
        return -1
    end
    local size = transposer.getInventorySize(sideConfig.storage)
    for i=1,size do
        local item = transposer.getStackInSlot(sideConfig.storage,i)
        if item ~= nil then
            local species, type = utility.getItemName(item)
            if type == targetType and species == targetName then
                return i
            end
        end
    end
    return -1
end

--Takes the table from getBeeParents() 
function utility.findPair(pair, sideConfig, preferMaxTolerance)
    local size = transposer.getInventorySize(sideConfig.storage)
    local stock = preferMaxTolerance and transposer.getAllStacks and size <= 108 and readStorage(sideConfig.storage, size)
    local princess1 = nil
    local princess2 = nil
    local drone1 = nil
    local drone2 = nil
    local maxPrincess1, maxPrincess2, maxDrone1, maxDrone2
    local fallbackPrincess, fallbackDrone

    for i=1,size do
        local item
        if stock then
            item = stock[i]
            local name = utility.getItemName(item)
            if name == pair.allele1.name or name == pair.allele2.name then
                item = transposer.getStackInSlot(sideConfig.storage, i)
            end
        else
            item = transposer.getStackInSlot(sideConfig.storage, i)
        end
        if item ~= nil then
            local species, type = utility.getItemName(item)
            local individual = item.individual
            local active = individual and individual.active and individual.active.species
            local uid = active and active.uid
            local first = species == pair.allele1.name and (not uid or not pair.allele1.uid or uid == pair.allele1.uid)
            local second = species == pair.allele2.name and (not uid or not pair.allele2.uid or uid == pair.allele2.uid)
            local fullTolerance = preferMaxTolerance and (first or second) and individual and individual.active and individual.inactive
                and countMaxTolerance(item) == 4
            if fullTolerance then
                if type == "Drone" then
                    if first then maxDrone1 = i end
                    if second then maxDrone2 = i end
                elseif type == "Princess" then
                    if first then maxPrincess1 = i end
                    if second then maxPrincess2 = i end
                end
            end
            if type == "Drone" then
                if first then
                    drone1 = i
                end
                if second then
                    drone2 = i
                end
            end
            if type == "Princess" then
                if first then
                    princess1 = i
                end
                if second then
                    princess2 = i
                end
            end
        end
        if maxPrincess1 and maxDrone2 then return maxPrincess1, maxDrone2 end
        if maxPrincess2 and maxDrone1 then return maxPrincess2, maxDrone1 end
        if not fallbackPrincess then
            if princess1 and drone2 then
                fallbackPrincess, fallbackDrone = princess1, drone2
            elseif princess2 and drone1 then
                fallbackPrincess, fallbackDrone = princess2, drone1
            end
            if fallbackPrincess and not preferMaxTolerance then return fallbackPrincess, fallbackDrone end
        end
    end
    return fallbackPrincess or -1, fallbackDrone or -1
end

function utility.findPairString(bee1, bee2, sideConfig)
    if bee1 == bee2 and sideConfig.storage == indexedStorageSide then
        local stock = getStorageIndex(sideConfig)
        local princess, drone
        for _, slot in ipairs(getBeeSlots(stock, bee1, "Princess")) do
            if readStockBee(sideConfig, slot, bee1, "Princess") then
                princess = slot
                break
            end
        end
        for _, slot in ipairs(getBeeSlots(stock, bee1, "Drone")) do
            if slot ~= stock.size and readStockBee(sideConfig, slot, bee1, "Drone") then
                drone = slot
                break
            end
        end
        return princess or -1, drone or -1
    end
    local size = transposer.getInventorySize(sideConfig.storage)
    local princess1 = nil
    local princess2 = nil
    local drone1 = nil
    local drone2 = nil

    for i=1,size do
        local item = transposer.getStackInSlot(sideConfig.storage,i)
        if item ~= nil then
            local species, type = utility.getItemName(item)
            if type == "Drone" then
                if species == bee1 then
                    drone1 = i
                end
                if species == bee2 then
                    drone2 = i
                end
            end
            if type == "Princess" then
                if species == bee1 then
                    princess1 = i
                end
                if species == bee2 then
                    princess2 = i
                end
            end
        end
        if princess1 and drone2 then
            return table.unpack({princess1, drone2})
        end
        if princess2 and drone1 then
            return table.unpack({princess2, drone1})
        end
    end
    return table.unpack({-1,-1})
end

---get bee name and type from ItemStack; returns (nil, nil) if the item is not a bee
---@param bee ItemStack the bee
---@return string|nil species, string|nil type type could be "Princess", "Drone", or "Queen"
function utility.getItemName(bee)
--TODO: 
    -- it is better to return bee uid, but this breaks info display

    -- not a bee
    if bee == nil or bee.individual == nil then
        return nil, nil
    end

    return bee.individual.displayName, beeTypes[bee.name]
end

function utility.checkPrincess(sideConfig, beeName, speciesUid, targetGenes)
    local function matches(princess)
        return utility.getBeePureness(beeName, princess, speciesUid) == 2
            and (not targetGenes or utility.isGeneticallyEquivalent(princess, princess, targetGenes, false))
    end
    for slot = 3, 9 do
        local item = transposer.getStackInSlot(sideConfig.breeder, slot)
        local species, kind = utility.getItemName(item)
        if kind == "Princess" then
            local individual = item.individual
            if (individual.active and individual.inactive) or (species and species ~= beeName) then
                safeTransfer(sideConfig.breeder, sideConfig.output, 1, slot, "breeder", "output", 1)
                return matches(item), 1
            end
            print("正在扫描公主蜂")
            safeTransfer(sideConfig.breeder, sideConfig.scanner, 1, slot, "breeder", "scanner")
            local princess = waitForScannedBee(sideConfig, 1)
            return matches(princess), 1
        end
    end
    return false
end

local containerNames = {
    ["storage"] = "存储箱",
    ["scanner"] = "扫描仪输入箱",
    ["output"] = "输出箱",
    ["garbage"] = "杂物箱",
    ["apiaryBreaker"] = "蜂箱拆除装置",
    ["acclimatiserBreaker"] = "调整器拆除装置",
}

function utility.getOrCreateSideConfig(reconfigure)
    if not reconfigure and filesystem.exists("/home/sideConfig.lua") then
        local sideConfig = require("sideConfig")
        return sideConfig
    end
    local directionNames = {"下", "上", "北", "南", "西", "东"}
    local directions = {"down","up","north","south","west","east"}
    local newConfig = {}
    local function readDirections(containers)
        local used = {}
        for _, container in ipairs(containers) do
            print(string.format("请输入%s所在方向的编号：", containerNames[container]))
            for i, name in ipairs(directionNames) do
                if not used[i] then
                    print(string.format("%d. %s", i, name))
                end
            end
            while true do
                local answer = assert(io.read(), "输入已结束，未保存配置。")
                local index = tonumber(answer) or indexInTable(directions, answer:lower())
                if index % 1 == 0 and index >= 1 and index <= #directions and not used[index] then
                    newConfig[container], used[index] = index - 1, true
                    break
                end
                print("无法识别输入，请重试。")
            end
        end
    end

    print(reconfigure and "请重新配置容器方向。" or "首次运行，请配置容器方向。")
    print("以下方向均以转运器为基准。")
    readDirections({"storage", "scanner", "output", "garbage"})

    print("请配置红石 I/O 的输出方向。无需使用红石控制时可任选方向。")
    print("以下方向均以红石 I/O 为基准。")
    readDirections({"apiaryBreaker", "acclimatiserBreaker"})

    print("正在创建 sideConfig.lua……")
    local file = filesystem.open("/home/sideConfig.lua", "w")
    file:write("local sideConfig = {\n")
    for container,side in pairs(newConfig) do
        file:write(string.format("[\"%s\"] = %d, \n", container, side))
    end
    file:write("}\n")
    file:write("return sideConfig")
    file:close()
    package.loaded.sideConfig = nil
    print("配置完成。")
    return newConfig
end

function utility.getOrCreateAcclimatiserConfig(reconfigure)
    if not reconfigure and filesystem.exists("/home/acclimatiserConfig.lua") then
        local acclimatiserConfig = require("acclimatiserConfig")
        return acclimatiserConfig
    end
    local newConfig = {}

    print(reconfigure and "请重新配置适应性调整器。" or "首次运行，请配置适应性调整器。")
    print("是否使用适应性调整器调整湿度和温度耐受性？输入 y 确认或 n 取消。")
    local getUseAcclimatiser = function ()
        local answer = nil
        while answer == nil do
            answer = assert(io.read(), "输入已结束，未保存配置。")
            if string.lower(answer) ~= "y" and string.lower(answer) ~= "n" then
                print("输入无效，请输入 y 或 n。")
                answer = nil
            end
        end
        return string.lower(answer) == "y"
    end

    newConfig.useAcclimatiser = getUseAcclimatiser()

    local function getTimeout()
        local answer = nil
        while answer == nil do
            print("请输入适应性调整器的超时秒数：")
            print("超时后将拆除调整器以取回蜜蜂。")
            local input = assert(io.read(), "输入已结束，未保存配置。")
            answer = tonumber(input)
            if not answer or answer % 1 ~= 0 or answer < 0 then
                print("输入无效。")
                answer = nil
            end
        end
        return answer
    end

    newConfig.timeout = getTimeout()

    print("正在创建 acclimatiserConfig.lua……")
    local file = filesystem.open("/home/acclimatiserConfig.lua", "w")
    file:write("local acclimatiserConfig = {\n")
    file:write(string.format("[\"%s\"] = %s, \n", "useAcclimatiser", newConfig.useAcclimatiser))
    file:write(string.format("[\"%s\"] = %d, \n", "timeout", newConfig.timeout))
    file:write("}\n")
    file:write("return acclimatiserConfig")
    file:close()
    package.loaded.acclimatiserConfig = nil
    print("配置完成。")
    return newConfig
end
function utility.isBeeSpeciesBlacklistedInMutatron(beeName)
    local blacklist = {
        ["Leporine"] = true,
        ["Merry"] = true,
        ["Tipsy"] = true,
        ["Tricky"] = true,
        ["Chad"] = true,
        ["Cosmic Neutronium"] = true,
        ["Infinity Catalyst"] = true,
        ["Infinity"] = true,
        ["Americium"] = true,
        ["Europium"] = true,
        ["Kevlar"] = true,
        ["Drake"] = true
    }

    return blacklist[beeName] or false
end

local function findRecoveredQueen(sideConfig, recovery)
    local queenSlot
    local pendingScan = false
    for slot = 1, transposer.getInventorySize(sideConfig.output) do
        local item = transposer.getStackInSlot(sideConfig.output, slot)
        if item then
            local species, beeType = utility.getItemName(item)
            if beeType == "Queen" then
                queenSlot = queenSlot or slot
            elseif (beeType == "Drone" or beeType == "Princess") and (not item.individual.active or not item.individual.inactive) then
                local key = item.name .. (species or "")
                local moved = transposer.transferItem(sideConfig.output, sideConfig.scanner, item.size, slot, 1)
                if moved > 0 then
                    recovery.scans[key] = (recovery.scans[key] or 0) + moved
                end
                pendingScan = true
            else
                if beeType == "Drone" or beeType == "Princess" then
                    local key = item.name .. (species or "")
                    local pending = recovery.scans[key]
                    if pending then
                        recovery.scans[key] = pending > item.size and pending - item.size or nil
                    end
                end
                local keep = beeType == "Princess" or (beeType == "Drone" and not isExcludedDrone(item, recovery.excludedDroneSpecies)
                    and utility.areGenesEqual(item.individual))
                if keep then
                    storeRecoveredBee(sideConfig, slot, item.size, recovery.storage)
                else
                    repeat
                        safeTransfer(sideConfig.output, sideConfig.garbage, item.size, slot, "output", "garbage")
                        item = transposer.getStackInSlot(sideConfig.output, slot)
                    until item == nil
                end
            end
        end
    end
    return queenSlot, pendingScan or next(recovery.scans) ~= nil
end

local function findReturnedPrincess(sideConfig)
    for slot = 1, transposer.getInventorySize(sideConfig.output) do
        local item = transposer.getStackInSlot(sideConfig.output, slot)
        if item and beeTypes[item.name] == "Princess" then
            return slot
        end
    end
end

local function waitForToleranceOutput(sideConfig, recovery, timeout)
    local beeName = recovery and "蜂后" or "公主蜂"
    local elapsedSeconds = 0
    local recoveryDeadline = (timeout or 0) + config.offspringScanTimeout
    local beeWarned, scanWarned = false, false
    while true do
        local slot, pendingScan
        if recovery then
            slot, pendingScan = findRecoveredQueen(sideConfig, recovery)
        else
            slot = findReturnedPrincess(sideConfig)
        end
        if slot and not pendingScan then
            return slot
        end
        if not slot and timeout and elapsedSeconds >= timeout then
            print("等待适应性调整器超时，正在触发拆除装置以取回" .. beeName .. "。")
            component.redstone.setOutput(sideConfig.acclimatiserBreaker, 15)
            os.sleep(config.blockBreakerRedstoneInterval)
            component.redstone.setOutput(sideConfig.acclimatiserBreaker, 0)
            timeout = nil
        end
        if elapsedSeconds >= recoveryDeadline then
            if not slot and not beeWarned then
                print("未收到" .. beeName .. "，请检查拆除装置与输送，并把本轮" .. beeName .. "手动放回输出箱。")
                beeWarned = true
            end
            if pendingScan and not scanWarned then
                print(scanTimeoutMessage)
                print("请将随蜂后回收的蜜蜂扫描后放回输出箱。")
                scanWarned = true
            end
        end
        os.sleep(recoveryPollInterval)
        elapsedSeconds = elapsedSeconds + 1
    end
end

local function runToleranceMachine(sideConfig, acclimatiserConfig, machineSlot, machineName, recovery)
    local pendingSlot = config.slot.scanner.ToBeAcc
    safeTransfer(sideConfig.scanner, sideConfig.scanner, 1, pendingSlot, "ToBeAcc", machineName, machineSlot)
    local slot = waitForToleranceOutput(sideConfig, recovery, acclimatiserConfig.timeout)
    safeTransfer(sideConfig.output, sideConfig.scanner, 1, slot, "output", "ToBeAcc", pendingSlot)
end

adjustStagedPrincess = function(sideConfig, acclimatiserConfig, missingTolerance)
    local slots = config.slot.scanner
    local princess = transposer.getStackInSlot(sideConfig.scanner, slots.ToBeAcc)
    assert(princess and beeTypes[princess.name] == "Princess", "未在待调整槽找到本轮公主蜂。")
    if missingTolerance.temperatureTolerance then
        print("温度耐受性的全 5 基因不足两份，正在将公主蜂送往温度调整器。")
        runToleranceMachine(sideConfig, acclimatiserConfig, slots.TempAcc, "T+-Acc")
    end
    if missingTolerance.humidityTolerance then
        print("湿度耐受性的全 5 基因不足两份，正在将公主蜂送往湿度调整器。")
        runToleranceMachine(sideConfig, acclimatiserConfig, slots.HumAcc, "H+-Acc")
    end
    safeTransfer(sideConfig.scanner, sideConfig.breeder, 1, slots.ToBeAcc, "ToBeAcc", "breeder", 1)
    print("已取回公主蜂并送入蜂箱配对。")
end

local function recoverBlockedQueen(sideConfig, recovery)
    component.redstone.setOutput(sideConfig.apiaryBreaker, 15)
    os.sleep(config.blockBreakerRedstoneInterval)
    component.redstone.setOutput(sideConfig.apiaryBreaker, 0)
    print("蜂后无法繁育，已触发拆除装置，正在取回蜂后……")
    os.sleep(config.blockBreakerRedstoneInterval)
    return waitForToleranceOutput(sideConfig, recovery)
end

local function adjustQueenOnce(sideConfig, acclimatiserConfig, recovery)
    local pendingSlot = config.slot.scanner.ToBeAcc
    local queenSlot = recoverBlockedQueen(sideConfig, recovery)
    safeTransfer(sideConfig.output, sideConfig.scanner, 1, queenSlot, "output", "ToBeAcc", pendingSlot)

    -- The hive reports whether it can breed, without distinguishing which climate trait blocks it.
    local slots = config.slot.scanner
    runToleranceMachine(sideConfig, acclimatiserConfig, slots.TempAcc, "T+-Acc", recovery)
    runToleranceMachine(sideConfig, acclimatiserConfig, slots.HumAcc, "H+-Acc", recovery)
    local _, pendingScan = findRecoveredQueen(sideConfig, recovery)
    local deadline = computer.uptime() + config.offspringScanTimeout
    local warned = false
    while pendingScan do
        if not warned and computer.uptime() >= deadline then
            print(scanTimeoutMessage)
            print("正在等待随蜂后回收的蜜蜂完成扫描。")
            warned = true
        end
        os.sleep(recoveryPollInterval)
        _, pendingScan = findRecoveredQueen(sideConfig, recovery)
    end
    safeTransfer(sideConfig.scanner, sideConfig.breeder, 1, pendingSlot, "scanner", "breeder")
    print("调整后的蜂后已移至蜂箱。")
end

function utility.adjustToleranceIfNeeded(breeder, sideConfig, acclimatiserConfig, excludedDroneSpecies, archiveStorage, imprintBlockedQueen)
    if not IsBeeCycleStarted(sideConfig) or breeder.canBreed() then
        return
    end
    -- canBreed() can return false because the queen just finished her cycle.
    if cycleIsDone(sideConfig) or not IsBeeCycleStarted(sideConfig) then
        return
    end
    local recovery = {scans = {}, excludedDroneSpecies = excludedDroneSpecies, storage = archiveStorage}
    local limit = config.queenToleranceAdjustmentLimit or 3
    local attempts = 1
    adjustQueenOnce(sideConfig, acclimatiserConfig, recovery)
    local waitingForPlayer = false
    local warned = false
    while true do
        local done, hadProducts, blocked = cycleIsDone(sideConfig, true)
        if done or (not hadProducts and IsBeeCycleStarted(sideConfig) and breeder.canBreed()) then
            break
        end
        if blocked and not warned then
            print(breederOutputBlocked)
        end
        warned = blocked
        if not hadProducts and not waitingForPlayer then
            -- A fast cycle can finish during the canBreed() call above.
            if cycleIsDone(sideConfig) then
                break
            end
            if IsBeeCycleStarted(sideConfig) then
                if attempts < limit then
                    attempts = attempts + 1
                    adjustQueenOnce(sideConfig, acclimatiserConfig, recovery)
                elseif imprintBlockedQueen then
                    imprintBlockedQueen = false
                    local queenSlot = recoverBlockedQueen(sideConfig, recovery)
                    print("蜂后达到耐受性调整上限，正在尝试工业压印。")
                    if utility.forceImprintIfNeeded(sideConfig.output, queenSlot, sideConfig, true) then
                        print("蜂后在压印时死亡，可以重新诱变。")
                        return false, "retry"
                    end
                    safeTransfer(sideConfig.output, sideConfig.breeder, 1, queenSlot, "output", "breeder", 1)
                    print("压印后的蜂后已移回蜂箱。")
                else
                    print("蜂后经过 " .. attempts .. " 轮耐受性调整后仍无法繁育。")
                    print("正在等待人工处理。请检查温湿度、所需花卉等繁育条件，并将蜂后留在蜂箱内。恢复繁育后将自动继续。")
                    waitingForPlayer = true
                end
            end
        end
        os.sleep(1)
    end
    return true
end

---check if we should imprint the bee immediately.
---assumes bee in the side#slot. if success, the bee will still be in side#slot. otherwise waste in garbage.
---@param containerSide integer container side
---@param containerSlot integer slot number
---@param sideConfig table sideConfig object
---@param force boolean? Whether to imprint regardless of genes.
---@return boolean killed true if the bee killed by imprinter
function utility.forceImprintIfNeeded(containerSide, containerSlot, sideConfig, force)
    safeTransfer(containerSide, sideConfig.scanner, 64, containerSlot, "output", "cache", config.slot.scanner.cache)
    while (transposer.getStackInSlot(sideConfig.scanner, config.slot.scanner.cache) == nil) do
        os.sleep(1)
    end
    local bee = transposer.getStackInSlot(sideConfig.scanner, config.slot.scanner.cache)

    if bee.individual ~= nil and bee.individual.active == nil then
        print("蜜蜂尚未扫描，正在送往扫描仪。")
        safeTransfer(sideConfig.scanner, sideConfig.scanner, 64, config.slot.scanner.cache, "cache", "scanner", 1)
        waitForScannedBee(sideConfig, 1)
        safeTransfer(sideConfig.output, sideConfig.scanner, 64, 1, "output", "cache", config.slot.scanner.cache)
    end
    bee = transposer.getStackInSlot(sideConfig.scanner, config.slot.scanner.cache)

    local shouldImprint = force or utility.hasForcedImprintGenes(bee)
    -- no need to imprint
    if not shouldImprint then
        safeTransfer(sideConfig.scanner, containerSide, 1, config.slot.scanner.cache, "scanner", "output", containerSlot)
        return false
    end

    print(force and "正在强制压印诱变产出的公主蜂……" or "检测到需强制压印的基因，正在压印……")

    print("正在将蜜蜂送往压印机。")
    local expectedName = bee.name
    waitForImprinterSlot(sideConfig)
    safeTransfer(sideConfig.scanner, sideConfig.scanner, 64, config.slot.scanner.cache, "cache", "imprinter", config.slot.scanner.Imprinter)
    bee = waitForMachineOutput(sideConfig, config.slot.output.imprinted, "工业压印机", expectedName, 1)
    if bee.name == "gendustry:Waste" then
        print("蜜蜂在压印时死亡。")
        -- move waste to garbage
        safeTransfer(sideConfig.output, sideConfig.garbage, 64, config.slot.output.imprinted, "output", "garbage")
        return true
    end
    
    -- bee still alive, move it back to initial place
    safeTransfer(sideConfig.output, containerSide, 1, config.slot.output.imprinted, "output", "output", containerSlot)
    return false
end

--- Check if the bee has some genes that should be erased/imprinted forcibly
---@param bee table bee itemstack
---@return boolean hasForcedImprintGenes true if the bee has some genes that should be erased/imprinted forcibly
function utility.hasForcedImprintGenes(bee)
    if not bee or not bee.individual or not bee.individual.active then
        return false
    end

    for geneName, forcedMap in pairs(config.forceImprintGenes) do
        local currentVal
        -- species need special treatment
        if geneName == "species" then
            currentVal = (bee.individual.active.species or {}).uid
        else
            currentVal = bee.individual.active[geneName]
        end

        if currentVal and forcedMap[currentVal] then
            return true
        end

        currentVal = bee.individual.inactive[geneName]
        if currentVal and forcedMap[currentVal] then
            return true
        end
    end

    return false
end

safeTransfer = function(sideIn, sideOut, amount, slot, sideInName, sideOutName, slotOut, noWarn)
    local remaining = amount
    local warned = false
    while remaining > 0 do
        local moved = transferItem(sideIn, sideOut, remaining, slot, slotOut)
        remaining = remaining - moved
        if remaining == 0 or not transposer.getStackInSlot(sideIn, slot) then
            return
        end
        if moved == 0 then
            if not warned and not noWarn then
                print("转移物品失败，是不是箱子满了或者有杂物没拿出来")
                print(string.format("无法完成从 %s 到 %s 的转运，请检查目标容器和槽位。", sideInName, sideOutName))
                warned = true
            end
            os.sleep(recoveryPollInterval)
        end
    end
end

indexInTable = function(tbl, target)
    for i,value in pairs(tbl) do
        if value == target then
            return i
        end
    end
    return 0
end

cycleIsDone = function(sideConfig, clearProducts)
    local productSlots
    for slot = 3, 9 do
        local item = transposer.getStackInSlot(sideConfig.breeder, slot)
        if item then
            local kind = beeTypes[item.name]
            if kind == "Princess" then
                return true
            elseif clearProducts and not kind then
                productSlots = productSlots or {}
                productSlots[#productSlots + 1] = slot
            end
        end
    end
    if productSlots then
        local blocked = false
        for _, slot in ipairs(productSlots) do
            local item = transposer.getStackInSlot(sideConfig.breeder, slot)
            if item and not beeTypes[item.name] then
                local moved = transferItem(sideConfig.breeder, sideConfig.garbage, item.size, slot)
                blocked = moved < item.size or blocked
            end
        end
        return false, true, blocked
    end
    return false
end

IsBeeCycleStarted = function(sideConfig)
    local item = transposer.getStackInSlot(sideConfig.breeder, 1)
    if item ~= nil then
        local _,type = utility.getItemName(item)
        if type == "Queen" then
            return true
        end
    end

    return false
end

return utility
