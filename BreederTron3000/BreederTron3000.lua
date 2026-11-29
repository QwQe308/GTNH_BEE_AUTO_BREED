local util = require("lib.utility")
local component = require("component")
local config = require("lib.config")
local shell = require("shell")
local args,flags = shell.parse(...)
local event = require("event")

local programMode = args[1]
local targetBee = args[2]
local convertCount = args[3]
function printUsage()
    print("用法：BreederTron3000 程序模式 目标蜜蜂 [标志]")
    print("在程序模式\"breed\"和\"convert\"中需要目标蜜蜂。基因压印模式接受它作为可选参数")
    print("可用模式：breed（育种模式）, imprint（基因压印模式）, convert（（公主蜂）转换模式）")
    print("支持的标志：")
    print("--noFinalImprint || 如果在育种模式下使用，最终的蜜蜂不会进行基因压印（以防你想要这只蜜蜂的基因）")
    print("--swarm || 如果在（公主蜂）转换模式下使用，转换将对每个公主蜜蜂进行")
    print("--mutatron || 如果在育种模式下使用，繁殖将使用变异器和基因压印器。（设置复杂，请参考教程）")
end
if programMode == nil then
    print("未提供程序模式！终止程序！")
    printUsage()
    os.exit()
end
if targetBee == nil and programMode:lower() == "breed" then
    print("未提供目标蜜蜂！终止程序！")
    printUsage()
    os.exit()
end
local breeder = nil
-- The program assumes only one adapter and one transposer is present in the network
local transposer = component.transposer
local modem = nil
if next(component.list("modem")) ~= nil then
    modem = component.modem
end
local robotMode = false
local sideConfig = util.getOrCreateSideConfig()
local acclimatiserConfig

if (next(component.list("for_alveary_0")) ~= nil) then
    print("系统已找到蜂房！")
    breeder = component.for_alveary_0
elseif (next(component.list("tile_for_apiculture_0_name")) ~= nil) then
    print("系统已找到蜂箱！")
    breeder = component.tile_for_apiculture_0_name
    acclimatiserConfig = util.getOrCreateAcclimatiserConfig()
else
    print("找不到可用的蜂箱（或蜂箱组）！终止程序。")
    os.exit()
end


for i=0,5 do
    local size = transposer.getInventorySize(i)
    if size == 9 or size == 12 then
        sideConfig.breeder = i
    end
end

if flags["noFinalImprint"] == true then
    print("------------------------------------------------------------")
    print(string.format("程序将跳过 %s 蜜蜂的基因压印", targetBee))
    print("------------------------------------------------------------")
end

if flags["mutatron"] == true then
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
local imprintMode = programMode:lower() == "imprint"
local beeCount, templateDrone = util.listBeesInStorage(sideConfig, imprintMode)
print("扫描完成")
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

if programMode:lower() == "breed" or imprintMode then
    
    print("正在补充蜜蜂配对数量不足的情况...")
    for name,data in pairs(beeCount) do
        if (not imprintMode or targetBee == nil or name == targetBee) and data["Princess"] ~= nil and data["Drone"] ~= nil then
            if data["Drone"] < 16 and (not imprintMode or needsImprintStock(name)) then
                util.populateBee(name, sideConfig, 16, breeder, acclimatiserConfig, imprintMode)
            end
        end
    end
end

if programMode:lower() == "breed" then
    local storageSize = transposer.getInventorySize(sideConfig.storage)
    local hasTemplates = transposer.getStackInSlot(sideConfig.storage, storageSize) ~= nil

    if modem == nil or (not modem.isWireless()) then
        print("警告：没有网络卡或网络卡不是无线的！（不使用robot模式可以忽略）")
    else
        print("已检测到无线网卡。")
        modem.open(config.port)
        print("已打开端口 " .. config.port)
        print("正在搜索机器人……")
        modem.broadcast(config.robotPort, "check")
        local _, _, _, _, _, message = event.pull(5,"modem_message")
        if message then
            print("已找到机器人，正在启用机器人模式……")
            robotMode = true
        else
            print("未找到机器人，机器人模式保持关闭。")
        end
    end

    local breedingChain = util.createBreedingChain(targetBee, breeder, sideConfig, beeCount) 
    print("计划育种列表：")
    for beeName,breedData in pairs(breedingChain) do
        print(beeName)
    end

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
                    for attempt = 1, config.breedingRetryLimit + 1 do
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
                        if beeCount[parent].Drone < 32 then
                            util.populateBee(parent, sideConfig, 16, breeder, acclimatiserConfig)
                        end

                        if flags["mutatron"] then
                            success, reason = util.breedByMutatron(beeName, breedData, sideConfig, breeder, acclimatiserConfig)
                        else
                            success, reason = util.breed(beeName, breedData, sideConfig, robotMode, breeder, acclimatiserConfig)
                        end
                        if reason ~= "retry" or attempt > config.breedingRetryLimit then
                            break
                        end
                        print("诱变失败，正在重新检查亲本库存。")
                        beeCount = util.listBeesInStorage(sideConfig)
                    end
                    beeCount = util.listBeesInStorage(sideConfig)
                    local result = beeCount[beeName]
                    if not (result and result.Princess and result.Drone) then
                        print("存储箱缺少 " .. beeName .. " 的公主蜂或雄蜂，育种计划尚未完成。")
                        return
                    end
                    if reason == "skipped" then
                        breedingChain[beeName] = nil
                        bredBee = true
                        goto continuePlan
                    elseif not success then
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
                    end
                    if hasTemplates and (not (beeName == targetBee and flags["noFinalImprint"] == true) and not (beeName ~= targetBee and flags["onlyFinalImprint"] == true)) then
                        while (transposer.getStackInSlot(sideConfig.storage, storageSize) == nil) do
                            print("模板雄蜂用完了！请提供更多！")
                            os.sleep(5)
                        end
                        util.populateBee(beeName, sideConfig, 8, breeder, acclimatiserConfig)
                        util.imprintFromTemplate(beeName, sideConfig, nil, breeder, acclimatiserConfig)
                    end
                    util.populateBee(beeName, sideConfig, 32, breeder, acclimatiserConfig)
                    breedingChain[beeName] = nil
                    bredBee = true
                    print("更新蜜蜂列表...")
                    beeCount = util.listBeesInStorage(sideConfig)
                    ::continuePlan::
                end
            end
        end
        if not bredBee then
            print("无法使用存储中的蜜蜂育种任何所需的蜜蜂！中止程序。请尝试先培养其父代种排查原因，可能需要使用如僧侣蜂水生蜂等无法繁殖突变的蜜蜂。")
            os.exit()
        end
    end
elseif imprintMode then
    local templateSpecies,_ = util.getItemName(templateDrone)
    local function imprintAndPopulate(name)
        local imprinted, matchingDroneCount = util.imprintFromTemplate(name, sideConfig, templateDrone.individual.active, breeder, acclimatiserConfig)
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
            if not util.convertPrincess(targetBee, sideConfig, nil, breeder, acclimatiserConfig) then
                return
            end
            util.populateBee(targetBee, sideConfig, 8, breeder, acclimatiserConfig, true)
        elseif targetCount.Drone < 8 and needsImprintStock(targetBee) then
            util.populateBee(targetBee, sideConfig, 8, breeder, acclimatiserConfig, true)
        end
        imprintAndPopulate(targetBee)
    else
        for name,count in pairs(beeCount) do
            if name == templateSpecies then
                goto continue
            end
            if count.Princess ~= nil and count.Drone ~= nil then
                if count.Drone < 8 and needsImprintStock(name) then
                    util.populateBee(name, sideConfig, 8, breeder, acclimatiserConfig, true)
                end
                imprintAndPopulate(name)
                beeCount[name] = nil
            end
            ::continue::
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
                if not util.convertPrincess(name, sideConfig, nil, breeder, acclimatiserConfig) then
                    goto continue
                end
                util.populateBee(name, sideConfig, 8, breeder, acclimatiserConfig, true)
                imprintAndPopulate(name)
            else
                print(string.format("%s 蜜蜂已有模板基因，跳过压印。", name))
            end
            ::continue::
        end
    end
    
elseif programMode:lower() == "convert" then
    if convertCount == nil then
        convertCount = 1
    else
        convertCount = math.min(princessCount, tonumber(convertCount))
    end
    if flags["swarm"] == true then
        convertCount = princessCount
    end
    for i=1,convertCount do
        if beeCount[targetBee] == nil or beeCount[targetBee].Drone == nil then
            print(string.format("没有 %s 雄蜂，无法转换公主蜂。",targetBee))
            os.exit()
        elseif beeCount[targetBee].Drone < config.convertDroneReq then
            print(string.format("只有 %d 只 %s 雄蜂。是否继续转换？程序可能出错。输入 Y 确认或 N 取消。", beeCount[targetBee].Drone, targetBee))
            local ans = io.read()
            if ans ~= nil and ans:upper() == "Y" then
                util.convertPrincess(targetBee, sideConfig, 0, breeder, acclimatiserConfig)
            end
        else
            util.convertPrincess(targetBee, sideConfig, nil, breeder, acclimatiserConfig)
        end
        if beeCount[targetBee].Drone < config.convertDroneReq * 2 then
            util.populateBee(targetBee, sideConfig, 16, breeder, acclimatiserConfig)
        end
        print("正在更新蜜蜂数量……")
        beeCount = util.listBeesInStorage(sideConfig)
    end
else
    printUsage()
end
