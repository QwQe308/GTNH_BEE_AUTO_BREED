local option, extra = ...
if extra ~= nil or (option ~= nil and option ~= "-test") then
    io.stderr:write("用法：update [-test]\n")
    return 1
end

local branch = option == "-test" and "test" or "main"
local installer, reason = loadfile("setup.lua")
if not installer then
    io.stderr:write("请在 BreederTron3000 安装目录运行 update：" .. tostring(reason) .. "\n")
    return 1
end
local revision = installer(branch, "--no-reboot")
if type(revision) ~= "string" then return 1 end

for _, name in ipairs({"lib.utility", "lib.config", "lib.beeGenes"}) do
    package.loaded[name] = nil
end
local ok, failure = require("lib.utility").updateRobot(branch, revision)
if not ok then
    io.stderr:write("主电脑已更新。机器人更新未确认：" .. tostring(failure) .. "\n")
    return 1
end
print("主电脑和机器人已更新到 " .. branch .. " " .. revision .. "。")
