local component = require("component")
local event = require("event")
local robot = component.robot
local modem = component.modem
local robotUtil = require("lib.robotUtil")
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
    local _, receiver, sender, port, _, command, id, argument = event.pull("modem_message")
    if receiver == modem.address and port == robotUtil.port and type(id) == "string" then
        if command == "check" then
            modem.send(sender, robotUtil.computerPort, command, id, robotUtil.check())
        elseif command == "place" and type(argument) == "string" and argument ~= "" then
            print(string.format("正在执行指令 %s，参数为 %s。", command, argument))
            modem.send(sender, robotUtil.computerPort, command, id, robotUtil.place(argument))
        end
    end
end
