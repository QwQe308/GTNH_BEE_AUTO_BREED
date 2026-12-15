local shell = require("shell")
local longOptions = {
    ["-configure"] = true,
    ["-deep"] = true,
    ["-noFinalImprint"] = true,
    ["-onlyFinalImprint"] = true,
    ["-completionist"] = true,
    ["-swarm"] = true,
    ["-mutatron"] = true,
    ["-forceImprint"] = true,
    ["-mf"] = true,
}
local arguments = table.pack(...)
for i = 1, arguments.n do
    if arguments[i] == "--" then break end
    if longOptions[arguments[i]] then
        arguments[i] = "-" .. arguments[i]
    end
end
local args, flags = shell.parse(table.unpack(arguments, 1, arguments.n))
local deepClean = flags.deep == true

local programMode = args[1] and args[1]:lower()
if programMode == "breed" and flags.mf then
    flags.mutatron, flags.forceImprint = true, true
end
local targetBee = args[2]
local convertCount = args[3]
local function printUsage()
    print("用法：BreederTron3000 程序模式 目标蜜蜂 [标志]")
    print("在程序模式\"breed\"和\"convert\"中需要目标蜜蜂。基因压印模式接受它作为可选参数")
    print("可用模式：breed（育种模式）, imprint（基因压印模式）, convert（（公主蜂）转换模式）")
    print("brew：选择温湿度并从 AE 获取季节变迁之酿")
    print("BreederTron3000 -configure：重新配置主电脑")
    print("支持的标志：")
    print("-deep：压印时也清理已有有效留种配对的蜂种的旧雄蜂")
    print("-noFinalImprint || 如果在育种模式下使用，最终的蜜蜂不会进行基因压印（以防你想要这只蜜蜂的基因）")
    print("-onlyFinalImprint：育种时仅压印目标蜂种")
    print("-completionist：每育成一个蜂种后暂停，等玩家完成任务再继续")
    print("-swarm || 如果在（公主蜂）转换模式下使用，转换将对每个公主蜜蜂进行")
    print("-mutatron || 如果在育种模式下使用，繁殖将使用变异器和基因压印器。（设置复杂，请参考教程）")
    print("-forceImprint：与 -mutatron 一起使用时，强制用工业压印机处理诱变后的公主蜂。-mf 同时启用两者。")
end
if flags.configure and programMode then
    print("请单独运行 BreederTron3000 -configure。")
    return
end
if programMode == nil and not flags.configure then
    print("未提供程序模式！终止程序！")
    printUsage()
    os.exit()
end
if programMode == "brew" then
    return require("lib.utility").orderBrew()
end
if programMode and programMode ~= "breed" and programMode ~= "imprint" and programMode ~= "convert" then
    printUsage()
    return
end
if (targetBee == nil or targetBee == "") and (programMode == "breed" or programMode == "convert") then
    print("未提供目标蜜蜂！终止程序！")
    printUsage()
    os.exit()
end
if programMode == "convert" and convertCount ~= nil then
    convertCount = tonumber(convertCount)
    if not convertCount or convertCount <= 0 or convertCount % 1 ~= 0 then
        print("转换数量必须为正整数。")
        return
    end
end

local util = require("lib.utility")
local component = require("component")
local breeder = nil
local sideConfig = util.getOrCreateSideConfig(flags.configure)
local acclimatiserConfig

if (next(component.list("for_alveary_0")) ~= nil) then
    print("系统已找到蜂房！")
    breeder = component.for_alveary_0
elseif (next(component.list("tile_for_apiculture_0_name")) ~= nil) then
    print("系统已找到蜂箱！")
    breeder = component.tile_for_apiculture_0_name
    acclimatiserConfig = util.getOrCreateAcclimatiserConfig(flags.configure)
elseif not flags.configure then
    print("找不到可用的蜂箱（或蜂箱组）！终止程序。")
    os.exit()
end
if flags.configure then return end

local config = require("lib.config")
-- The program assumes only one adapter and one transposer is present in the network
local transposer = component.transposer
local modem = nil
if next(component.list("modem")) ~= nil then
    modem = component.modem
end
local robotAddress

local usedSides, inventorySizes = {}, {}
for _, name in ipairs({"storage", "scanner", "output", "garbage"}) do
    local side = sideConfig[name]
    if type(side) ~= "number" or side % 1 ~= 0 or side < 0 or side > 5 or usedSides[side] then
        print("容器方向配置无效或重复，请检查 sideConfig.lua。")
        return
    end
    local size = transposer.getInventorySize(side)
    if not size then
        print("找不到配置的容器，请检查 sideConfig.lua 和转运器。")
        return
    end
    usedSides[side], inventorySizes[name] = true, size
end

sideConfig.breeder = nil
for side = 0, 5 do
    if not usedSides[side] then
        local size = transposer.getInventorySize(side)
        if size == 9 or size == 12 then
            if sideConfig.breeder then
                print("检测到多个可能的蜂箱库存，请检查转运器周围的容器。")
                return
            end
            sideConfig.breeder = side
        end
    end
end
if not sideConfig.breeder then
    print("转运器周围找不到蜂箱库存，请检查连接和方向。")
    return
end

local scannerSlots = config.slot.scanner
if programMode == "breed" and flags.mutatron and (inventorySizes.scanner < math.max(scannerSlots.Mutatron, scannerSlots.Imprinter, scannerSlots.cache)
    or inventorySizes.output < config.slot.output.imprinted) then
    print("扫描仪输入箱或输出箱缺少诱变、压印所需的预留槽位。")
    return
end
if acclimatiserConfig and acclimatiserConfig.useAcclimatiser then
    if inventorySizes.scanner < math.max(scannerSlots.ToBeAcc, scannerSlots.TempAcc, scannerSlots.HumAcc) then
        print("扫描仪输入箱缺少适应性调整所需的预留槽位。")
        return
    end
    local apiary, acclimatiser = sideConfig.apiaryBreaker, sideConfig.acclimatiserBreaker
    local function validSide(side)
        return type(side) == "number" and side % 1 == 0 and side >= 0 and side <= 5
    end
    if not validSide(apiary) or not validSide(acclimatiser) or apiary == acclimatiser then
        print("拆除装置的红石方向无效或重复，请检查 sideConfig.lua。")
        return
    end
end

if programMode == "breed" and flags["noFinalImprint"] == true then
    print("------------------------------------------------------------")
    print(string.format("程序将跳过 %s 蜜蜂的基因压印", targetBee))
    print("------------------------------------------------------------")
end

if programMode == "breed" and flags["mutatron"] == true then
    if (next(component.list("tile_for_apiculture_0_name")) == nil) then
        print("------------------------------------------------------------")
        print("变异器模式仅限于蜂箱使用！终止程序。")
        print("------------------------------------------------------------")
        os.exit()
    end
    print("------------------------------------------------------------")
    print("程序将使用变异器进行育种。")
    print("------------------------------------------------------------")
end

if not util.checkOutputChest(sideConfig) then
    return
end

print("检查存储箱中的现有蜜蜂...")
local imprintMode = programMode == "imprint"
local beeCount, templateDrone = util.listBeesInStorage(sideConfig, true, programMode == "breed", true)
print(programMode == "breed" and "库存检查完成" or "扫描完成")
if beeCount == nil then
    print("存储箱没有蜜蜂！终止程序！")
    os.exit()
end


local princessCount = 0
for _,data in pairs(beeCount) do
    if data["Princess"] ~= nil then
        princessCount = princessCount + data["Princess"]
    end
end
if princessCount == 0 then
    print("存储箱中有没有公主蜂！终止程序。")
    os.exit()
end
print(string.format("在存储箱中找到 %d 个公主蜂。", princessCount))

local targetGenes
if imprintMode then
    if not (templateDrone and templateDrone.individual and templateDrone.individual.active) then
        print("找不到模板雄蜂，无法进行基因压印。程序终止。")
        return
    end
    targetGenes = util.getImprintTargetGenes(templateDrone.individual.active, acclimatiserConfig)
end

local function needsImprintStock(name)
    return not util.hasImprintedPair(name, sideConfig, targetGenes)
        and not util.findImprintedStockDrone(name, sideConfig, targetGenes)
end

local stabiliseTolerance = acclimatiserConfig and acclimatiserConfig.useAcclimatiser

local function populateStock(name, count)
    local populated = util.populateBee(name, sideConfig, count, breeder, acclimatiserConfig, stabiliseTolerance)
    if stabiliseTolerance and not populated then
        print("未完成 " .. name .. " 的全 5 耐受培育或留种补充，暂停后续育种。")
        return false
    end
    return true
end

local function replenishStock()
    
    print("正在补充蜜蜂配对数量不足的情况...")
    for name,data in pairs(beeCount) do
        if (not imprintMode or targetBee == nil or name == targetBee) and data["Princess"] ~= nil and data["Drone"] ~= nil then
            if (stabiliseTolerance or data["Drone"] < 16) and (not imprintMode or needsImprintStock(name)) then
                if programMode == "breed" and util.getStockFertility(name, sideConfig) == 1 then
                    goto continue
                end
                if not populateStock(name, 16) then return false end
            end
        end
        ::continue::
    end
    return true
end

if imprintMode and not replenishStock() then
    return
end

if programMode == "breed" then
    local storageSize = transposer.getInventorySize(sideConfig.storage)
    local hasTemplates = transposer.getStackInSlot(sideConfig.storage, storageSize) ~= nil

    if modem == nil or (not modem.isWireless()) then
        print("警告：没有网络卡或网络卡不是无线的！（不使用robot模式可以忽略）")
    else
        print("已检测到无线网卡。")
        modem.open(config.port)
        print("已打开端口 " .. config.port)
        print("正在搜索机器人……")
        robotAddress = util.findRobot()
        if robotAddress then
            print("已找到机器人，正在启用机器人模式……")
        else
            print("未找到机器人，机器人模式保持关闭。")
        end
    end

    local breedingChain = util.createBreedingChain(targetBee, breeder, sideConfig, beeCount) 
    if not next(breedingChain) or not util.confirmBreedingPlan(breedingChain, robotAddress, flags["mutatron"]) then
        return
    end
    print("正在扫描计划所需的库存蜜蜂……")
    beeCount = util.listBeesInStorage(sideConfig, true)
    if not replenishStock() then return end
    beeCount = util.listBeesInStorage(sideConfig, true, true)

    while breedingChain[targetBee] ~= nil do
        local bredBee = false
        for beeName,breedData in pairs(breedingChain) do
            if breedData ~= nil then
                local parent1 = breedData.allele1.name
                local parent2 = breedData.allele2.name
                if beeCount[parent1] == nil or beeCount[parent2] == nil then
                    print("现有蜜蜂无法育种 " .. beeName .. "。跳过并尝试育种其父代种")
                elseif beeCount[parent1].Drone ~= nil and beeCount[parent2].Drone ~= nil then
                    local success, reason
                    local imprintedEarly = false
                    local shouldImprint = hasTemplates
                        and not (beeName == targetBee and flags.noFinalImprint)
                        and not (beeName ~= targetBee and flags.onlyFinalImprint)
                    for attempt = 1, config.breedingRetryLimit + 1 do
                        local retryImprint = false
                        local first, second = beeCount[parent1], beeCount[parent2]
                        if not (first and first.Drone and second and second.Drone) then
                            print("可用亲本已耗尽，停止育种 " .. beeName .. "。")
                            break
                        end
                        local parent = first.Princess and parent1 or second.Princess and parent2
                        if not parent then
                            if not util.convertPrincess(parent1, sideConfig, nil, breeder, acclimatiserConfig) then
                                break
                            end
                            parent = parent1
                        end
                        if stabiliseTolerance or beeCount[parent].Drone < 32 then
                            if not populateStock(parent, 16) then return end
                        end

                        if flags["mutatron"] then
                            success, reason = util.breedByMutatron(beeName, breedData, sideConfig, breeder, acclimatiserConfig,
                                flags.forceImprint == true)
                        else
                            success, reason = util.breed(beeName, breedData, sideConfig, robotAddress, breeder, acclimatiserConfig)
                        end
                        if success and shouldImprint and util.getStockFertility(beeName, sideConfig) == 1 then
                            if not stabiliseTolerance then
                                print("请先启用适应性调整器，以固定新蜂种的全 5 耐受性。新蜂种已留在存储箱。")
                                return
                            end
                            local template = transposer.getStackInSlot(sideConfig.storage, storageSize)
                            local genes = template and template.individual and template.individual.active
                            if not genes or not genes.fertility or genes.fertility <= 1 then
                                print("请提供繁殖力大于 1 的已扫描模板雄蜂。新蜂种已留在存储箱。")
                                return
                            end
                            if template.size <= 1 then
                                print("请在模板槽放入至少两只雄蜂。新蜂种已留在存储箱。")
                                return
                            end
                            print(beeName .. " 的繁殖力为 1，先固定耐受性并压印模板，再补充留种。")
                            local imprinted, matching = util.imprintFromTemplate(
                                beeName, sideConfig, genes, breeder, acclimatiserConfig, true, true)
                            imprintedEarly = (imprinted or matching ~= nil)
                                and (util.getStockFertility(beeName, sideConfig) or 0) > 1
                            success = imprintedEarly
                            if not success then
                                reason = "retry"
                                retryImprint = true
                                print("压印未获得可扩繁的留种配对，正在重新检查杂交亲本。")
                            end
                        end
                        if reason ~= "retry" or attempt > config.breedingRetryLimit then
                            break
                        end
                        beeCount = util.listBeesInStorage(sideConfig, true)
                        if retryImprint then
                            local left, right = beeCount[parent1], beeCount[parent2]
                            if not ((left and left.Princess) or (right and right.Princess)) then
                                print("缺少原路线的备用公主蜂，已保留仓库中的蜜蜂。")
                                return
                            end
                        end
                    end
                    beeCount = util.listBeesInStorage(sideConfig, true)
                    local result = beeCount[beeName]
                    if not (result and result.Princess and result.Drone) then
                        print("存储箱缺少 " .. beeName .. " 的公主蜂或雄蜂，育种计划尚未完成。")
                        return
                    end
                    if not success then
                        print("育种未完成，已停止推进计划。")
                        return
                    end
                    if flags["completionist"] == true then
                        print("你的 " .. beeName .. " 蜜蜂已准备就绪！完成你的任务，将蜜蜂放回后输入ok继续！")
                            local ans = io.read()
                            while type(ans) ~= "string" or ans ~= "ok" do
                                print("你的 " .. beeName .. " 蜜蜂已准备就绪！完成你的任务，将蜜蜂放回后输入ok继续！")
                                ans = io.read()
                            end
                        beeCount = util.listBeesInStorage(sideConfig, true, nil, true)
                    end
                    if shouldImprint and not imprintedEarly then
                        while (transposer.getStackInSlot(sideConfig.storage, storageSize) == nil) do
                            print("模板雄蜂用完了！请提供更多！")
                            os.sleep(5)
                        end
                        if not populateStock(beeName, 8) then return end
                        util.imprintFromTemplate(beeName, sideConfig, nil, breeder, acclimatiserConfig, true)
                    end
                    if not populateStock(beeName, 32) then return end
                    breedingChain[beeName] = nil
                    bredBee = true
                    print("更新蜜蜂列表...")
                    beeCount = util.listBeesInStorage(sideConfig, true)
                end
            end
        end
        if not bredBee then
            print("无法使用存储中的蜜蜂育种任何所需的蜜蜂！中止程序。请尝试先培养其父代种排查原因，可能需要使用如僧侣蜂水生蜂等无法繁殖突变的蜜蜂。")
            os.exit()
        end
    end
    util.returnRobotSupplies(robotAddress)
elseif imprintMode then
    local templateSpecies,_ = util.getItemName(templateDrone)
    local function imprintAndPopulate(name)
        local imprinted, matchingDroneCount = util.imprintFromTemplate(
            name, sideConfig, templateDrone.individual.active, breeder, acclimatiserConfig, deepClean)
        if imprinted then
            util.populateBee(name, sideConfig, 32, breeder, acclimatiserConfig, true)
        elseif matchingDroneCount and matchingDroneCount < 16 then
            util.populateBee(name, sideConfig, 16, breeder, acclimatiserConfig, true)
        end
    end
    if targetBee ~= nil then
        local targetCount = beeCount[targetBee]
        if targetCount == nil or targetCount.Drone == nil then
            print("没有 " .. targetBee .. " 种群的雄蜂，无法压印。")
            return
        end
        if targetCount.Princess == nil then
            if not util.convertPrincess(targetBee, sideConfig, nil, breeder, acclimatiserConfig, true) then
                return
            end
        end
        imprintAndPopulate(targetBee)
    else
        for name,count in pairs(beeCount) do
            if count.Princess ~= nil and count.Drone ~= nil then
                imprintAndPopulate(name)
                beeCount[name] = nil
            end
        end
        for name,count in pairs(beeCount) do
            if name == templateSpecies then
                goto continue
            end
            if(count.Drone == nil or count.Drone < 16) then
                print(string.format("存储箱中的 %s 雄蜂不足 16 只，跳过压印。", name))
                goto continue
            end
            local _, drone = util.findBeeWithType(name, "Drone", sideConfig)
            if drone and not util.isGeneticallyEquivalent(drone, drone, targetGenes, true) then
                if not util.convertPrincess(name, sideConfig, nil, breeder, acclimatiserConfig, true) then
                    goto continue
                end
                imprintAndPopulate(name)
            else
                print(string.format("%s 蜜蜂已有模板基因，跳过压印。", name))
            end
            ::continue::
        end
    end
    
elseif programMode == "convert" then
    if convertCount == nil then
        convertCount = 1
    else
        convertCount = math.min(princessCount, convertCount)
    end
    if flags["swarm"] == true then
        convertCount = princessCount
    end
    for i=1,convertCount do
        if beeCount[targetBee] == nil or beeCount[targetBee].Drone == nil then
            print(string.format("没有 %s 雄蜂，无法转换公主蜂。",targetBee))
            os.exit()
        end
        local converted
        if beeCount[targetBee].Drone < config.convertDroneReq then
            print(string.format("只有 %d 只 %s 雄蜂。是否继续转换？程序可能出错。输入 Y 确认或 N 取消。", beeCount[targetBee].Drone, targetBee))
            local ans = io.read()
            if ans ~= nil and ans:upper() == "Y" then
                converted = util.convertPrincess(targetBee, sideConfig, 0, breeder, acclimatiserConfig)
            end
        else
            converted = util.convertPrincess(targetBee, sideConfig, nil, breeder, acclimatiserConfig)
        end
        if not converted then
            return
        end
        if beeCount[targetBee].Drone < config.convertDroneReq * 2 then
            util.populateBee(targetBee, sideConfig, 16, breeder, acclimatiserConfig)
        end
        print("正在更新蜜蜂数量……")
        beeCount = util.listBeesInStorage(sideConfig, true)
    end
else
    printUsage()
end
