local component = require("component")
local computer = require("computer")
local filesystem = require("filesystem")
local robot = require("robot")
local invControl = component.isAvailable("inventory_controller") and component.inventory_controller

local robotUtil = {port = 3000, computerPort = 3001}
local settings = {}
local configPath = "/home/robotConfig.lua"
if filesystem.exists(configPath) then
    local loadConfig = assert(loadfile(configPath))
    settings = loadConfig()
    assert(type(settings) == "table", "机器人配置必须返回一个表。")
end

-- Forestry climate categories and Forge biome tags are checked separately.
local profiles = {
    {key = "glacier", name = "冰川 Glacier（冰冷 / 干燥）（第 115、264 页）", aliases = {"glacier"},
        tags = {"snowy", "hills", "cold", "dead"}, temperature = "icy", humidity = "arid"},
    {key = "iceMountains", name = "冰山 Ice Mountains（冰冷 / 普通）（第 148、237 页）", aliases = {"ice mountains"},
        tags = {"mountain", "snowy", "cold"}, temperature = "icy", humidity = "normal", legacySlot = 4},
    {key = "extremeHills", name = "峭壁 Extreme Hills（寒冷 / 普通）（第 103、147 页）", aliases = {"extreme hills"},
        tags = {"mountain", "hills"}, temperature = "cold", humidity = "normal"},
    {key = "thicket", name = "灌木丛 Thicket（普通 / 干燥）（第 64、180 页）", aliases = {"thicket"},
        tags = {"plains", "forest", "dry", "dead", "dense"}, temperature = "normal", humidity = "arid"},
    {key = "orchard", name = "果园 Orchard（普通 / 普通）（第 54、174 页）", aliases = {"orchard"},
        tags = {"forest", "plains", "lush", "sparse"}, temperature = "normal", humidity = "normal"},
    {key = "mysticGrove", name = "神秘树林 Mystic Grove（普通 / 潮湿）（第 51、387 页）", aliases = {"mystic grove"},
        tags = {"magical", "forest", "lush", "wet"}, temperature = "normal", humidity = "damp"},
    {key = "crag", name = "峭壁 Crag（温暖 / 干燥）（第 154、282、352 页）", aliases = {"crag"},
        tags = {"wasteland", "mountain", "spooky", "dead", "dry"}, temperature = "warm", humidity = "arid"},
    {key = "jungleEdge", name = "丛林边缘 JungleEdge（温暖 / 普通）（第 22 页）", aliases = {"jungleedge", "jungle edge"},
        tags = {"hot", "wet", "jungle", "forest"}, temperature = "warm", humidity = "normal", legacySlot = 2},
    {key = "jungleHills", name = "丛林丘陵 JungleHills（温暖 / 潮湿）（第 106 页）", aliases = {"junglehills", "jungle hills"},
        tags = {"jungle", "hills", "hot", "wet", "dense"}, temperature = "warm", humidity = "damp", legacySlot = 5},
    {key = "savanna", name = "热带草原 Savanna（炎热 / 干燥）（第 162 页）", aliases = {"savanna"},
        tags = {"plains", "hot", "savanna", "sparse"}, temperature = "hot", humidity = "arid", legacySlot = 1},
    {key = "lushDesert", name = "繁茂沙漠 Lush Desert（炎热 / 普通）（第 218 页）", aliases = {"lush desert"},
        tags = {"sandy", "savanna", "dry", "lush", "hot"}, temperature = "hot", humidity = "normal"},
    {key = "bambooForest", name = "竹林 Bamboo Forest（炎热 / 潮湿）（第 33 页）", aliases = {"bamboo forest"},
        tags = {"jungle", "forest", "dense", "lush"}, temperature = "hot", humidity = "damp"},
    {key = "undergarden", name = "Undergarden（地狱 / 干燥）（第 360 页）", aliases = {"undergarden"},
        tags = {"nether", "jungle", "spooky"}, temperature = "hellish", humidity = "arid"},
    {key = "magicalForest", name = "魔法森林 Magical Forest（指定群系 ID 192）（第 31、383 页）", aliases = {"magical forest"},
        tags = {"magical"}, legacySlot = 3},
}
local bindingsPath = "/home/robotBiomes.lua"
local bindings
local function reloadBindings()
    bindings = filesystem.exists(bindingsPath) and assert(loadfile(bindingsPath))() or nil
end
reloadBindings()

local function boundBrew(profile)
    if not bindings or not bindings.slots then
        return
    end
    local brew = bindings.slots[profile.key]
    if brew then
        return brew
    end
    local legacy = profile.legacySlot and bindings.slots[profile.legacySlot]
    if legacy and (legacy.profile == profile.key or (not legacy.profile and profile.key ~= "jungleHills")) then
        return legacy
    end
end

local sampleSlot = 1

local function storeBrewSample(database, previous)
    if previous and invControl.compareToDatabase then
        local ok, same = pcall(invControl.compareToDatabase, sampleSlot, database.address, previous.slot, true)
        if ok and same and database.computeHash(previous.slot) == previous.hash then
            return previous
        end
    end

    local slot = 1
    while true do
        local readable, entry, reason = pcall(database.get, slot)
        if not readable or (not entry and reason) then
            return nil, "数据库没有可用空槽，无法录入样本。"
        end
        if not entry then
            -- storeInternal returns false when the destination was empty.
            local stored, overwritten = pcall(invControl.storeInternal, sampleSlot, database.address, slot)
            if not stored then
                return nil, "无法把背包中的药水保存到数据库：" .. tostring(overwritten)
            end
            local sample = database.get(slot)
            local hash = sample and database.computeHash(slot)
            if sample and sample.name == "witchery:brewbottle" and type(sample.label) == "string" and hash then
                return {slot = slot, label = sample.label, hash = hash}
            end
            return nil, "数据库未能读取刚录入的药水。"
        end
        slot = slot + 1
    end
end

function robotUtil.configure()
    print("启用机器人 AE 取货和常用群系药水配置？输入 y 启用，n 关闭，直接回车保留现有设置。")
    local answer = io.read()
    if answer ~= "y" and answer ~= "n" then
        return
    end
    local configured = {useME = answer == "y", slots = {}}
    if configured.useME then
        if not component.isAvailable("upgrade_me") then
            print("未检测到 ME 升级，已保留现有设置。")
            return
        end
        if component.isAvailable("database") and invControl and invControl.storeInternal then
            local database = component.database
            for _, profile in ipairs(profiles) do
                local existing = boundBrew(profile)
                print("请将 " .. profile.name .. " 的喷溅版季节变迁之酿放入机器人背包第 1 槽。")
                print("输入 y 录入样本。药水会留在背包，可取回后再换下一瓶。")
                if existing then
                    print("直接回车保留原绑定，输入 - 清除。")
                else
                    print("直接回车跳过。")
                end
                while true do
                    local entry = io.read()
                    if not entry then return end
                    if entry == "" then
                        configured.slots[profile.key] = existing
                        break
                    elseif entry == "-" then
                        break
                    end
                    if entry == "y" then
                        local sample = invControl.getStackInInternalSlot(sampleSlot)
                        if sample and sample.name == "witchery:brewbottle" then
                            print("样本：" .. tostring(sample.label) .. "。确认它是该群系的喷溅药水？输入 y 确认。")
                            local confirmed = io.read()
                            if not confirmed then return end
                            if confirmed == "y" then
                                local brew, reason = storeBrewSample(database, existing)
                                if brew then
                                    configured.slots[profile.key] = brew
                                    print("已录入样本，请取回药水。")
                                    break
                                end
                                print(reason)
                            end
                        else
                            print("机器人背包第 1 槽没有 Witchery 药水，请放入样本后重试。")
                        end
                    else
                        print("请输入 y 录入，或直接回车。")
                    end
                end
            end
        else
            print("录入药水需要数据库升级及支持样本复制的物品栏控制器，仍可启用 AE 基底取货。")
            for _, profile in ipairs(profiles) do
                configured.slots[profile.key] = boundBrew(profile)
            end
        end
    end
    local serialization = require("serialization")
    local file = assert(io.open(bindingsPath, "w"))
    assert(file:write("return " .. serialization.serialize(configured)))
    file:close()
    bindings = configured
    print("机器人 AE 设置已保存。")
end

local temperatures = {icy = 1, cold = 2, normal = 3, warm = 4, hot = 5, hellish = 6,
    ["冰冷"] = 1, ["寒冷"] = 2, ["普通"] = 3, ["温暖"] = 4, ["炎热"] = 5, ["地狱"] = 6}
local humidities = {arid = 1, normal = 2, damp = 3, ["干燥"] = 1, ["普通"] = 2, ["潮湿"] = 3}

local function climateCondition(condition)
    local text = condition:lower():gsub("%.$", "")
    local name = text:match("^occurs within an? (.+) biome$") or text:match("^该突变只可能在(.+)生物群系中发生。$")
    if name then
        local tags = {["森林"]="forest", ["平原"]="plains", ["丛林"]="jungle", ["山地"]="mountain",
            ["寒冷"]="cold", ["炎热"]="hot", ["魔法"]="magical", ["积雪"]="snowy", ["地狱"]="nether",
            ["下界"]="nether", ["丘陵"]="hills", ["山脉"]="mountain", ["阴森"]="spooky"}
        return "tags", tags[name] or name
    end
    name = text:match("^required biome:? (.+)$") or text:match("^requires biome:? (.+)$")
        or text:match("^requires the (.+) biome$")
        or text:match("^所需生物群系[：:%s]*(.+)$")
        or text:match("^需要的生物群系[：:%s]*(.+)$")
    if name then
        return "aliases", name:match("^%s*(.-)%s*$")
    end
    local low, high = text:match("^requires temperature between (.+) and (.+)$")
    if not low then
        low, high = text:match("^该突变会在温度处于(.+)和(.+)之间时发生。$")
    end
    low = low or text:match("^requires (.+) temperature$") or text:match("^该突变仅在温度为(.+)时发生。$")
    if low then
        return "temperature", temperatures[low], temperatures[high or low]
    end
    low, high = text:match("^requires humidity between (.+) and (.+)$")
    if not low then
        low, high = text:match("^该突变会在湿度处于(.+)和(.+)之间时发生。$")
    end
    low = low or text:match("^requires (.+) humidity$") or text:match("^该突变仅在湿度为(.+)时发生。$")
    if low then
        return "humidity", humidities[low], humidities[high or low]
    end
end

local function readBrewSample(database, entry, label, hash)
    if type(entry) ~= "number" or entry < 1 or entry % 1 ~= 0 then return end
    local ok, sample = pcall(function()
        local item = database.get(entry)
        if item and item.name == "witchery:brewbottle"
            and ((hash and database.computeHash(entry) == hash) or (not hash and item.label == label)) then
            return item
        end
    end)
    if ok then return sample end
end

local lastAppliedProfile

local function chooseBrew(conditions, reuseClimate)
    local matches = {}
    for _, condition in ipairs(conditions) do
        local key, value, maximum = climateCondition(condition)
        if key then
            if not value or (type(value) == "number" and not maximum) then
                return nil, nil, "无法识别群系条件：" .. condition
            end
            matches[#matches + 1] = {key, value, condition, maximum}
        end
    end
    if #matches == 0 then return end
    local candidates, invalid = {}, {}
    local database = component.isAvailable("database") and component.database
    local function matchingConditions(profile)
        local fits = true
        for _, match in ipairs(matches) do
            local property = profile[match[1]]
            local found = property == match[2]
            if match[4] then
                local scale = match[1] == "temperature" and temperatures or humidities
                local level = scale[property]
                found = level and level >= match[2] and level <= match[4]
            elseif type(property) == "table" then
                for _, value in ipairs(property) do
                    if value == match[2] then found = true end
                end
            end
            if not found then fits = false; break end
        end
        if fits then
            local covered = {}
            for _, match in ipairs(matches) do
                covered[#covered + 1] = match[3]
            end
            return table.concat(covered, "\n")
        end
    end
    local reused = reuseClimate and lastAppliedProfile and matchingConditions(lastAppliedProfile)
    if reused then return nil, reused, nil, lastAppliedProfile end
    for _, profile in ipairs(profiles) do
        local covered = matchingConditions(profile)
        if covered then
            local brew = boundBrew(profile)
            if brew and (not database or readBrewSample(database, brew.slot, brew.label, brew.hash)) then
                return brew, covered, nil, profile
            end
            if brew then
                invalid[#invalid + 1] = profile.name .. "（数据库槽 " .. tostring(brew.slot) .. "）"
            else
                candidates[#candidates + 1] = profile.aliases[1]
            end
        end
    end
    if #invalid > 0 then
        return nil, nil, "以下群系药水的数据库样本与绑定不符，请运行 robot --configure 检查："
            .. table.concat(invalid, "、")
    elseif #candidates > 0 then
        return nil, nil, "机器人尚未绑定可用群系药水（" .. table.concat(candidates, "、")
            .. "）。请运行 robot --configure 将样本录入数据库。"
    end
    return nil, nil, "现有群系药水无法同时满足本路线的群系条件。"
end

local atHome = true
local toolSlotReady = true
local craftTimeout = 90
local borrowed = {}
local placedFoundation

function robotUtil.check()
    lastAppliedProfile = nil
    print("正在回报状态。")
    return true, "inspect", true
end

-- GTNH 2.9.0: GTBeeDefinition (5.09.54.265) and BeeMutation (Magic Bees 2.10.13).
-- Forestry exposes the label of one registered stack, so use the recipe's ore key.
local foundationOreNames = {
    stickyresin = "logRubber",
    coal = "blockCoal",
    apatite = "blockApatite",
    redstone = "blockRedstone",
    lapis = "blockLapis",
    ruby = "blockRuby",
    redgarnet = "blockGarnetRed",
    yellowgarnet = "blockGarnetYellow",
    firestone = "blockFirestone",
    prismatic = "blockPrismarine",
    copper = "blockCopper",
    tin = "blockTin",
    lead = "blockLead",
    iron = "blockIron",
    nickel = "blockNickel",
    zinc = "blockZinc",
    silver = "blockSilver",
    cryolite = "blockCryolite",
    gold = "blockGold",
    arsenic = "blockArsenic",
    aluminium = "blockAluminium",
    platinum = "blockPlatinum",
    salt = "blockSalt",
    lithium = "frameGtLithium",
    electrotine = "blockElectrotine",
    lapotron = "blockLapis",
    redalloy = "blockRedAlloy",
    redstonealloy = "blockRedstoneAlloy",
    conductiveiron = "blockConductiveIron",
    energeticalloy = "blockEnergeticAlloy",
    vibrantalloy = "blockVibrantAlloy",
    electricalsteel = "blockElectricalSteel",
    darksteel = "blockDarkSteel",
    pulsatingiron = "blockPulsatingIron",
    stainlesssteel = "blockStainlessSteel",
    enderium = "blockEnderium",
    thaumiumdust = "blockThaumium",
    amber = "blockAmber",
    shadowmetal = "blockShadow",
    urghast = "blockThaumium",
    endium = "blockHeeEndium",
    manasteel = "blockManasteel",
    mmm = "blockManaDiamond",
    elven = "blockElvenElementium",
    elvenelementium = "blockElvenElementium",
    terrasteel = "blockTerrasteel",
    gaiaspirit = "frameGtGaiaSpirit",
    windy = "treeLeaves",
    cuprum = "blockCopper",
    stannum = "blockTin",
    plumbum = "blockLead",
    argentum = "blockSilver",
    aluminum = "blockAluminum",
    ardite = "blockArdite",
    manyullyn = "blockManyullyn",
    diamandi = "blockDiamond",
    esmeraldi = "blockEmerald",
    apatine = "blockApatite",
    fluxed = "blockElectrumFlux",
    bronzed = "blockBronze",
    electrum = "blockElectrum",
    invar = "blockInvar",
    endearing = "blockEnderium",
    signalus = "blockSignalum",
    lumius = "blockLumium",
}

local function foundationOreName(beeName, block, conditions)
    local configured = (settings.foundationOreNames or {})[block]
    if configured then return configured end
    local name = beeName:lower():gsub("[%s%-]", "")
    local last = conditions[#conditions]
    local first, second
    if type(last) == "string" then
        first, second = last:match("^foundationParents:([^\n]+)\n([^\n]+)$")
    end
    if name == "indium" then
        if first == "Osmium" then first, second = second, first end
        if second == "Osmium" then
            if first == "Lead" then return "blockIndium" end
            if first == "Silver" then return "blockArcanite" end
        end
    elseif name == "diamond" then
        if first == "Coal" or second == "Coal" then return "blockDiamond" end
    elseif name == "emerald" then
        if (first == "Diamond" and (second == "Olivine" or second == "Peridot"))
            or (second == "Diamond" and (first == "Olivine" or first == "Peridot")) then
            return "blockEmerald"
        end
    else
        return foundationOreNames[name]
    end
end

local function matchesFoundation(item, block, oreName)
    if not item then return false end
    if not oreName then return item.label == block end
    for _, name in pairs(item.oreNames or {}) do
        if name == oreName then return true end
    end
    return false
end

local function selectBlock(block, oreName)
    for slot = 1, robot.inventorySize() do
        local item = invControl.getStackInInternalSlot(slot)
        if matchesFoundation(item, block, oreName) then
            return slot
        end
    end
end

local function emptySlot()
    for slot = 1, robot.inventorySize() do
        if robot.count(slot) == 0 then
            return slot
        end
    end
end

local function findCraftable(me, sample)
    -- Descriptors with a hidden tag cannot distinguish brews with different targets.
    if sample.hasTag and not sample.tag then
        return nil, "无法核对带 NBT 的配方。请先备货，或启用 OC 的物品 NBT 读取。"
    end
    local matched
    for _, recipe in ipairs(me.getCraftables({name = sample.name, damage = sample.damage})) do
        local output = recipe.getStack()
        if output and output.name == sample.name and output.damage == sample.damage
            and (output.hasTag == true) == (sample.hasTag == true) and output.tag == sample.tag then
            if matched then
                return nil, "AE 中有多个匹配的合成结果，请检查样板。"
            end
            matched = recipe
        end
    end
    return matched, "AE 中没有匹配数据库样本的合成结果。"
end

local function takeCraftedItem(recipe, requestItem, slot, label, deadline)
    if computer.uptime() >= deadline then
        return nil, "等待 AE 取货超时。"
    end
    print("正在向 AE 下单：" .. label)
    local job = recipe.request(1)
    if not job then
        return nil, "AE 未接受合成请求。"
    end
    while computer.uptime() < deadline do
        if job.hasFailed() or job.isCanceled() then
            return nil, "AE 合成任务失败或已取消。"
        end
        if job.isDone() and requestItem() == 1 then
            return slot
        end
        os.sleep(1)
    end
    return nil, "等待 AE 合成超时，请检查合成 CPU 和材料。"
end

local function getME()
    if component.isAvailable("upgrade_me") then
        local me = component.upgrade_me
        if me.requestItems and me.isLinked and me.isLinked() then
            return me
        end
    end
    return nil, "AE 取货需要已连接的 ME 升级。"
end

local function sameItem(item, expected)
    return type(item) == "table" and expected and item.name == expected.name and item.damage == expected.damage
        and item.label == expected.label and item.hasTag == expected.hasTag and item.tag == expected.tag
end

local function reduceBorrowed(slot, amount)
    local loan = borrowed[slot]
    loan.count = loan.count - amount
    if loan.count <= 0 then borrowed[slot] = nil end
end

local function returnSlot(me, slot)
    local loan = borrowed[slot]
    if not sameItem(invControl.getStackInInternalSlot(slot), loan.item) or robot.count(slot) < loan.count then
        return false
    end
    robot.select(slot)
    local sent = me.sendItems(loan.count)
    if type(sent) == "number" and sent > 0 then reduceBorrowed(slot, sent) end
    return not borrowed[slot]
end

local function recoverFoundation()
    local expected = placedFoundation
    if not robot.detect() then
        placedFoundation = nil
        return true, nil, "前方的 AE 基底已不在原位，请检查基底去向。"
    end
    local empty = emptySlot()
    if not empty then
        return false, nil, "机器人背包没有空槽回收基底。"
    end
    local before = {}
    for slot = 1, robot.inventorySize() do
        if sameItem(invControl.getStackInInternalSlot(slot), expected) then
            before[slot] = robot.count(slot)
        end
    end
    robot.select(empty)
    local broken, reason = robot.swing()
    if not broken or robot.detect() then
        return false, nil, "无法回收前方的 AE 基底：" .. tostring(reason)
    end
    placedFoundation = nil
    for slot = 1, robot.inventorySize() do
        local loan = borrowed[slot]
        if (not loan or sameItem(loan.item, expected)) and robot.count(slot) > (before[slot] or 0)
            and sameItem(invControl.getStackInInternalSlot(slot), expected) then
            if loan then
                loan.count = loan.count + 1
            else
                borrowed[slot] = {item = expected, count = 1}
            end
            return true, slot
        end
    end
    return true, nil, "已移除基底，但未拾取到原物品。请检查金刚杵的掉落模式及地面掉落物。"
end

function robotUtil.returnSupplies()
    if not placedFoundation and not next(borrowed) then return true end
    if not atHome or not toolSlotReady then
        return false, "机器人未复位或挖掘工具尚未恢复，请手动回收 AE 物品。"
    end
    local me = getME()
    if not me or not me.sendItems then
        return false, "无法归还 AE 物品，请检查 ME 升级及子网连接。"
    end
    local complete = true
    for slot in pairs(borrowed) do
        if not returnSlot(me, slot) then complete = false end
    end
    if placedFoundation then
        local recovered, slot, reason = recoverFoundation()
        if not recovered or reason then return false, reason end
        if not returnSlot(me, slot) then complete = false end
    end
    if not complete then
        return false, "部分物品未能归还 AE，请检查子网存储空间和机器人背包。"
    end
    print("已将基底和未使用的物品归还 AE。")
    return true
end

local function findMEBlocks(me, label, oreName)
    local matches, hasOreNames = {}, false
    -- The ME filter compares whole fields and cannot test membership in oreNames.
    local filter = oreName and {hasTag = false} or {label = label}
    for _, candidate in ipairs(me.getItemsInNetwork(filter)) do
        hasOreNames = hasOreNames or type(candidate.oreNames) == "table"
        if matchesFoundation(candidate, label, oreName) and type(candidate.name) == "string"
            and type(candidate.damage) == "number" and candidate.hasTag == false
            and type(candidate.size) == "number" and candidate.size > 0 then
            local first = matches[1]
            if not oreName and first and (first.name ~= candidate.name or first.damage ~= candidate.damage) then
                return nil, "manual", "AE 中有多种同名基底，请将正确的方块放入机器人背包：" .. label
            end
            matches[#matches + 1] = candidate
        end
    end
    if #matches == 0 then
        local required = oreName and (label .. "（" .. oreName .. "）") or label
        if oreName and not hasOreNames then
            return nil, "missing", "AE 未返回匹配的矿物词典数据，请检查子网库存和 OC 的 insertIdsInConverters 设置：" .. required
        end
        return nil, "missing", "请手动制造基底并放入 AE：" .. required
    end
    return matches, "ready"
end

local function takeBlockFromME(label, oreName)
    local me, reason = getME()
    if not me then
        return nil, reason
    end
    local matches, status, why = findMEBlocks(me, label, oreName)
    if not matches then
        return nil, why, status
    end
    local slot = emptySlot()
    if not slot then
        return nil, "机器人背包没有空槽。"
    end
    robot.select(slot)
    for _, item in ipairs(matches) do
        if me.requestItems({name = item.name, damage = item.damage, size = 1}) == 1 then
            borrowed[slot] = {item = invControl.getStackInInternalSlot(slot) or item, count = 1}
            return slot
        end
    end
    return nil, "AE 库存已变化，未能取到基底：" .. label, "missing"
end

local function takeBrewFromME(entry, expectedLabel, deadline, expectedHash, forPlayer)
    if type(entry) ~= "number" or entry < 1 or entry % 1 ~= 0 then
        return nil, "请配置有效的数据库样本槽号。"
    end
    if not component.isAvailable("database") then
        return nil, "按样本取用药水需要数据库升级。"
    end
    local me, reason = getME()
    if not me then
        return nil, reason
    end
    local database = component.database
    local sample = readBrewSample(database, entry, expectedLabel, expectedHash)
    if not sample then
        return nil, "数据库槽中的物品与配置不符。"
    end
    if not forPlayer then
        for slot, loan in pairs(borrowed) do
            if loan.brewEntry == entry and sameItem(invControl.getStackInInternalSlot(slot), sample) then
                return slot
            end
        end
    end
    local slot = emptySlot()
    if not slot then
        return nil, "机器人背包没有空槽。"
    end
    robot.select(slot)
    local function requestItem()
        local moved = me.requestItems(database.address, entry, 1)
        if moved == 1 and not forPlayer then
            borrowed[slot] = {item = sample, count = 1, brewEntry = entry}
        end
        return moved
    end
    if requestItem() == 1 then
        return slot
    end
    if not me.getCraftables then
        return nil, "当前 ME 升级未提供合成查询，请先备货。"
    end
    local recipe, why = findCraftable(me, sample)
    if not recipe then
        return nil, why
    end
    return takeCraftedItem(recipe, requestItem, slot, sample.label, deadline)
end

function robotUtil.brewOptions(temperature, humidity)
    reloadBindings()
    if not invControl or not component.isAvailable("database") then
        return false, "", 0, "取用药水需要物品栏控制器及数据库升级。"
    end
    local me, reason = getME()
    if not me then return false, "", 0, reason end
    local choices = {}
    for _, profile in ipairs(profiles) do
        if temperatures[profile.temperature] == temperature and humidities[profile.humidity] == humidity and boundBrew(profile) then
            choices[#choices + 1] = profile.key .. "\t" .. profile.name
        end
    end
    local free = 0
    for slot = 1, robot.inventorySize() do
        if robot.count(slot) == 0 then free = free + 1 end
    end
    return true, table.concat(choices, "\n"), free
end

function robotUtil.brew(key)
    reloadBindings()
    for _, profile in ipairs(profiles) do
        if profile.key == key then
            local binding = boundBrew(profile)
            if not binding then return false, "没有该群系的药水样本。" end
            local slot, failure = takeBrewFromME(binding.slot, binding.label, computer.uptime() + craftTimeout, binding.hash, true)
            if not slot then return false, failure end
            return true
        end
    end
    return false, "未知群系。"
end

local function throwBrew(slot)
    local brew = invControl.getStackInInternalSlot(slot)
    if not brew or brew.name ~= "witchery:brewbottle" then
        return false, "背包中的投掷槽没有 Witchery 药水，已取消投掷。"
    end
    local forward, reason = robot.forward()
    if not forward then
        return false, "机器人无法进入前一格：" .. tostring(reason)
    end
    atHome = false
    local equipped = false
    local ok, thrown, failure = pcall(function()
        robot.select(slot)
        if not invControl.equip() then
            return false, "药水无法装入工具槽。"
        end
        equipped = true
        local used, action = robot.useDown()
        if not used or action ~= "item_used" then
            return false, "未能向下投掷季节变迁之酿：" .. tostring(action)
        end
        return true
    end)
    if equipped then
        local restored, restoreResult = pcall(function()
            -- The first swap put the digging tool into this exact inventory slot.
            robot.select(slot)
            return invControl.equip()
        end)
        toolSlotReady = restored and restoreResult == true
    end
    local returned, backReason = robot.back()
    atHome = returned == true
    if not atHome then
        return false, "机器人未能返回原位，请复位后重启机器人程序：" .. tostring(backReason)
    end
    if not toolSlotReady then
        return false, "机器人已返回原位，但未能装回挖掘工具。请把金刚杵放回使用栏后重启机器人程序。"
    end
    if not ok then
        return false, "药水投掷失败：" .. tostring(thrown)
    end
    return thrown, failure
end

local function usesME()
    return bindings and bindings.useME or (not bindings and settings.useME)
end

local function configuredBrew(beeName, conditions, reuseClimate)
    if not usesME() then
        for _, condition in ipairs(conditions) do
            if climateCondition(condition) then
                return nil, nil, "机器人尚未启用 AE 群系药水取货，请运行 robot --configure。"
            end
        end
        return
    end
    if bindings then
        return chooseBrew(conditions, reuseClimate)
    end
    local brew = (settings.brews or {})[beeName]
    if type(brew) == "table" then
        return brew, brew.condition
    end
    return chooseBrew(conditions)
end

function robotUtil.inspect(beeName, block, ...)
    reloadBindings()
    local conditions = {...}
    if not toolSlotReady then
        return true, "", "manual", "请把挖掘工具放回机器人使用栏后重启机器人程序。"
    end
    if not atHome or not invControl then
        return true, "", "manual", "请检查机器人是否已复位并装有物品栏控制器。"
    end
    local me, meReason
    if usesME() then me, meReason = getME() end
    local brew, coverage, brewReason = configuredBrew(beeName, conditions)
    if brew then
        local database = component.isAvailable("database") and component.database
        if not me or not database then
            brewReason = not me and meReason or "群系药水取货需要数据库升级。"
            coverage = nil
        else
            if not readBrewSample(database, brew.slot, brew.label, brew.hash) then
                brewReason = "数据库槽 " .. tostring(brew.slot) .. " 的群系药水样本与绑定不符，请运行 robot --configure 检查。"
                coverage = nil
            end
        end
    end
    if not block then
        return true, coverage or "", "ready", brewReason
    end
    local oreName = foundationOreName(beeName, block, conditions)
    if selectBlock(block, oreName) or (matchesFoundation(placedFoundation, block, oreName) and robot.detect()) then
        return true, coverage or "", "ready", brewReason
    end
    if not me then
        local reason = "请准备基底并放入机器人背包：" .. block
        if brewReason then reason = brewReason .. "\n" .. reason end
        return true, coverage or "", "manual", reason
    end
    local _, status, reason = findMEBlocks(me, block, oreName)
    if brewReason and reason then reason = brewReason .. "\n" .. reason end
    return true, coverage or "", status, reason or brewReason
end

function robotUtil.prepare(beeName, block, ...)
    reloadBindings()
    local conditions = {...}
    if not toolSlotReady then
        return false, nil, false, "挖掘工具尚未恢复，请检查使用栏并重启机器人程序。"
    end
    if not atHome then
        return false, nil, false, "机器人尚未复位。"
    end
    local useME = usesME()
    local brew, brewCondition, brewReason, profile = configuredBrew(beeName, conditions, true)
    if brewReason and not brew then
        return false, nil, false, brewReason
    end
    if not brew and not block then
        return true, brewCondition, false, nil, brewCondition and "climateReused"
    end
    if not invControl then
        return false, nil, false, "机器人缺少物品栏控制器升级。"
    end
    if brew and (type(brew) ~= "table" or type(brew.label) ~= "string" or brew.label == ""
        or (brew.settleSeconds ~= nil and (type(brew.settleSeconds) ~= "number"
            or brew.settleSeconds < 0 or brew.settleSeconds > 10))) then
        return false, nil, false, "请检查该蜂种的药水样本配置及落地等待时间。"
    end

    local deadline = computer.uptime() + craftTimeout
    local blockSlot, brewSlot, reason, blockStatus
    local oreName = block and foundationOreName(beeName, block, conditions)
    local reuseFoundation = block and matchesFoundation(placedFoundation, block, oreName) and robot.detect()
    if reuseFoundation and not brew then
        return true, brewCondition, true, nil, brewCondition and "climateReused"
    end
    if block and not reuseFoundation then
        blockSlot = selectBlock(block, oreName)
        if not blockSlot and useME then
            blockSlot, reason, blockStatus = takeBlockFromME(block, oreName)
        end
        if not blockSlot then
            return false, nil, false, reason or ("机器人背包缺少基底：" .. block), blockStatus
        end
    end
    if brew then
        brewSlot, reason = takeBrewFromME(brew.slot, brew.label, deadline, brew.hash)
        if not brewSlot then
            return false, nil, false, reason
        end
    end

    -- Leave the existing foundation in place until both consumables are available.
    if placedFoundation then
        local recovered, slot, recoveryReason = recoverFoundation()
        if not recovered then return false, nil, false, recoveryReason end
        if reuseFoundation then
            if not slot then return false, nil, false, recoveryReason end
            blockSlot = slot
        else
            if recoveryReason then print(recoveryReason) end
            if slot then
                local me = getME()
                if not me or not me.sendItems or not returnSlot(me, slot) then
                    print("上一步的基底暂留机器人背包，将在育种结束后尝试归还。")
                end
            end
        end
    elseif robot.detect() then
        local broken, breakReason = robot.swing()
        if not broken or robot.detect() then
            return false, nil, false, "无法移除前方方块：" .. tostring(breakReason)
        end
    end
    local handledCondition = brewCondition
    if brewSlot then
        lastAppliedProfile = nil
        local thrown
        thrown, reason = throwBrew(brewSlot)
        if toolSlotReady and not sameItem(invControl.getStackInInternalSlot(brewSlot), borrowed[brewSlot].item) then
            reduceBorrowed(brewSlot, 1)
        end
        if not thrown then
            return false, nil, false, reason
        end
        os.sleep(brew.settleSeconds or 2)
        lastAppliedProfile = profile
        handledCondition = brewCondition or brew.condition
    end
    if blockSlot then
        local loan = borrowed[blockSlot]
        local borrowedBlock = loan and sameItem(invControl.getStackInInternalSlot(blockSlot), loan.item)
        robot.select(blockSlot)
        if not robot.place() then
            return false, handledCondition, false, "无法放置基底：" .. block
        end
        if borrowedBlock then
            placedFoundation = loan.item
            reduceBorrowed(blockSlot, 1)
        end
    end
    return true, handledCondition, blockSlot ~= nil, nil, not brew and handledCondition and "climateReused" or nil
end

function robotUtil.place(block)
    local ok = robotUtil.prepare("", block)
    print(ok and "放置成功。" or "放置失败。")
    return ok
end

return robotUtil
