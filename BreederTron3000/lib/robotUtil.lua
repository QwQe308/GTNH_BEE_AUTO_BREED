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

local atHome = true
local craftTimeout = 90

function robotUtil.check()
    print("正在回报状态。")
    return true, "prepare"
end

local function selectBlock(block)
    for slot = 1, robot.inventorySize() do
        local item = invControl.getStackInInternalSlot(slot)
        if item and item.label == block then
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

local function takeBlockFromME(label, deadline)
    local me, reason = getME()
    if not me then
        return nil, reason
    end
    local slot = emptySlot()
    if not slot then
        return nil, "机器人背包没有空槽。"
    end

    local item, recipe
    local function matches(block)
        return block and block.label == label and type(block.name) == "string"
            and type(block.damage) == "number" and block.hasTag == false
    end
    for _, candidate in ipairs(me.getItemsInNetwork({label = label})) do
        if matches(candidate) and candidate.size > 0 then
            if item and (item.name ~= candidate.name or item.damage ~= candidate.damage) then
                return nil, "AE 中有多种同名基底，请将正确的方块放入机器人背包：" .. label
            end
            item = candidate
        end
    end
    if item then
        robot.select(slot)
        if me.requestItems({name = item.name, damage = item.damage, size = 1}) == 1 then
            return slot
        end
        return nil, "AE 库存已变化，未能取到基底：" .. label
    end

    if me.getCraftables then
        for _, candidate in ipairs(me.getCraftables({label = label})) do
            local output = candidate.getStack()
            if matches(output) then
                if recipe then
                    return nil, "AE 中有多个同名基底配方，请将正确的方块放入机器人背包：" .. label
                end
                item, recipe = output, candidate
            end
        end
    end
    if not recipe then
        return nil, "AE 中找不到同名的普通基底或配方：" .. label
    end
    robot.select(slot)
    return takeCraftedItem(recipe, function()
        return me.requestItems({name = item.name, damage = item.damage, size = 1})
    end, slot, label, deadline)
end

local function takeBrewFromME(entry, expectedLabel, deadline)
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
    local sample = database.get(entry)
    if not sample or sample.label ~= expectedLabel then
        return nil, "数据库槽中的物品与配置不符。"
    end
    local slot = emptySlot()
    if not slot then
        return nil, "机器人背包没有空槽。"
    end
    robot.select(slot)
    local function requestItem()
        return me.requestItems(database.address, entry, 1)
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

local function throwBrew(slot)
    robot.select(slot)
    local forward, reason = robot.forward()
    if not forward then
        return false, "机器人无法进入前一格：" .. tostring(reason)
    end
    atHome = false
    local equipped = false
    local ok, thrown, failure = pcall(function()
        if not invControl.equip() then
            return false, "药水无法装入工具槽。"
        end
        equipped = true
        local used, action = robot.useUp()
        if not used or action ~= "item_used" then
            return false, "未能向上投掷季节变迁之酿：" .. tostring(action)
        end
        return true
    end)
    local restored, restoreResult = true, true
    if equipped then
        restored, restoreResult = pcall(invControl.equip)
    end
    local returned, backReason = robot.back()
    atHome = returned == true
    if not atHome then
        return false, "机器人未能返回原位，请复位后重启机器人程序：" .. tostring(backReason)
    end
    if not restored or not restoreResult then
        return false, "机器人已返回原位，请检查工具槽。"
    end
    if not ok then
        return false, "药水投掷失败：" .. tostring(thrown)
    end
    return thrown, failure
end

function robotUtil.prepare(beeName, block)
    if not atHome then
        return false, nil, false, "机器人尚未复位。"
    end
    local brew = settings.useME and (settings.brews or {})[beeName]
    if not brew and not block then
        return true, nil, false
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
    local blockSlot, brewSlot, reason
    if block then
        blockSlot = selectBlock(block)
        if not blockSlot and settings.useME then
            blockSlot, reason = takeBlockFromME(block, deadline)
        end
        if not blockSlot then
            return false, nil, false, reason or ("机器人背包缺少基底：" .. block)
        end
    end
    if brew then
        brewSlot, reason = takeBrewFromME(brew.slot, brew.label, deadline)
        if not brewSlot then
            return false, nil, false, reason
        end
    end

    -- Leave the existing foundation in place until both consumables are available.
    if robot.detect() then
        local broken, breakReason = robot.swing()
        if not broken or robot.detect() then
            return false, nil, false, "无法移除前方方块：" .. tostring(breakReason)
        end
    end
    local handledCondition
    if brewSlot then
        local thrown
        thrown, reason = throwBrew(brewSlot)
        if not thrown then
            return false, nil, false, reason
        end
        os.sleep(brew.settleSeconds or 2)
        handledCondition = brew.condition
    end
    if blockSlot then
        robot.select(blockSlot)
        if not robot.place() then
            return false, handledCondition, false, "无法放置基底：" .. block
        end
    end
    return true, handledCondition, blockSlot ~= nil
end

function robotUtil.place(block)
    local ok = robotUtil.prepare("", block)
    print(ok and "放置成功。" or "放置失败。")
    return ok
end

return robotUtil
