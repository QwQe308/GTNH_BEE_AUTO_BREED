-- BreederTron3000 versioned installer
local shell = require("shell")
local filesystem = require("filesystem")
local longOptions = {["-robot"] = true, ["-no-reboot"] = true, ["-verify-head"] = true}
local arguments = table.pack(...)
for i = 1, arguments.n do
    if arguments[i] == "--" then break end
    if longOptions[arguments[i]] then
        arguments[i] = "-" .. arguments[i]
    end
end
local args, flags = shell.parse(table.unpack(arguments, 1, arguments.n))
local branch, revision = args[1] or "main", args[2]
local robot = flags.robot
local installer = robot and "robotSetup" or "setup"
if #args > 2 or not branch:match("^[%w_][%w._-]*$")
    or (revision and (#revision ~= 40 or not revision:match("^%x+$"))) then
    io.stderr:write("用法：" .. installer .. " [分支名] [40 位提交 SHA]\n")
    return 1
end

local wget = assert(loadfile("/bin/wget.lua"))
local repo = "QwQe308/GTNH_BEE_AUTO_BREED"
local proxy = "https://gh-proxy.org/"
local root = shell.getWorkingDirectory()
local stage = filesystem.concat(root, ".breedertron-install")
local function staged(path)
    return filesystem.concat(stage, path)
end
local function readFile(path)
    local file, reason = io.open(path, "r")
    assert(file, "无法读取 " .. path .. "：" .. tostring(reason or "打开失败"))
    local contents = file:read("*a")
    file:close()
    return contents
end
local function moveFile(source, target)
    local moved, reason = filesystem.rename(source, target)
    assert(moved, "无法移动 " .. source .. " 到 " .. target .. "：" .. tostring(reason or "重命名失败"))
end
local function download(url, path)
    local quotedPath = "'" .. path:gsub("'", "'\\''") .. "'"
    local ok = shell.execute("wget -f " .. url .. " " .. quotedPath)
    return (ok == true or ok == 0) and filesystem.exists(path)
end

local versionFile = robot and ".breedertron-robot-version" or ".breedertron-version"
local scripts = robot and {"lib/robotUtil.lua", "robot.lua", "setup.lua"}
    or {"lib/config.lua", "lib/beeGenes.lua", "lib/utility.lua", "BreederTron3000.lua", "setup.lua", "update.lua"}
local journal = staged("journal")
local committed = staged("committed")

local function removeIfPresent(path)
    if filesystem.exists(path) then
        assert(filesystem.remove(path), "无法清理 " .. path)
    end
end

local function mark(path)
    assert(filesystem.makeDirectory(path), "无法写入安装状态 " .. path)
end

local function readJournal()
    local paths = {}
    for path in readFile(journal):gmatch("[^\n]+") do
        assert(path:match("^[%w._-]+%.lua$") or path:match("^lib/[%w._-]+%.lua$")
            or path == ".breedertron-version" or path == ".breedertron-robot-version",
            "安装记录包含无效路径：" .. path)
        paths[#paths + 1] = path
    end
    assert(#paths > 0, "安装记录为空。")
    return paths
end

local function preserveOldConfig()
    local source = staged("old-1")
    local path = filesystem.concat(root, "lib/config.lua")
    if not filesystem.exists(source) or readFile(source) == readFile(path) then
        return
    end
    local backup = path .. ".previous"
    local suffix = 1
    while filesystem.exists(backup) do
        backup = path .. ".previous." .. suffix
        suffix = suffix + 1
    end
    moveFile(source, backup)
    print("上一版脚本配置已备份到 " .. backup)
end

local function finishInstall()
    local paths = filesystem.exists(journal) and readJournal()
    if paths then
        if filesystem.exists(committed) then
            if paths[1] == "lib/config.lua" then
                preserveOldConfig()
            end
        else
            for index = #paths, 1, -1 do
                local target = filesystem.concat(root, paths[index])
                local backup = staged("old-" .. index)
                if filesystem.exists(backup) then
                    removeIfPresent(target)
                    moveFile(backup, target)
                elseif filesystem.exists(staged("missing-" .. index)) then
                    removeIfPresent(target)
                end
            end
        end
    end
    local names = {}
    for entry in filesystem.list(stage) do
        local name = entry:gsub("/$", "")
        if not paths then
            -- Legacy staging directories may contain backups without a journal.
            assert(not name:match("^old%-"), "发现旧版安装器的备份，请先检查 " .. stage)
        end
        if name ~= "journal" and name ~= "committed" then
            assert(name:match("^new%-%d+$") or name:match("^old%-%d+$")
                or name:match("^missing%-%d+$") or name == "branch.json" or name == "journal.tmp",
                "安装暂存目录中有未知文件：" .. name)
            names[#names + 1] = name
        end
    end
    for _, name in ipairs(names) do
        removeIfPresent(staged(name))
    end
    removeIfPresent(journal)
    removeIfPresent(committed)
    removeIfPresent(stage)
end

if filesystem.exists(stage) then
    local recovered, failure = pcall(finishInstall)
    if not recovered then
        io.stderr:write("无法恢复上一次安装：" .. tostring(failure) .. "\n")
        return 1
    end
    print("上一次安装的文件状态已恢复。")
end
mark(stage)

local function install()
    if not revision or flags["verify-head"] then
        local url = "https://api.github.com/repos/" .. repo .. "/git/ref/heads/" .. branch
        local response = staged("branch.json")
        assert(wget("-fQ", proxy .. url, response) or wget("-fQ", url, response),
            "无法查询分支版本。可传入该分支的完整提交 SHA。")
        local ref = readFile(response)
        local resolvedRef = ref:match('"ref"%s*:%s*"([^"]+)"')
        local head = ref:match('"sha"%s*:%s*"(%x+)"')
        assert(resolvedRef == "refs/heads/" .. branch and head and #head == 40, "无法确认请求的分支版本。")
        assert(not revision or revision == head, "分支版本已变化，请在主电脑重新运行 update。")
        revision = head
    end

    print("正在安装 " .. branch .. "，版本 " .. revision)
    local raw = proxy .. "https://raw.githubusercontent.com/" .. repo .. "/" .. revision .. "/BreederTron3000/"
    for index, path in ipairs(scripts) do
        local pathInStage = staged("new-" .. index)
        assert(download(raw .. path, pathInStage), "下载失败：" .. path)
        local script, syntaxError = loadfile(pathInStage)
        assert(script and readFile(pathInStage):find("%S"), "下载的脚本无效：" .. path .. " " .. tostring(syntaxError or "空文件"))
    end
    local versionPath = staged("new-" .. (#scripts + 1))
    local versionText = branch .. " " .. revision .. "\n"
    local version, openError = io.open(versionPath, "w")
    assert(version, "无法创建版本记录：" .. tostring(openError or "打开失败"))
    local written, writeError = version:write(versionText)
    local flushed, flushError = version:flush()
    version:close()
    -- OpenOS file handles may return nil on a successful close.
    assert(written and flushed, "无法写入版本记录：" .. tostring(writeError or flushError or "写入失败"))
    assert(readFile(versionPath) == versionText, "版本记录写入后校验失败。")

    local lib = filesystem.concat(root, "lib")
    if not filesystem.exists(lib) then
        local created, createError = filesystem.makeDirectory(lib)
        assert(created, "无法创建脚本目录 " .. lib .. "：" .. tostring(createError or "创建失败"))
    end
    local paths = {}
    for index, path in ipairs(scripts) do
        paths[index] = path
    end
    paths[#paths + 1] = versionFile
    for _, path in ipairs(paths) do
        local target = filesystem.concat(root, path)
        assert(not filesystem.exists(target) or not filesystem.isDirectory(target), "脚本路径是目录：" .. target)
    end
    local temporaryJournal = staged("journal.tmp")
    local manifest = assert(io.open(temporaryJournal, "w"))
    local journalText = table.concat(paths, "\n") .. "\n"
    assert(manifest:write(journalText) and manifest:flush(), "无法写入安装记录。")
    manifest:close()
    assert(readFile(temporaryJournal) == journalText, "安装记录写入后校验失败。")
    moveFile(temporaryJournal, journal)

    for index, path in ipairs(paths) do
        local target = filesystem.concat(root, path)
        if filesystem.exists(target) then
            moveFile(target, staged("old-" .. index))
        else
            mark(staged("missing-" .. index))
        end
        moveFile(staged("new-" .. index), target)
    end
    mark(committed)
end

local ok, failure = pcall(install)
if not ok then
    io.stderr:write("安装失败：" .. tostring(failure) .. "\n")
end
local cleaned, cleanupFailure = pcall(finishInstall)
if not cleaned then
    io.stderr:write("安装恢复或清理尚未完成：" .. tostring(cleanupFailure) .. "\n")
    return 1
end
if not ok then
    return 1
end

print("安装完成。分支 " .. branch .. "，版本 " .. revision)
if flags["no-reboot"] then
    return revision
end
if robot then
    local configured, failure = pcall(function()
        -- The installed revision may predate single-dash options.
        return assert(loadfile(filesystem.concat(root, "robot.lua")))("--configure")
    end)
    if not configured then
        io.stderr:write("机器人配置未完成：" .. tostring(failure) .. "\n请运行 robot -configure 重新配置。\n")
    end
end
shell.execute("reboot")
