local component = require("component")
local event = require("event")
local robot = component.robot
local modem = component.modem
local robotUtil = require("lib.robotUtil")
local option = ...
if option == "-configure" or option == "--configure" then
    return robotUtil.configure()
end
if robot == nil then
    print("当前设备不是机器人，程序终止。")
    os.exit()
end
if modem == nil then
    print("机器人没有安装无线网卡，程序终止。")
    os.exit()
end
if not modem.isWireless() then
    print("检测到有线网卡，请安装无线网卡。程序终止。")
    os.exit()
end
modem.open(robotUtil.port)
print("已打开端口 " .. robotUtil.port)
while true do
    print("正在等待消息……")
    local message = table.pack(event.pull("modem_message"))
    local _, receiver, sender, port, _, command, id, argument, block = table.unpack(message, 1, 9)
    if receiver == modem.address and port == robotUtil.port and type(id) == "string" then
        if command == "check" then
            modem.send(sender, robotUtil.computerPort, command, id, robotUtil.check())
        elseif command == "update" and (argument == "main" or argument == "test")
            and type(block) == "string" and #block == 40 and block:match("^%x+$") then
            local ok, installed, reason = pcall(function()
                local returned, failure = robotUtil.returnSupplies()
                if not returned then return nil, failure end
                local result = assert(loadfile("setup.lua"))("-robot", "-no-reboot", "-verify-head", argument, block)
                if result ~= block then return nil, "机器人安装失败，请查看机器人日志。" end
                return result
            end)
            if not ok then reason, installed = tostring(installed), nil end
            modem.send(sender, robotUtil.computerPort, command, id, installed ~= nil, installed or "", false, reason or "")
            if installed then
                package.loaded["lib.robotUtil"] = nil
                return assert(loadfile("robot.lua"))()
            end
        elseif command == "brewOptions" then
            local ok, success, choices, free, reason = pcall(robotUtil.brewOptions, argument, block)
            if not ok then reason, success, choices, free = tostring(success), false, "", 0 end
            modem.send(sender, robotUtil.computerPort, command, id, success, choices, free, reason or "")
        elseif command == "brew" and type(argument) == "string" then
            local ok, success, reason = pcall(robotUtil.brew, argument)
            if not ok then reason, success = tostring(success), false end
            modem.send(sender, robotUtil.computerPort, command, id, success, "", false, reason or "")
        elseif command == "place" and type(argument) == "string" and argument ~= "" then
            print(string.format("正在执行指令 %s，参数为 %s。", command, argument))
            local ok, placed = pcall(robotUtil.place, argument)
            if not ok then
                print("放置失败：" .. tostring(placed))
            end
            modem.send(sender, robotUtil.computerPort, command, id, ok and placed)
        elseif command == "returnSupplies" then
            local ok, returned, reason = pcall(robotUtil.returnSupplies)
            if not ok then
                reason = tostring(returned)
                returned = false
            end
            if reason then print(reason) end
            modem.send(sender, robotUtil.computerPort, command, id, returned, "", false, reason or "")
        elseif (command == "prepare" or command == "inspect") and type(argument) == "string"
            and argument ~= "" and type(block) == "string" then
            local ok, success, condition, placed, reason, status = pcall(robotUtil[command], argument, block ~= "" and block or nil,
                table.unpack(message, 10, message.n))
            if not ok then
                reason = tostring(success)
                success = false
            end
            if reason and command == "prepare" and status ~= "missing" then
                print(reason)
            end
            modem.send(sender, robotUtil.computerPort, command, id, success, condition or "",
                placed or false, reason or "", status or "")
        end
    end
end
