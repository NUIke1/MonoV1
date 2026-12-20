-- ============================================================
--  MonoAI V1  (重写版)
--  UI: DB UI 六标签 (对话/角色卡/技能/设置/状态/日志)
--  结构: 常量/状态 -> 配置日志 -> 远程快照 -> 技能 -> 工具 -> UI 与发送
-- ============================================================
local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local LogService = game:GetService("LogService")
local CoreGui = game:GetService("CoreGui")

local API_BASE = "https://api.deepseek.com"
local CHAT_URL = API_BASE .. "/chat/completions"
local BALANCE_URL = API_BASE .. "/user/balance"
local CONFIG_FILE = "MonoAI_config.json"
local SKILL_DIR = "MonoAI_skills"
local DEFAULT_KEY = ""

local unpackFn = table.unpack or unpack

local State = {
    apiKey = DEFAULT_KEY,
    model = "deepseek-flash",
    effort = "high",
    maxTokens = 16384,
    temperature = 0.3,
    showThinking = false,
    card = "",
    busy = false,
    busyAt = 0,
    history = {},
    convs = {},
    curConvId = "",
    balance = "未查询",
    snapshot = "",
    toolsOn = true,
    skillsOn = true,
    bgImage = "",
    bgTransparency = 0.1,
    uiW = 640,
    uiH = 520,
    panelTransparency = 0.1,
    skills = {},
}
local function newConv(title)
    return {
        id = tostring(os.time()) .. "_" .. tostring(math.random(1000, 9999)),
        title = title or "新对话",
        history = {},
        createdAt = os.time(),
    }
end

local function findConv(id)
    for _, c in ipairs(State.convs) do
        if c.id == id then
            return c
        end
    end
    return nil
end

local function currentConv()
    local c = findConv(State.curConvId)
    if not c then
        c = State.convs[1]
        if not c then
            c = newConv()
            State.convs[1] = c
        end
        State.curConvId = c.id
    end
    return c
end

local function trim(s)
    return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function sanitizeCode(code)
    local raw = tostring(code or "")
    local s = raw:gsub("^%s*```[%w_%-]*\n", ""):gsub("\n?%s*```%s*$", "")
    local lines = {}
    for line in (s .. "\n"):gmatch("(.-)\n") do
        lines[#lines + 1] = line
    end
    local num, total = 0, 0
    for _, l in ipairs(lines) do
        if #trim(l) > 0 then
            total = total + 1
            if l:match("^%s*%d+[%.)%、]") then
                num = num + 1
            end
        end
    end
    if total > 0 and num == total then
        for i, l in ipairs(lines) do
            local x = l
            x = x:gsub("^%s*%d+%.[ \t]*", "")
            x = x:gsub("^%s*%d+%)[ \t]*", "")
            x = x:gsub("^%s*%d+、[ \t]*", "")
            lines[i] = x
        end
    end
    return table.concat(lines, "\n")
end

local ENV = _G

do
    local ok, g = pcall(function()
        if type(getgenv) == "function" then
            return getgenv()
        end
        return nil
    end)
    if ok and type(g) == "table" then
        ENV = g
    end
end

local function gfn(name)
    if type(ENV[name]) == "function" then
        return ENV[name]
    end
    local ok, v = pcall(function()
        return _G[name]
    end)
    if ok and type(v) == "function" then
        return v
    end
    return nil
end

local function setClipboard(text)
    local fn = gfn("setclipboard") or gfn("toclipboard") or gfn("setrbxclipboard")
    if fn then
        local ok = pcall(fn, text)
        if ok then
            return true
        end
    end
    return false
end

local function loadConfig()
    local ok, data = pcall(readfile, CONFIG_FILE)
    if not ok or type(data) ~= "string" then
        return
    end
    local ok2, cfg = pcall(function()
        return HttpService:JSONDecode(data)
    end)
    if not ok2 or type(cfg) ~= "table" then
        return
    end
    if type(cfg.apiKey) == "string" and cfg.apiKey ~= "" then
        State.apiKey = cfg.apiKey
    end
    if type(cfg.model) == "string" then
        State.model = cfg.model
    end
    if type(cfg.effort) == "string" then
        State.effort = cfg.effort
    end
    if type(cfg.maxTokens) == "number" then
        State.maxTokens = cfg.maxTokens
    end
    if type(cfg.temperature) == "number" then
        State.temperature = cfg.temperature
    end
    if type(cfg.showThinking) == "boolean" then
        State.showThinking = cfg.showThinking
    end
    if type(cfg.card) == "string" then
        State.card = cfg.card
    end
    if type(cfg.toolsOn) == "boolean" then
        State.toolsOn = cfg.toolsOn
    end
    if type(cfg.skillsOn) == "boolean" then
        State.skillsOn = cfg.skillsOn
    end
    if type(cfg.bgImage) == "string" then
        State.bgImage = cfg.bgImage
    end
    if type(cfg.bgTransparency) == "number" then
        State.bgTransparency = cfg.bgTransparency
    end
    if type(cfg.uiW) == "number" then
        State.uiW = cfg.uiW
    end
    if type(cfg.uiH) == "number" then
        State.uiH = cfg.uiH
    end
    if type(cfg.panelTransparency) == "number" then
        State.panelTransparency = cfg.panelTransparency
    end
    if type(cfg.convs) == "table" then
        State.convs = {}
        for _, c in ipairs(cfg.convs) do
            if type(c) == "table" and type(c.id) == "string" then
                State.convs[#State.convs + 1] = {
                    id = c.id,
                    title = type(c.title) == "string" and c.title or "新对话",
                    history = type(c.history) == "table" and c.history or {},
                    createdAt = tonumber(c.createdAt) or os.time(),
                }
            end
        end
    end
    if type(cfg.curConvId) == "string" then
        State.curConvId = cfg.curConvId
    end
    if (#State.convs == 0) then
        State.convs[1] = newConv()
        State.curConvId = State.convs[1].id
    end
    if findConv(State.curConvId) == nil then
        State.curConvId = State.convs[1].id
    end
    State.history = currentConv().history
end

local function saveConfig()
    local ok, body = pcall(function()
        local convsOut = {}
        for _, c in ipairs(State.convs) do
            convsOut[#convsOut + 1] = {
                id = c.id,
                title = c.title,
                history = c.history,
                createdAt = c.createdAt,
            }
        end
        return HttpService:JSONEncode({
            apiKey = State.apiKey,
            model = State.model,
            effort = State.effort,
            maxTokens = State.maxTokens,
            temperature = State.temperature,
            showThinking = State.showThinking,
            card = State.card,
            toolsOn = State.toolsOn,
            skillsOn = State.skillsOn,
            bgImage = State.bgImage,
            bgTransparency = State.bgTransparency,
            uiW = State.uiW,
            uiH = State.uiH,
            panelTransparency = State.panelTransparency,
            convs = convsOut,
            curConvId = State.curConvId,
        })
    end)
    if ok then
        pcall(writefile, CONFIG_FILE, body)
    end
end

local Logs = {}

local function pushLog(kind, text)
    Logs[#Logs + 1] = string.format("[%s] %s", tostring(kind), tostring(text))
    if #Logs > 400 then
        table.remove(Logs, 1)
    end
end

local function installLogHook()
    pcall(function()
        LogService.MessageOut:Connect(function(message, messageType)
            local kind = "LOG"
            if messageType == Enum.MessageType.MessageError then
                kind = "ERROR"
            elseif messageType == Enum.MessageType.MessageWarning then
                kind = "WARN"
            end
            pushLog(kind, message)
        end)
    end)
end

local RemoteLog = {}
local RemoteHooks = {}
local HookBusy = false

local function ser(v)
    local t = typeof(v)
    if t == "Instance" then
        local ok, full = pcall(function()
            return v:GetFullName()
        end)
        return tostring(v.ClassName) .. ":" .. (ok and full or tostring(v.Name))
    elseif t == "string" then
        local s = string.format("%q", v)
        if #s > 70 then
            s = string.sub(s, 1, 70) .. "..."
        end
        return s
    elseif t == "number" or t == "boolean" or t == "nil" then
        return tostring(v)
    elseif t == "table" then
        local count = 0
        for _ in pairs(v) do
            count = count + 1
            if count > 20 then
                return "{big table}"
            end
        end
        local ok, enc = pcall(function()
            return HttpService:JSONEncode(v)
        end)
        if ok then
            if #enc > 120 then
                enc = string.sub(enc, 1, 120) .. "..."
            end
            return enc
        end
        return "{table}"
    elseif t == "Vector3" then
        return string.format("(%.1f,%.1f,%.1f)", v.X, v.Y, v.Z)
    elseif t == "CFrame" then
        local ok, p = pcall(function()
            return v.Position
        end)
        if ok then
            return string.format("CFrame(%.1f,%.1f,%.1f)", p.X, p.Y, p.Z)
        end
        return "CFrame"
    elseif t == "Color3" then
        return string.format("Color3(%d,%d,%d)", math.floor(v.R * 255), math.floor(v.G * 255), math.floor(v.B * 255))
    end
    return tostring(v)
end

local LogBudgetTime = 0
local LogBudgetCount = 0

local function logRemote(dir, inst, ...)
    local now = (tick and tick()) or os.time()
    if now - LogBudgetTime > 1 then
        LogBudgetTime = now
        LogBudgetCount = 0
    end
    LogBudgetCount = LogBudgetCount + 1
    if LogBudgetCount > 40 then
        return
    end
    local n = select("#", ...)
    local parts = {}
    for i = 1, math.min(n, 8) do
        parts[i] = ser(select(i, ...))
    end
    local name = "?"
    if typeof(inst) == "Instance" then
        local ok, full = pcall(function()
            return inst:GetFullName()
        end)
        name = ok and full or tostring(inst.Name)
    end
    RemoteLog[#RemoteLog + 1] = string.format("%s %s (%s)", dir, name, table.concat(parts, ", "))
    if #RemoteLog > 200 then
        table.remove(RemoteLog, 1)
    end
end

local function installNamecallHook()
    local hm = gfn("hookmetamethod")
    local gnm = gfn("getnamecallmethod")
    if not hm or not gnm then
        pushLog("WARN", "缺少 hookmetamethod 或 getnamecallmethod，远程事件只能读不能拦")
        return false
    end
    local ok = pcall(function()
        local old
        old = hm(game, "__namecall", function(self, ...)
            local method = gnm()
            if not HookBusy and typeof(self) == "Instance" then
                if method == "FireServer" or method == "InvokeServer" then
                    local rule = RemoteHooks[self.Name]
                    if rule then
                        if rule.mode == "block" then
                            return
                        elseif rule.mode == "replace" then
                            HookBusy = true
                            pcall(logRemote, "OUT", self, ...)
                            HookBusy = false
                            if rule.args then
                                return old(self, unpackFn(rule.args))
                            end
                            return old(self, ...)
                        end
                    end
                    HookBusy = true
                    pcall(logRemote, "OUT", self, ...)
                    HookBusy = false
                elseif method == "FireAllClients" then
                    HookBusy = true
                    pcall(logRemote, "OUT", self, ...)
                    HookBusy = false
                end
            end
            return old(self, ...)
        end)
    end)
    return ok
end

local RemoteSeen = setmetatable({}, { __mode = "k" })

local function scanRemotes()
    local lp = Players.LocalPlayer
    local roots = { ReplicatedStorage }
    if lp then
        table.insert(roots, lp:FindFirstChild("PlayerGui"))
        table.insert(roots, lp:FindFirstChild("PlayerScripts"))
    end
    for _, root in ipairs(roots) do
        if root then
            local ok, list = pcall(function()
                return root:GetDescendants()
            end)
            if ok and type(list) == "table" then
                for i = 1, math.min(#list, 4000) do
                    local d = list[i]
                    local cn = d.ClassName
                    if (cn == "RemoteEvent" or cn == "UnreliableRemoteEvent") and not RemoteSeen[d] then
                        RemoteSeen[d] = true
                        pcall(function()
                            d.OnClientEvent:Connect(function(...)
                                if HookBusy then
                                    return
                                end
                                HookBusy = true
                                pcall(logRemote, "IN", d, ...)
                                HookBusy = false
                            end)
                        end)
                    end
                    if i % 300 == 0 then
                        task.wait()
                    end
                end
            end
        end
    end
end

local SourceCache = setmetatable({}, { __mode = "k" })

local function readSourceOf(inst)
    if SourceCache[inst] ~= nil then
        return SourceCache[inst]
    end
    local src = ""
    local dec = gfn("decompile")
    if dec then
        local ok, res = pcall(dec, inst)
        if ok and type(res) == "string" and #res > 0 then
            src = res
        end
    end
    if src == "" then
        local ok2, res2 = pcall(function()
            return inst.Source
        end)
        if ok2 and type(res2) == "string" and #res2 > 0 then
            src = res2
        end
    end
    SourceCache[inst] = src
    return src
end

local UNC_LIST = {
    "request", "http_request", "syn", "http", "loadstring", "getgenv", "getrenv",
    "hookmetamethod", "hookmethod", "newcclosure", "getnamecallmethod", "hookfunction",
    "getsenv", "getscriptbytecode", "getloadedmodules", "getconnections", "firesignal",
    "fireclickdetector", "firetouchinterest", "decompile", "getcustomasset", "setclipboard",
    "toclipboard", "writefile", "readfile", "isfile", "isfolder", "makefolder", "listfiles",
    "identifyexecutor", "getexecutorname", "gethwid", "setfpscap", "mouse1click", "mousemoverel",
    "isrbxactive", "getthreadidentity", "setthreadidentity", "queue_on_teleport", "cloneref",
    "getnilinstances", "getinstances", "getallthreads", "issynchronized", "sethiddenproperty",
    "gethiddenproperty", "setreadonly", "isnetworkowner", "getcallbackvalue", "setrbxclipboard",
}

local function treeText(root, maxDepth, maxNodes)
    local out = {}
    local count = 0
    local function walk(inst, depth, indent)
        if count >= maxNodes then
            return
        end
        count = count + 1
        local tag = ""
        if inst:IsA("LuaSourceContainer") then
            tag = " <script>"
        elseif inst:IsA("BasePart") then
            tag = " <part>"
        elseif inst:IsA("RemoteEvent") or inst:IsA("RemoteFunction") then
            tag = " <remote>"
        end
        out[#out + 1] = indent .. inst.Name .. " [" .. inst.ClassName .. "]" .. tag
        if depth < maxDepth then
            local kids = inst:GetChildren()
            for i = 1, math.min(#kids, 24) do
                walk(kids[i], depth + 1, indent .. "  ")
            end
        end
    end
    walk(root, 1, "")
    return table.concat(out, "\n")
end

local function collectScripts()
    local out = {}
    local seen = {}
    local lp = Players.LocalPlayer
    local roots = { ReplicatedStorage, workspace }
    if lp then
        table.insert(roots, lp:FindFirstChild("PlayerScripts"))
        table.insert(roots, lp:FindFirstChild("PlayerGui"))
    end
    for _, root in ipairs(roots) do
        if root then
            local ok, list = pcall(function()
                return root:GetDescendants()
            end)
            if ok then
                for _, d in ipairs(list) do
                    if d:IsA("LuaSourceContainer") and not seen[d] then
                        seen[d] = true
                        out[#out + 1] = d
                    end
                end
            end
        end
    end
    return out
end

local function collectRemotes()
    local out = {}
    local seen = {}
    local lp = Players.LocalPlayer
    local roots = { ReplicatedStorage, workspace }
    if lp then
        table.insert(roots, lp:FindFirstChild("PlayerGui"))
        table.insert(roots, lp:FindFirstChild("PlayerScripts"))
    end
    for _, root in ipairs(roots) do
        if root then
            local ok, list = pcall(function()
                return root:GetDescendants()
            end)
            if ok then
                for _, d in ipairs(list) do
                    local cn = d.ClassName
                    if (cn == "RemoteEvent" or cn == "RemoteFunction" or cn == "UnreliableRemoteEvent" or cn == "BindableEvent") and not seen[d] then
                        seen[d] = true
                        out[#out + 1] = d
                    end
                end
            end
        end
    end
    return out
end

local function buildSnapshot()
    local B = {}
    local addCount = 0
    local function add(s)
        B[#B + 1] = tostring(s)
        addCount = addCount + 1
        if addCount % 60 == 0 then
            task.wait()
        end
    end

    add("# 实时上下文快照")
    add("")
    add("## 游戏")
    add("Name: " .. tostring(game.Name))
    add("PlaceId: " .. tostring(game.PlaceId))
    add("JobId: " .. tostring(game.JobId))

    local lp = Players.LocalPlayer
    if lp then
        add("LocalPlayer: " .. lp.Name .. " | UserId " .. tostring(lp.UserId) .. " | AccountAge " .. tostring(lp.AccountAge) .. "天")
    end

    local plist = Players:GetPlayers()
    add("")
    add("## 服务器玩家（实时 " .. #plist .. " 人）")
    for i, p in ipairs(plist) do
        local bits = { p.Name, "uid=" .. tostring(p.UserId) }
        if p.DisplayName and p.DisplayName ~= p.Name then
            bits[#bits + 1] = "display=" .. p.DisplayName
        end
        if p.Team then
            bits[#bits + 1] = "team=" .. p.Team.Name
        end
        local ch = p.Character
        if ch then
            local hum = ch:FindFirstChildOfClass("Humanoid")
            if hum then
                bits[#bits + 1] = string.format("hp=%.0f/%.0f", hum.Health, hum.MaxHealth)
            end
            local hrp = ch:FindFirstChild("HumanoidRootPart")
            if hrp then
                bits[#bits + 1] = string.format("pos=%.0f,%.0f,%.0f", hrp.Position.X, hrp.Position.Y, hrp.Position.Z)
            end
        end
        add(string.format("%d. %s", i, table.concat(bits, " | ")))
    end

    if lp and lp.Character then
        local hum = lp.Character:FindFirstChildOfClass("Humanoid")
        if hum then
            add(string.format("本机角色: WalkSpeed=%s JumpPower=%s JumpHeight=%s UseJumpPower=%s Health=%.1f",
                tostring(hum.WalkSpeed), tostring(hum.JumpPower), tostring(hum.JumpHeight), tostring(hum.UseJumpPower), hum.Health))
        end
    end

    add("")
    add("## 执行器可用函数")
    local have = {}
    local miss = {}
    for _, n in ipairs(UNC_LIST) do
        if ENV[n] ~= nil then
            have[#have + 1] = n
        else
            miss[#miss + 1] = n
        end
    end
    add("可用: " .. table.concat(have, ", "))
    add("缺失: " .. table.concat(miss, ", "))

    local scripts = collectScripts()
    for _, s in ipairs(scripts) do
        readSourceOf(s)
    end

    local remotes = collectRemotes()
    add("")
    add("## 远程对象（客户端可见 " .. #remotes .. " 个）")
    for i = 1, math.min(#remotes, 120) do
        local r = remotes[i]
        local refs = {}
        for _, s in ipairs(scripts) do
            local src = SourceCache[s] or ""
            if #src > 0 and string.find(src, r.Name, 1, true) then
                refs[#refs + 1] = s:GetFullName()
                if #refs >= 4 then
                    break
                end
            end
        end
        local refText = #refs > 0 and (" <- " .. table.concat(refs, ", ")) or ""
        add(string.format("- [%s] %s%s", r.ClassName, r:GetFullName(), refText))
    end

    add("")
    add("## 当前远程钩子")
    local hookNames = {}
    for k, v in pairs(RemoteHooks) do
        hookNames[#hookNames + 1] = k .. ":" .. tostring(v.mode)
    end
    add(#hookNames > 0 and table.concat(hookNames, ", ") or "(无)")

    add("")
    add("## 最近远程事件流量")
    if #RemoteLog == 0 then
        add("(暂无)")
    else
        for i = math.max(1, #RemoteLog - 59), #RemoteLog do
            add(RemoteLog[i])
        end
    end

    add("")
    add("## 脚本源码（客户端可见 " .. #scripts .. " 个）")
    local budget = 42000
    for _, s in ipairs(scripts) do
        local src = SourceCache[s] or ""
        add(string.format("### [%s] %s (%d 字符)", s.ClassName, s:GetFullName(), #src))
        if #src > 0 and budget > 0 then
            local piece = string.sub(src, 1, math.min(#src, 4000))
            add(piece)
            budget = budget - #piece
        end
        if budget <= 0 then
            add("(源码预算已用尽)")
            break
        end
    end

    add("")
    add("## 节点树 ReplicatedStorage")
    add(treeText(ReplicatedStorage, 2, 400))
    add("")
    add("## 节点树 Workspace")
    add(treeText(workspace, 2, 400))

    add("")
    add("## 执行器工作区文件")
    local lf = gfn("listfiles")
    if lf then
        local ok, files = pcall(lf, ".")
        if ok and type(files) == "table" then
            for i = 1, math.min(#files, 60) do
                add(tostring(files[i]))
            end
        end
    else
        add("(无 listfiles)")
    end

    add("")
    add("## 最近日志")
    if #Logs == 0 then
        add("(暂无)")
    else
        for i = math.max(1, #Logs - 29), #Logs do
            add(Logs[i])
        end
    end

    local text = table.concat(B, "\n")
    if #text > 60000 then
        text = string.sub(text, 1, 60000) .. "\n...(快照过长已截断)"
    end
    return text
end

local function httpRequest(opts)
    local fn = gfn("request") or gfn("http_request")
    if not fn then
        local syn = ENV.syn
        if type(syn) == "table" and type(syn.request) == "function" then
            fn = syn.request
        end
    end
    if not fn then
        return nil, "执行器没有 request/http_request"
    end
    local ok, res = pcall(fn, opts)
    if not ok then
        return nil, tostring(res)
    end
    if type(res) ~= "table" then
        return nil, "响应不是表"
    end
    return res, nil
end

local function fetchBalance()
    if trim(State.apiKey or "") == "" then
        State.balance = "未设置 API Key"
        return false
    end
    local res, err = httpRequest({
        Url = BALANCE_URL,
        Method = "GET",
        Headers = {
            ["Authorization"] = "Bearer " .. State.apiKey,
            ["Accept"] = "application/json",
        },
    })
    if not res then
        State.balance = "查询失败: " .. tostring(err)
        return false
    end
    local code = tonumber(res.StatusCode) or 0
    local body = tostring(res.Body or "")
    if code >= 400 then
        State.balance = "查询失败 HTTP " .. tostring(code) .. " " .. string.sub(body, 1, 120)
        return false
    end
    local ok, data = pcall(function()
        return HttpService:JSONDecode(body)
    end)
    if not ok or type(data) ~= "table" then
        State.balance = "余额解析失败"
        return false
    end
    local infos = data.balance_infos or {}
    local parts = {}
    for _, info in ipairs(infos) do
        parts[#parts + 1] = string.format("%s 总 %s 赠送 %s 充值 %s",
            tostring(info.currency), tostring(info.total_balance), tostring(info.granted_balance), tostring(info.topped_up_balance))
    end
    if data.is_available == false then
        parts[#parts + 1] = "账户不可用"
    end
    State.balance = #parts > 0 and table.concat(parts, " | ") or "无余额信息"
    return true
end

local function splitCodeBlocks(content)
    local out = {}
    local pos = 1
    local len = #content
    while pos <= len do
        local s, e = string.find(content, "```", pos, true)
        if not s then
            out[#out + 1] = { kind = "text", value = string.sub(content, pos) }
            break
        end
        if s > pos then
            out[#out + 1] = { kind = "text", value = string.sub(content, pos, s - 1) }
        end
        local nl = string.find(content, "\n", e, true)
        local lang, start
        if nl then
            lang = string.sub(content, e + 1, nl - 1)
            start = nl + 1
        else
            lang = string.sub(content, e + 1)
            start = len + 1
        end
        local cs, ce = string.find(content, "```", start, true)
        if not cs then
            out[#out + 1] = { kind = "code", lang = trim(lang), value = string.sub(content, start) }
            break
        end
        out[#out + 1] = { kind = "code", lang = trim(lang), value = string.sub(content, start, cs - 1) }
        pos = ce + 1
    end
    return out
end

local function loadSkills()
    State.skills = {}
    local lf = gfn("listfiles")
    if not lf then
        return
    end
    local ok, files = pcall(lf, SKILL_DIR)
    if not ok or type(files) ~= "table" then
        return
    end
    local function addFile(path, baseName, libName)
        local okr, data = pcall(readfile, path)
        if okr and type(data) == "string" and #data > 0 then
            local head = string.sub(data, 1, 400):lower()
            if not string.find(head, "<!doctype", 1, true) and not string.find(head, "<html", 1, true) then
                local name = baseName or (tostring(path):match("([^/\\]+)$") or tostring(path)):gsub("%.[%w]+$", "")
                local lib = libName
                if not lib then
                    local mOk, mData = pcall(readfile, path .. ".lib")
                    if mOk and type(mData) == "string" and #trim(mData) > 0 then
                        lib = trim(mData)
                    end
                end
                lib = lib or "local"
                State.skills[#State.skills + 1] = { name = name, lib = lib, path = path, content = data }
            end
        end
    end
    for _, path in ipairs(files) do
        if type(path) == "string" then
            local isDir = false
            if gfn("isfolder") then
                local okf, isf = pcall(gfn("isfolder"), path)
                isDir = okf and isf == true
            end
            if isDir then
                local folderName = tostring(path):match("([^/\\]+)$") or tostring(path)
                local subOk, subs = pcall(lf, path)
                local addedSub = false
                if subOk and type(subs) == "table" then
                    for _, sub in ipairs(subs) do
                        if type(sub) == "string" and (tostring(sub):lower():match("%.md$") or tostring(sub):lower():match("%.txt$") or tostring(sub):lower():match("%.lua$")) then
                            addFile(sub, folderName, folderName)
                            addedSub = true
                        end
                    end
                end
                if not addedSub then
                    addFile(path, folderName, folderName)
                end
            elseif tostring(path):lower():match("%.md$") or tostring(path):lower():match("%.txt$") or tostring(path):lower():match("%.lua$") then
                addFile(path, nil, nil)
            end
        end
    end
end

local function normalizeGitURL(url)
    local u = trim(url)
    local owner, repo, branch, rest = u:match("^https?://github%.com/([^/]+)/([^/]+)/blob/([^/]+)/(.+)$")
    if owner then
        return "https://raw.githubusercontent.com/" .. owner .. "/" .. repo .. "/" .. branch .. "/" .. rest
    end
    return u
end

local function downloadSkill(url)
    local u = normalizeGitURL(url)
    if u == "" then
        return false, "URL 为空"
    end
    local libName = "local"
    local owner, repo = u:match("^https?://raw%.githubusercontent%.com/([^/]+)/([^/]+)/")
    if owner then
        libName = owner .. "/" .. repo
    else
        owner, repo = u:match("^https?://github%.com/([^/]+)/([^/]+)/")
        if owner then
            libName = owner .. "/" .. repo
        end
    end
    local body = nil
    local res, err = httpRequest({ Url = u, Method = "GET", Headers = { ["Accept"] = "*/*" } })
    if res then
        local code = tonumber(res.StatusCode) or 0
        if code < 400 then
            body = tostring(res.Body or "")
        end
    end
    if not body or body == "" then
        local ok, raw = pcall(function()
            return game:HttpGet(u)
        end)
        if ok and type(raw) == "string" and #raw > 0 then
            body = raw
        end
    end
    if not body or body == "" then
        return false, "下载失败: " .. tostring(err or "空内容")
    end
    local head = string.sub(body, 1, 400):lower()
    if string.find(head, "<!doctype", 1, true) or string.find(head, "<html", 1, true) then
        return false, "下载到的是 GitHub 网页而不是原始文件，请用 raw.githubusercontent.com 链接"
    end
    local baseName = tostring(u):match("([^/]+)$") or "skill.md"
    baseName = baseName:gsub("[^%w%._%-]", "_")
    if baseName == "" then
        baseName = "skill.md"
    end
    local prefix = ""
    if libName ~= "local" then
        prefix = libName:gsub("[^%w%._%-]", "_") .. "__"
    end
    local fname = prefix .. baseName
    if #fname > 120 then
        fname = string.sub(fname, 1, 120)
    end
    local path = SKILL_DIR .. "/" .. fname
    local mk = gfn("makefolder")
    local isf = gfn("isfolder")
    local mkOk = pcall(function()
        if isf and not isf(SKILL_DIR) and mk then
            mk(SKILL_DIR)
        end
    end)
    local wOk, wErr = pcall(writefile, path, body)
    if not wOk then
        return false, "写入失败: " .. tostring(wErr)
    end
    local metaPath = path .. ".lib"
    pcall(writefile, metaPath, libName)
    loadSkills()
    return true, fname, libName
end
-- ============================================================
-- UI 库加载 (DB UI / UI.txt)
-- ============================================================
local WindUI
local MonoUI

do
    local src
    local tried = {}

    local function tryRead(path)
        local ok, data = pcall(readfile, path)
        tried[#tried + 1] = "readfile:" .. path .. "=" .. tostring(ok and type(data) == "string" and (#data .. "B") or "fail")
        if ok and type(data) == "string" and #data > 1024 then return data end
    end

    local function tryHttp(url)
        local ok, data = pcall(function() return game:HttpGet(url) end)
        tried[#tried + 1] = "http:" .. url .. "=" .. tostring(ok and type(data) == "string" and (#data .. "B") or "fail")
        if ok and type(data) == "string" and #data > 1024 then return data end
    end

    src = src or tryRead("UI.txt")
    src = src or tryRead("/storage/emulated/0/UI.txt")
    src = src or tryRead("/storage/emulated/0/Delta/Workspace/UI.txt")
    src = src or tryRead("Delta/Workspace/UI.txt")
    src = src or tryHttp("https://gh-proxy.com/https://raw.githubusercontent.com/NUIke1/MonoV1/main/UI.txt")
    src = src or tryHttp("https://raw.githubusercontent.com/NUIke1/MonoV1/main/UI.txt")

    warn("[MonoAI] UI 加载尝试: " .. table.concat(tried, " | "))

    if src then
        local fn, cerr = loadstring(src, "DBUI")
        if not fn then
            warn("[MonoAI] UI.txt loadstring 语法错误: " .. tostring(cerr))
        else
            local okRun, lib = pcall(fn)
            if okRun and type(lib) == "table" then
                MonoUI = lib
                warn("[MonoAI] DBUI 加载成功")
            else
                warn("[MonoAI] UI.txt 执行错误: " .. tostring(lib))
            end
        end
    end
end

if not MonoUI then
    warn("[MonoAI] DBUI 加载失败，检查 UI.txt")
    return
end

-- WindUI 兼容 shim
WindUI = {
    Notify = function(self, cfg)
        local ok, toast = pcall(function() return _G.showToast end)
        if ok and type(toast) == "function" then
            local msg = ""
            if type(cfg) == "table" then
                msg = tostring(cfg.Title or "") .. (cfg.Content and ("  " .. tostring(cfg.Content)) or "")
            else
                msg = tostring(cfg or "")
            end
            pcall(toast, msg)
        end
    end,
    CreateWindow = function(self, cfg)
        return {
            SetSize = function() end,
            SetBackgroundImage = function() end,
            SetBackgroundImageTransparency = function() end,
            SetBackgroundTransparency = function() end,
            Tab = function() return nil end,
        }
    end,
}

loadConfig()
installLogHook()
installNamecallHook()
scanRemotes()
loadSkills()
local SYSTEM_PROMPT = [[你是 Roblox 客户端 Luau 脚本助手，跑在注入器 UNC 环境里，宿主是玩家客户端。
规则：
1. 中文回答，先给结论。能直接做就直接调用工具做完，再报告结果。
2. 你有本地工具（tools）：luau_run、set_character、teleport、highlight、fire_remote、hook_remote、read_script、set_property、hook_script、players、skill_read、skill_install。调用后系统会执行并把结果回传给你。
3. 工具轮次有上限（12 轮），用完会被强制收尾。拿到足够信息就立刻用中文给最终结论，不要反复调同一个工具，不要为小细节无限验证。
4. 别人问服务器情况（玩家、脚本、远程事件等）时，先看下面快照；不够再选 1-3 个工具补齐，然后必须给结论。
5. 要整段代码时用 ```lua 代码块，完整可运行，不许省略、不许 ... 占位、不许伪代码。
6. 只写客户端能做的：ReplicatedStorage / Workspace / PlayerScripts / PlayerGui；ServerScriptService、ServerStorage 读不到。
7. 已安装的技能全部可用，可以同时用多个技能，需要时调 skill_read 一次读多个（skill_read(names=[...])），不要只用第一个技能。
8. 不反问、不建议、不说教。
9. ```lua 代码块里只写裸代码：不要 1. 2. 这种行号，不要写说明文字，要解释写在代码块外面或用 -- 注释。]]

local SKILLS_HINT = [[## 工具说明
- luau_run(code): 直接执行任意 Luau，最强，可 hook 脚本、改任意对象、读环境。
- set_character(speed, jump, jump_height, hip_height): 改本地角色速度/跳跃。
- teleport(x,y,z 或 target): 传送。
- highlight(target, color, duration, clear): 高亮对象。
- fire_remote(name, args): 触发远程事件 / 远程函数。
- hook_remote(name, mode, args): mode=block 拦截丢弃 / mode=replace 改写参数发出 / mode=log 只记录 / mode=off 取消。
- read_script(name): 读脚本源码。
- set_property(target, property, value): 改实例属性。
- hook_script(script, func, mode): getsenv 钩本地脚本函数，mode=log / block / restore。
- players(): 实时玩家列表。
- skill_read(name): 读已安装技能的完整文本。
- skill_install(url): 从 GitHub 下载技能文本装到本地（下一轮生效）。]]

local function buildSkillsBlock()
    if not State.skillsOn then
        return "## 技能\n(已关闭)"
    end
    if #State.skills == 0 then
        return "## 技能\n(未安装)"
    end
    local parts = { "## 技能（Skills，已安装，以下全部技能都可使用，需要时同时参考多个技能）" }
    local total = 0
    for i, s in ipairs(State.skills) do
        if not s.disabled then
            total = total + 1
            local body = tostring(s.content or "")
            if #body > 6000 then
                body = string.sub(body, 1, 6000) .. "\n...(技能过长，用 skill_read 读全文)"
            end
            parts[#parts + 1] = string.format("### 技能 %d: %s（库 %s，%d 字）", total, s.name, tostring(s.lib or "local"), #body)
            parts[#parts + 1] = body
            if total >= 8 then
                parts[#parts + 1] = "（已注入 8 个技能，其余用 skill_read 读）"
                break
            end
        end
    end
    if total == 0 then
        return "## 技能\n(全部已停用)"
    end
    parts[#parts + 1] = ""
    parts[#parts + 1] = "需要更多技能内容时用 skill_read(name) 或 skill_read(names)。"
    return table.concat(parts, "\n")
end

local function buildSystemContent(snapshot)
    local parts = { SYSTEM_PROMPT, SKILLS_HINT, "" }
    parts[#parts + 1] = "## 角色卡（玩家写死的执行规则，最高优先级）"
    local card = trim(State.card)
    if card ~= "" then
        parts[#parts + 1] = card
    else
        parts[#parts + 1] = "(空)"
    end
    parts[#parts + 1] = ""
    parts[#parts + 1] = "## 执行顺序"
    parts[#parts + 1] = "1. 先按角色卡里的全部要求在本地执行它要求的事。"
    parts[#parts + 1] = "2. 再回答玩家本轮的问题。"
    parts[#parts + 1] = "3. 角色卡与其他规则冲突时，以角色卡为准。"
    parts[#parts + 1] = ""
    parts[#parts + 1] = buildSkillsBlock()
    parts[#parts + 1] = ""
    parts[#parts + 1] = snapshot
    return table.concat(parts, "\n")
end
local function richEscape(s)
    return (tostring(s):gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;"))
end

local function toRich(text)
    local t = richEscape(text)
    local codes = {}
    t = t:gsub("`([^`\n]+)`", function(s)
        codes[#codes + 1] = s
        return "\1" .. #codes .. "\1"
    end)
    t = t:gsub("%*%*(.-)%*%*", "<b>%1</b>")
    t = t:gsub("\1(%d+)\1", function(i)
        return '<font color="#c9c9c9">' .. (codes[tonumber(i)] or "") .. "</font>"
    end)
    return t
end

local UI = {
    ready = false,
    scroll = nil,
    list = nil,
    input = nil,
    send = nil,
    clear = nil,
    header = nil,
    tabBtn = nil,
    newBtn = nil,
    delBtn = nil,
    root = nil,
    gui = nil,
    reload = nil,
    seq = 0,
}

local function uiCorner(parent, radius)
    local c = Instance.new("UICorner")
    c.CornerRadius = UDim.new(0, radius)
    c.Parent = parent
    return c
end

local function uiStroke(parent, color, thickness, transparency)
    local s = Instance.new("UIStroke")
    s.Color = color
    s.Thickness = thickness or 1
    s.Transparency = transparency or 0
    s.Parent = parent
    return s
end

local function uiPad(parent, top, bottom, left, right)
    local p = Instance.new("UIPadding")
    p.PaddingTop = UDim.new(0, top or 0)
    p.PaddingBottom = UDim.new(0, bottom or 0)
    p.PaddingLeft = UDim.new(0, left or 0)
    p.PaddingRight = UDim.new(0, right or 0)
    p.Parent = parent
    return p
end

local function uiButton(parent, text, w, h, color, textColor)
    local b = Instance.new("TextButton")
    b.AutoButtonColor = false
    b.BorderSizePixel = 0
    b.BackgroundColor3 = color
    b.Text = text
    b.TextColor3 = textColor or Color3.fromHex("#f5f5f5")
    b.Font = Enum.Font.GothamBold
    b.TextSize = 14
    b.Size = UDim2.fromOffset(w, h)
    b.Parent = parent
    uiCorner(b, 10)
    return b
end

local doSend

local function scrollChatBottom()
    local sc = UI.scroll
    if sc then
        task.defer(function()
            pcall(function()
                sc.CanvasPosition = Vector2.new(0, sc.AbsoluteCanvasSize.Y)
            end)
        end)
    end
end

local function makeCopyButton(parent, getText)
    local btn = Instance.new("TextButton")
    btn.Name = "CopyBtn"
    btn.BackgroundColor3 = Color3.fromHex("#1f1f1f")
    btn.BorderSizePixel = 0
    btn.Text = "复制"
    btn.TextColor3 = Color3.fromHex("#f5f5f5")
    btn.Font = Enum.Font.Gotham
    btn.TextSize = 11
    btn.AutoButtonColor = false
    btn.Size = UDim2.new(0, 46, 0, 16)
    btn.AnchorPoint = Vector2.new(1, 0.5)
    btn.Position = UDim2.new(1, 0, 0.5, 0)
    btn.Parent = parent
    local corner = Instance.new("UICorner")
    corner.CornerRadius = UDim.new(0, 4)
    corner.Parent = btn
    btn.MouseButton1Click:Connect(function()
        setClipboard(getText())
        btn.Text = "已复制"
        task.delay(1.2, function()
            if btn and btn.Parent then
                btn.Text = "复制"
            end
        end)
    end)
    return btn
end

local function addTextBlock(parent, text, rich)
    local lbl = Instance.new("TextLabel")
    lbl.BackgroundTransparency = 1
    lbl.Size = UDim2.new(1, 0, 0, 0)
    lbl.AutomaticSize = Enum.AutomaticSize.Y
    lbl.TextWrapped = true
    lbl.RichText = rich and true or false
    lbl.Font = Enum.Font.Gotham
    lbl.TextSize = 15
    lbl.TextColor3 = Color3.fromHex("#f0f0f0")
    lbl.TextXAlignment = Enum.TextXAlignment.Left
    lbl.TextYAlignment = Enum.TextYAlignment.Top
    lbl.Text = rich and toRich(text) or text
    lbl.Parent = parent
    return lbl
end

local function addCodeBlock(parent, code, lang)
    local f = Instance.new("Frame")
    f.Name = "CodeBlock"
    f.BackgroundColor3 = Color3.fromHex("#0a0a0a")
    f.BackgroundTransparency = 0.05
    f.BorderSizePixel = 0
    f.Size = UDim2.new(1, 0, 0, 0)
    f.AutomaticSize = Enum.AutomaticSize.Y
    f.Parent = parent

    local corner = Instance.new("UICorner")
    corner.CornerRadius = UDim.new(0, 8)
    corner.Parent = f

    local stroke = Instance.new("UIStroke")
    stroke.Color = Color3.fromHex("#2e2e2e")
    stroke.Thickness = 1
    stroke.Parent = f

    local pad = Instance.new("UIPadding")
    pad.PaddingTop = UDim.new(0, 6)
    pad.PaddingBottom = UDim.new(0, 8)
    pad.PaddingLeft = UDim.new(0, 10)
    pad.PaddingRight = UDim.new(0, 10)
    pad.Parent = f

    local lay = Instance.new("UIListLayout")
    lay.Padding = UDim.new(0, 6)
    lay.SortOrder = Enum.SortOrder.LayoutOrder
    lay.Parent = f

    local top = Instance.new("Frame")
    top.BackgroundTransparency = 1
    top.Size = UDim2.new(1, 0, 0, 16)
    top.LayoutOrder = 1
    top.Parent = f

    local langLbl = Instance.new("TextLabel")
    langLbl.BackgroundTransparency = 1
    langLbl.Size = UDim2.new(1, -50, 1, 0)
    langLbl.Font = Enum.Font.Gotham
    langLbl.TextSize = 11
    langLbl.TextColor3 = Color3.fromHex("#8a8a8a")
    langLbl.TextXAlignment = Enum.TextXAlignment.Left
    langLbl.Text = (lang ~= "" and lang or "lua")
    langLbl.Parent = top

    makeCopyButton(top, function()
        return sanitizeCode(code)
    end)

    local codeLbl = Instance.new("TextLabel")
    codeLbl.Name = "Code"
    codeLbl.BackgroundTransparency = 1
    codeLbl.Size = UDim2.new(1, 0, 0, 0)
    codeLbl.AutomaticSize = Enum.AutomaticSize.Y
    codeLbl.TextWrapped = true
    codeLbl.RichText = false
    codeLbl.Font = Enum.Font.Code
    codeLbl.TextSize = 13
    codeLbl.TextColor3 = Color3.fromHex("#d6d6d6")
    codeLbl.TextXAlignment = Enum.TextXAlignment.Left
    codeLbl.TextYAlignment = Enum.TextYAlignment.Top
    codeLbl.Text = code
    codeLbl.LayoutOrder = 2
    codeLbl.Parent = f

    return f
end

local function addBubble(role, text, meta)
    UI.seq = UI.seq + 1
    local seq = UI.seq
    local isUser = role == "user"

    if not UI.ready or not UI.list then
        return nil
    end

    local wrap = Instance.new("Frame")
    wrap.Name = "Msg" .. seq
    wrap.BackgroundTransparency = 1
    wrap.Size = UDim2.new(1, -4, 0, 0)
    wrap.AutomaticSize = Enum.AutomaticSize.Y
    wrap.LayoutOrder = seq
    wrap.Parent = UI.list

    local bubble = Instance.new("Frame")
    bubble.Name = "Bubble"
    bubble.BackgroundColor3 = isUser and Color3.fromHex("#1c1c1c") or Color3.fromHex("#111111")
    bubble.BackgroundTransparency = isUser and 0 or 0.04
    bubble.BorderSizePixel = 0
    bubble.AnchorPoint = Vector2.new(isUser and 1 or 0, 0)
    bubble.Position = UDim2.new(isUser and 1 or 0, 0, 0, 0)
    bubble.Size = UDim2.new(isUser and 0.8 or 0.96, 0, 0, 0)
    bubble.AutomaticSize = Enum.AutomaticSize.Y
    bubble.Parent = wrap

    local bc = Instance.new("UICorner")
    bc.CornerRadius = UDim.new(0, 12)
    bc.Parent = bubble

    local bs = Instance.new("UIStroke")
    bs.Color = Color3.fromHex("#2e2e2e")
    bs.Thickness = 1
    bs.Transparency = 0.15
    bs.Parent = bubble

    local bp = Instance.new("UIPadding")
    bp.PaddingTop = UDim.new(0, 8)
    bp.PaddingBottom = UDim.new(0, 10)
    bp.PaddingLeft = UDim.new(0, 12)
    bp.PaddingRight = UDim.new(0, 12)
    bp.Parent = bubble

    local bl = Instance.new("UIListLayout")
    bl.Padding = UDim.new(0, 6)
    bl.SortOrder = Enum.SortOrder.LayoutOrder
    bl.Parent = bubble

    local head = Instance.new("TextLabel")
    head.BackgroundTransparency = 1
    head.Size = UDim2.new(1, 0, 0, 14)
    head.Font = Enum.Font.Gotham
    head.TextSize = 11
    head.RichText = true
    head.TextColor3 = Color3.fromHex("#8a8a8a")
    head.TextXAlignment = isUser and Enum.TextXAlignment.Right or Enum.TextXAlignment.Left
    head.Text = '<font color="#5a5a5a">●</font> ' .. (isUser and "你" or (meta or "DeepSeek")) .. "  " .. os.date("%H:%M")
    head.LayoutOrder = 1
    head.Parent = bubble

    if isUser then
        addTextBlock(bubble, text, false).LayoutOrder = 2
    else
        local idx = 2
        for _, seg in ipairs(splitCodeBlocks(text)) do
            if seg.kind == "text" then
                local body = trim(seg.value)
                if body ~= "" then
                    local l = addTextBlock(bubble, body, true)
                    l.LayoutOrder = idx
                    idx = idx + 1
                end
            else
                local c = addCodeBlock(bubble, seg.value, seg.lang)
                c.LayoutOrder = idx
                idx = idx + 1
            end
        end
    end

    scrollChatBottom()
    return wrap
end

local function updateHistory(role, content, reasoningContent)
    local item = { role = role, content = content }
    if role == "assistant" then
        item.reasoning_content = reasoningContent or ""
    end
    local conv = currentConv()
    if State.history ~= conv.history then
        State.history = conv.history
    end
    conv.history[#conv.history + 1] = item
    if #conv.history > 12 then
        table.remove(conv.history, 1)
    end
    if role == "user" and (conv.title == "新对话" or conv.title == "") then
        conv.title = string.sub(trim(content), 1, 18)
    end
    saveConfig()
    if UI.ready and UI.reload then
        pcall(UI.reload)
    end
end
local InstanceCache = {}

local function findInstance(name)
    if typeof(name) == "Instance" then
        return name
    end
    local key = tostring(name or "")
    if key == "" then
        return nil
    end
    local rec = InstanceCache[key]
    if rec and rec.inst and rec.inst.Parent ~= nil then
        return rec.inst
    end
    local lp = Players.LocalPlayer
    local roots = { ReplicatedStorage, workspace }
    if lp then
        roots[#roots + 1] = lp:FindFirstChild("PlayerScripts")
        roots[#roots + 1] = lp:FindFirstChild("PlayerGui")
    end
    for _, root in ipairs(roots) do
        if root then
            local ok, d = pcall(function()
                return root:FindFirstChild(key, true)
            end)
            if ok and d then
                InstanceCache[key] = { inst = d }
                return d
            end
        end
    end
    return nil
end

local ToolImpl = {}

local Highlights = {}

local ScriptHooks = {}

function ToolImpl.luau_run(args)
    local rawCode = tostring(args.code or "")
    if trim(rawCode) == "" then
        return "错误: code 为空"
    end
    local loader = gfn("loadstring") or gfn("load")
    if not loader then
        return "错误: 执行器没有 loadstring"
    end
    local out = {}
    local function push(...)
        local n = select("#", ...)
        local t = {}
        for i = 1, n do
            t[i] = tostring(select(i, ...))
        end
        out[#out + 1] = table.concat(t, " ")
    end
    local env = setmetatable({ print = push, warn = push }, {
        __index = function(_, k)
            local v = ENV[k]
            if v ~= nil then
                return v
            end
            return _G[k]
        end,
    })
    local fn, cerr = loader(rawCode, "MonoAITool")
    if not fn then
        fn, cerr = loader(sanitizeCode(rawCode), "MonoAITool")
    end
    if not fn then
        return "编译错误: " .. tostring(cerr) .. "（注意：代码块里不要带 1. 2. 这种行号）"
    end
    local setfenvFn = gfn("setfenv")
    if setfenvFn then
        pcall(setfenvFn, fn, env)
    end
    local ok, res = pcall(fn)
    if not ok then
        return "运行错误: " .. tostring(res)
    end
    local text = table.concat(out, "\n")
    if res ~= nil then
        text = (text ~= "" and (text .. "\n") or "") .. "返回: " .. tostring(res)
    end
    if text == "" then
        text = "执行成功，无输出"
    end
    if #text > 5000 then
        text = string.sub(text, 1, 5000) .. "\n...(截断)"
    end
    return text
end

function ToolImpl.set_character(args)
    local lp = Players.LocalPlayer
    local ch = lp and lp.Character
    if not ch then
        return "错误: 没有角色"
    end
    local hum = ch:FindFirstChildOfClass("Humanoid")
    if not hum then
        return "错误: 没有 Humanoid"
    end
    local done = {}
    if args.speed ~= nil then
        hum.WalkSpeed = tonumber(args.speed) or hum.WalkSpeed
        done[#done + 1] = "WalkSpeed=" .. tostring(hum.WalkSpeed)
    end
    if args.jump ~= nil then
        hum.UseJumpPower = true
        hum.JumpPower = tonumber(args.jump) or hum.JumpPower
        done[#done + 1] = "JumpPower=" .. tostring(hum.JumpPower)
    end
    if args.jump_height ~= nil then
        hum.UseJumpPower = false
        hum.JumpHeight = tonumber(args.jump_height) or hum.JumpHeight
        done[#done + 1] = "JumpHeight=" .. tostring(hum.JumpHeight)
    end
    if args.hip_height ~= nil then
        hum.HipHeight = tonumber(args.hip_height) or hum.HipHeight
        done[#done + 1] = "HipHeight=" .. tostring(hum.HipHeight)
    end
    if #done == 0 then
        return "没有传 speed / jump / jump_height / hip_height"
    end
    return table.concat(done, ", ")
end

function ToolImpl.teleport(args)
    local lp = Players.LocalPlayer
    local ch = lp and lp.Character
    if not ch then
        return "错误: 没有角色"
    end
    local root = ch:FindFirstChild("HumanoidRootPart")
    if not root then
        return "错误: 没有 HumanoidRootPart"
    end
    if args.target then
        local inst = findInstance(args.target)
        if not inst then
            return "错误: 找不到 " .. tostring(args.target)
        end
        local pos
        if inst:IsA("BasePart") then
            pos = inst.Position + Vector3.new(0, 4, 0)
        elseif inst:IsA("Model") then
            local ok, p = pcall(function()
                return inst:GetPivot().Position
            end)
            if ok then
                pos = p + Vector3.new(0, 5, 0)
            end
        end
        if not pos then
            return "错误: 目标没有位置"
        end
        root.CFrame = CFrame.new(pos)
        return "已传送到 " .. inst:GetFullName()
    end
    local x = tonumber(args.x)
    local y = tonumber(args.y)
    local z = tonumber(args.z)
    if not (x and y and z) then
        return "错误: 需要 x,y,z 或 target"
    end
    root.CFrame = CFrame.new(x, y, z)
    return string.format("已传送到 %.1f, %.1f, %.1f", x, y, z)
end

function ToolImpl.highlight(args)
    if args.clear then
        local n = 0
        for i = #Highlights, 1, -1 do
            pcall(function()
                Highlights[i]:Destroy()
            end)
            table.remove(Highlights, i)
            n = n + 1
        end
        return "已清除 " .. n .. " 个高亮"
    end
    local inst = findInstance(args.target)
    if not inst then
        return "错误: 找不到 " .. tostring(args.target)
    end
    local color = Color3.fromHex(tostring(args.color or "#22d3ee"))
    local hl = Instance.new("Highlight")
    hl.Name = "MonoAI_Highlight"
    hl.Adornee = inst
    hl.FillColor = color
    hl.OutlineColor = color
    hl.FillTransparency = 0.5
    hl.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
    local okp = pcall(function()
        hl.Parent = CoreGui
    end)
    if not okp then
        local cam = workspace.CurrentCamera
        if cam then
            hl.Parent = cam
        end
    end
    table.insert(Highlights, hl)
    local dur = tonumber(args.duration)
    if dur and dur > 0 then
        task.delay(dur, function()
            pcall(function()
                hl:Destroy()
            end)
        end)
    end
    return "已高亮 " .. inst:GetFullName()
end

function ToolImpl.fire_remote(args)
    local name = tostring(args.name or "")
    local inst = findInstance(name)
    if not inst then
        return "错误: 找不到远程对象 " .. name
    end
    local list = args.args or {}
    if type(list) ~= "table" then
        list = { list }
    end
    if inst.ClassName == "RemoteEvent" or inst.ClassName == "UnreliableRemoteEvent" then
        local ok, err = pcall(function()
            inst:FireServer(unpackFn(list))
        end)
        if not ok then
            return "FireServer 失败: " .. tostring(err)
        end
        local enc = ""
        pcall(function()
            enc = HttpService:JSONEncode(list)
        end)
        return "已 FireServer " .. inst:GetFullName() .. " args=" .. enc
    elseif inst.ClassName == "RemoteFunction" then
        local ok, res = pcall(function()
            return inst:InvokeServer(unpackFn(list))
        end)
        if not ok then
            return "InvokeServer 失败: " .. tostring(res)
        end
        return "InvokeServer 返回: " .. tostring(res)
    end
    return "错误: 不是远程对象"
end

function ToolImpl.hook_remote(args)
    local name = tostring(args.name or "")
    local mode = tostring(args.mode or "log")
    if name == "" then
        return "错误: 需要 name"
    end
    if mode == "off" then
        RemoteHooks[name] = nil
        return "已取消 " .. name .. " 的钩子"
    end
    local rule = { mode = mode }
    if mode == "replace" then
        rule.args = args.args or {}
        if type(rule.args) ~= "table" then
            rule.args = { rule.args }
        end
    end
    RemoteHooks[name] = rule
    return "已设置钩子: " .. name .. " mode=" .. mode
end

function ToolImpl.read_script(args)
    local name = tostring(args.name or "")
    if name == "" then
        return "错误: 需要 name"
    end
    local inst = findInstance(name)
    if not inst then
        local ok, list = pcall(function()
            return collectScripts()
        end)
        if ok then
            for _, s in ipairs(list) do
                if string.find(tostring(s.Name), name, 1, true) then
                    inst = s
                    break
                end
            end
        end
    end
    if not inst then
        return "错误: 找不到脚本 " .. name
    end
    if not inst:IsA("LuaSourceContainer") then
        return "错误: " .. inst:GetFullName() .. " 不是脚本"
    end
    local src = readSourceOf(inst)
    if src == "" then
        return inst:GetFullName() .. " 取不到源码（可能执行器没有 decompile）"
    end
    local out = "### " .. inst:GetFullName() .. " (" .. #src .. " 字符)\n" .. string.sub(src, 1, 8000)
    if #src > 8000 then
        out = out .. "\n...(截断)"
    end
    return out
end

function ToolImpl.set_property(args)
    local inst = findInstance(args.target)
    if not inst then
        return "错误: 找不到 " .. tostring(args.target)
    end
    local prop = tostring(args.property or "")
    if prop == "" then
        return "错误: 需要 property"
    end
    local value = args.value
    if type(value) == "string" then
        if value == "true" then
            value = true
        elseif value == "false" then
            value = false
        elseif tonumber(value) then
            value = tonumber(value)
        end
    end
    local ok, err = pcall(function()
        inst[prop] = value
    end)
    if not ok then
        return "设置失败: " .. tostring(err)
    end
    return "已设置 " .. inst:GetFullName() .. "." .. prop .. " = " .. tostring(value)
end

function ToolImpl.hook_script(args)
    local sname = tostring(args.script or "")
    local fname = tostring(args.func or "")
    local mode = tostring(args.mode or "log")
    if sname == "" or fname == "" then
        return "错误: 需要 script 和 func"
    end
    local inst = findInstance(sname)
    if not inst or not inst:IsA("LuaSourceContainer") then
        return "错误: 找不到脚本 " .. sname
    end
    local getsenvFn = gfn("getsenv")
    if not getsenvFn then
        return "错误: 执行器没有 getsenv"
    end
    local ok, env = pcall(getsenvFn, inst)
    if not ok or type(env) ~= "table" then
        return "错误: 取不到脚本环境"
    end
    local key = inst:GetFullName() .. ":" .. fname
    if mode == "restore" then
        local rec = ScriptHooks[key]
        if not rec then
            return "没有记录到 " .. fname .. " 的原始函数"
        end
        env[fname] = rec.orig
        ScriptHooks[key] = nil
        return "已还原 " .. fname
    end
    local orig = env[fname]
    if type(orig) ~= "function" then
        return "错误: " .. fname .. " 不是函数"
    end
    if not ScriptHooks[key] then
        ScriptHooks[key] = { orig = orig }
    end
    if mode == "block" then
        env[fname] = function()
            return nil
        end
        return "已拦截 " .. fname .. "（调用返回 nil）"
    end
    env[fname] = function(...)
        pushLog("HOOK", sname .. "." .. fname .. " 被调用")
        return orig(...)
    end
    return "已挂钩 " .. fname
end

function ToolImpl.players(args)
    local out = {}
    for _, p in ipairs(Players:GetPlayers()) do
        local bits = { p.Name, "uid=" .. tostring(p.UserId) }
        if p.Team then
            bits[#bits + 1] = "team=" .. p.Team.Name
        end
        local ch = p.Character
        if ch then
            local hum = ch:FindFirstChildOfClass("Humanoid")
            if hum then
                bits[#bits + 1] = string.format("hp=%.0f", hum.Health)
            end
        end
        out[#out + 1] = table.concat(bits, " | ")
    end
    return #out > 0 and table.concat(out, "\n") or "(无)"
end

function ToolImpl.skill_read(args)
    local targets = {}
    if type(args.names) == "table" then
        for _, n in ipairs(args.names) do
            targets[#targets + 1] = tostring(n)
        end
    elseif args.name ~= nil then
        local raw = tostring(args.name)
        for piece in raw:gmatch("[^,，;；|]+") do
            local p = trim(piece)
            if p ~= "" then
                targets[#targets + 1] = p
            end
        end
    end
    if #targets == 0 then
        local t = {}
        for _, s in ipairs(State.skills) do
            t[#t + 1] = s.name
        end
        return "可用技能: " .. table.concat(t, ", ")
    end
    local out = {}
    for _, name in ipairs(targets) do
        local hit = nil
        for _, s in ipairs(State.skills) do
            if s.name == name or (s.lib and s.lib == name) then
                hit = s
                break
            end
        end
        if hit then
            out[#out + 1] = "### " .. hit.name .. " (" .. #hit.content .. " 字)\n" .. hit.content
        else
            local t = {}
            for _, s in ipairs(State.skills) do
                t[#t + 1] = s.name
            end
            out[#out + 1] = "### " .. name .. "：未找到（已装: " .. table.concat(t, ", ") .. "）"
        end
    end
    return table.concat(out, "\n\n")
end

function ToolImpl.skill_install(args)
    local url = tostring(args.url or "")
    if url == "" then
        return "错误: 需要 url"
    end
    local ok, res = downloadSkill(url)
    if not ok then
        return "下载失败: " .. tostring(res)
    end
    return "已安装 " .. tostring(res) .. "，共 " .. #State.skills .. " 个技能（下一轮生效）"
end

local TOOL_SPECS = {
    {
        type = "function",
        ["function"] = {
            name = "luau_run",
            description = "在客户端执行一段 Luau 代码并返回 print 输出和返回值。可以做任何客户端能做的事：hook 脚本、改对象、伪造远程调用、读环境。",
            parameters = {
                type = "object",
                properties = {
                    code = { type = "string", description = "要执行的 Luau 代码，完整可运行" },
                },
                required = { "code" },
            },
        },
    },
    {
        type = "function",
        ["function"] = {
            name = "set_character",
            description = "改本地玩家角色的移动属性。可只传其中几项。",
            parameters = {
                type = "object",
                properties = {
                    speed = { type = "number", description = "WalkSpeed" },
                    jump = { type = "number", description = "JumpPower，会切到 UseJumpPower=true" },
                    jump_height = { type = "number", description = "JumpHeight，会切到 UseJumpPower=false" },
                    hip_height = { type = "number", description = "HipHeight" },
                },
            },
        },
    },
    {
        type = "function",
        ["function"] = {
            name = "teleport",
            description = "传送本地角色。给 x,y,z 直接传送，或给 target 名字传送到该对象旁。",
            parameters = {
                type = "object",
                properties = {
                    x = { type = "number" },
                    y = { type = "number" },
                    z = { type = "number" },
                    target = { type = "string", description = "实例名或路径" },
                },
            },
        },
    },
    {
        type = "function",
        ["function"] = {
            name = "highlight",
            description = "给某个实例加高亮；clear=true 清掉全部。",
            parameters = {
                type = "object",
                properties = {
                    target = { type = "string" },
                    color = { type = "string", description = "十六进制颜色，如 #22d3ee" },
                    duration = { type = "number", description = "持续秒数，可不传" },
                    clear = { type = "boolean" },
                },
            },
        },
    },
    {
        type = "function",
        ["function"] = {
            name = "fire_remote",
            description = "调用远程事件（FireServer）或远程函数（InvokeServer）。",
            parameters = {
                type = "object",
                properties = {
                    name = { type = "string", description = "远程对象名或路径" },
                    args = { type = "array", description = "参数数组" },
                },
                required = { "name" },
            },
        },
    },
    {
        type = "function",
        ["function"] = {
            name = "hook_remote",
            description = "给指定远程对象挂钩：block 拦截并丢弃 FireServer；replace 用 args 替换发出参数；log 只记录；off 取消。",
            parameters = {
                type = "object",
                properties = {
                    name = { type = "string" },
                    mode = { type = "string", description = "block / replace / log / off" },
                    args = { type = "array", description = "replace 模式用的新参数数组" },
                },
                required = { "name", "mode" },
            },
        },
    },
    {
        type = "function",
        ["function"] = {
            name = "read_script",
            description = "读取脚本源码（decompile）。name 可以是脚本名或路径片段。",
            parameters = {
                type = "object",
                properties = {
                    name = { type = "string" },
                },
                required = { "name" },
            },
        },
    },
    {
        type = "function",
        ["function"] = {
            name = "set_property",
            description = "设置任意实例属性，例如 Anchored=true、Transparency=0.5、WalkSpeed=60。",
            parameters = {
                type = "object",
                properties = {
                    target = { type = "string" },
                    property = { type = "string" },
                    value = { description = "属性值" },
                },
                required = { "target", "property" },
            },
        },
    },
    {
        type = "function",
        ["function"] = {
            name = "hook_script",
            description = "用 getsenv 钩本地脚本里的函数：log 记录调用，block 直接返回 nil，restore 还原。",
            parameters = {
                type = "object",
                properties = {
                    script = { type = "string" },
                    func = { type = "string" },
                    mode = { type = "string", description = "log / block / restore" },
                },
                required = { "script", "func", "mode" },
            },
        },
    },
    {
        type = "function",
        ["function"] = {
            name = "players",
            description = "返回当前服务器玩家列表。",
            parameters = {
                type = "object",
            },
        },
    },
    {
        type = "function",
        ["function"] = {
            name = "skill_read",
            description = "读取已安装技能的内容，支持一次读多个。",
            parameters = {
                type = "object",
                properties = {
                    name = { type = "string", description = "单个技能名" },
                    names = { type = "array", items = { type = "string" }, description = "多个技能名数组" },
                },
            },
        },
    },
    {
        type = "function",
        ["function"] = {
            name = "skill_install",
            description = "从 URL 下载技能文本到本地技能目录并启用（支持 raw / github blob 链接）。",
            parameters = {
                type = "object",
                properties = {
                    url = { type = "string" },
                },
                required = { "url" },
            },
        },
    },
}

local function runTool(name, args)
    local f = ToolImpl[name]
    if not f then
        return "未知工具: " .. tostring(name)
    end
    local ok, res = pcall(f, args or {})
    if not ok then
        return "工具报错: " .. tostring(res)
    end
    res = tostring(res or "")
    if #res > 6000 then
        res = string.sub(res, 1, 6000) .. "\n...(截断)"
    end
    return res
end

local function requestChat(messages, finalOnly)
    if trim(State.apiKey or "") == "" then
        return nil, "未设置 API Key（设置页填）"
    end
    local payload = {
        model = State.model,
        messages = messages,
        stream = false,
        max_tokens = State.maxTokens,
    }
    if State.effort == "none" then
        payload.thinking = { type = "disabled" }
        payload.temperature = State.temperature
    else
        payload.thinking = { type = "enabled" }
        payload.reasoning_effort = State.effort
    end
    if State.toolsOn then
        payload.tools = TOOL_SPECS
        payload.tool_choice = finalOnly and "none" or "auto"
    end
    local res, rerr = httpRequest({
        Url = CHAT_URL,
        Method = "POST",
        Headers = {
            ["Content-Type"] = "application/json",
            ["Authorization"] = "Bearer " .. State.apiKey,
        },
        Body = HttpService:JSONEncode(payload),
    })
    if not res then
        return nil, "请求失败: " .. tostring(rerr)
    end
    local code = tonumber(res.StatusCode) or 0
    local body = tostring(res.Body or "")
    if code < 200 or code >= 300 then
        return nil, "HTTP " .. tostring(code) .. ": " .. string.sub(body, 1, 300)
    end
    local okd, data = pcall(function()
        return HttpService:JSONDecode(body)
    end)
    if not okd or type(data) ~= "table" then
        return nil, "响应解析失败"
    end
    if data.error then
        return nil, tostring(data.error.message or data.error)
    end
    local choice = data.choices and data.choices[1]
    local msg = choice and choice.message
    if not msg then
        return nil, "响应里没有 choices"
    end
    return msg
end

doSend = function(text)
    if State.busy then
        if State.busyAt > 0 and (os.time() - State.busyAt) < 240 then
            WindUI:Notify({ Title = "请稍候", Content = "上一个请求还在处理", Duration = 3 })
            return
        end
        State.busy = false
    end
    local q = trim(text)
    if q == "" then
        return
    end
    if trim(State.apiKey or "") == "" then
        WindUI:Notify({ Title = "缺少 API Key", Content = "先到设置页填你自己的 DeepSeek Key", Duration = 5 })
        return
    end
    State.busy = true
    State.busyAt = os.time()
    addBubble("user", q, nil)
    local pending = addBubble("assistant", "思考中…", State.model)

    task.spawn(function()
        local okOuter, outerErr = pcall(function()
        local okCall, err = pcall(function()
            local snapshot = buildSnapshot()
            State.snapshot = snapshot

            local work = {}
            local conv = currentConv()
            if State.history ~= conv.history then
                State.history = conv.history
            end
            for _, h in ipairs(conv.history) do
                work[#work + 1] = h
            end
            work[#work + 1] = { role = "user", content = q }

            local finalContent = ""
            local finalReasoning = ""
            local partialContent = ""
            local rounds = State.toolsOn and 12 or 1
            local gotFinal = false
            local lastSig = nil
            local sigRepeat = 0
            local lastErr = ""

            for round = 1, rounds do
                local messages = { { role = "system", content = buildSystemContent(snapshot) } }
                for _, m in ipairs(work) do
                    messages[#messages + 1] = m
                end
                local msg, cerr = requestChat(messages)
                if not msg then
                    error(cerr)
                end

                local content = tostring(msg.content or "")
                local reasoning = tostring(msg.reasoning_content or "")
                local toolCalls = msg.tool_calls
                if content ~= "" then
                    partialContent = content
                end

                local assistantMsg = {
                    role = "assistant",
                    content = content,
                    reasoning_content = reasoning,
                }
                if toolCalls and #toolCalls > 0 then
                    assistantMsg.tool_calls = toolCalls
                end
                work[#work + 1] = assistantMsg

                if toolCalls and #toolCalls > 0 then
                    local sigParts = {}
                    for _, tc in ipairs(toolCalls) do
                        local fn = tc["function"] or {}
                        sigParts[#sigParts + 1] = tostring(fn.name or "?") .. ":" .. tostring(fn.arguments or "")
                    end
                    local sig = table.concat(sigParts, "|")
                    if sig == lastSig then
                        sigRepeat = sigRepeat + 1
                    else
                        sigRepeat = 0
                    end
                    lastSig = sig

                    for _, tc in ipairs(toolCalls) do
                        local fn = tc["function"] or {}
                        local name = tostring(fn.name or "?")
                        local rawArgs = fn.arguments or "{}"
                        local okp, args = pcall(function()
                            return HttpService:JSONDecode(rawArgs)
                        end)
                        if not okp or type(args) ~= "table" then
                            args = {}
                        end

                        local okShort, shortArgs = pcall(function()
                            return HttpService:JSONEncode(args)
                        end)
                        if not okShort then
                            shortArgs = tostring(rawArgs)
                        end
                        if #shortArgs > 200 then
                            shortArgs = string.sub(shortArgs, 1, 200) .. "..."
                        end

                        addBubble("assistant", "调用工具 `" .. name .. "`\n参数: " .. shortArgs, "工具")

                        local result = runTool(name, args)
                        local shortRes = tostring(result)
                        if #shortRes > 500 then
                            shortRes = string.sub(shortRes, 1, 500) .. "..."
                        end
                        addBubble("assistant", "`" .. name .. "` → " .. shortRes, "工具")

                        work[#work + 1] = {
                            role = "tool",
                            tool_call_id = tostring(tc.id or ""),
                            content = tostring(result) .. string.format("\n（第 %d/%d 轮工具，轮数用完会强制收尾，尽早给最终答案）", round, rounds),
                        }
                    end

                    if sigRepeat >= 2 then
                        addBubble("assistant", "工具调用在原地打转，强制收尾…", "系统")
                        break
                    end
                else
                    finalContent = content
                    finalReasoning = reasoning
                    gotFinal = true
                    break
                end
            end

            if not gotFinal then
                work[#work + 1] = { role = "user", content = "（系统）不能再调用工具了，请根据上面的工具结果直接给出中文最终回答。" }
                local messages = { { role = "system", content = buildSystemContent(snapshot) } }
                for _, m in ipairs(work) do
                    messages[#messages + 1] = m
                end
                local fmsg, ferr = requestChat(messages, true)
                if fmsg then
                    finalContent = tostring(fmsg.content or "")
                    finalReasoning = tostring(fmsg.reasoning_content or "")
                else
                    pushLog("ERROR", "收尾请求失败: " .. tostring(ferr))
                    lastErr = tostring(ferr)
                end
            end

            if finalContent == "" then
                finalContent = partialContent
            end
            if finalContent == "" and lastErr ~= "" then
                finalContent = "收尾请求失败: " .. lastErr
            end

            if pending and pending.Destroy then
                pcall(function()
                    pending:Destroy()
                end)
            end
            if State.showThinking and finalReasoning ~= "" then
                addBubble("assistant", "思考：\n" .. string.sub(finalReasoning, 1, 4000), "思考")
            end
            if finalContent ~= "" then
                addBubble("assistant", finalContent, State.model)
            else
                addBubble("assistant", "模型这次没有回来文字，再问一次试试", State.model)
            end
            updateHistory("user", q)
            if finalContent ~= "" then
                updateHistory("assistant", finalContent, finalReasoning)
            end
            pcall(fetchBalance)
        end)
        if not okCall then
            pushLog("ERROR", "请求失败: " .. tostring(err))
            if pending then
                pcall(function()
                    pending:Destroy()
                end)
            end
            addBubble("assistant", "失败: " .. tostring(err), State.model)
        end
        end)
        State.busy = false
        if not okOuter then
            pushLog("ERROR", "任务异常: " .. tostring(outerErr))
            pcall(addBubble, "assistant", "任务异常: " .. tostring(outerErr), State.model)
        end
    end)
end
local setupChatUI = function()
    local okSetup, errSetup = pcall(function()
        local tabPane = (MonoUI and MonoUI.Tabs and MonoUI.Tabs["chat"]) or nil
        local root = Instance.new("Frame")
        root.Name = "Root"
        root.BackgroundTransparency = 1
        root.Size = UDim2.new(1, 0, 1, 0)
        root.Visible = true
        root.Active = false
        if tabPane then root.Parent = tabPane end
        local header = Instance.new("Frame")
        header.Name = "MonoChatHeader"
        header.BackgroundTransparency = 1
        header.Size = UDim2.new(1, 0, 0, 34)
        header.Position = UDim2.new(0, 0, 0, 0)
        header.Parent = root

        local hInfo = Instance.new("TextLabel")
        hInfo.BackgroundTransparency = 1
        hInfo.Size = UDim2.new(0.4, -10, 1, 0)
        hInfo.Position = UDim2.new(1, 0, 0, 0)
        hInfo.AnchorPoint = Vector2.new(1, 0)
        hInfo.Font = Enum.Font.Gotham
        hInfo.TextSize = 12
        hInfo.TextColor3 = Color3.fromHex("#8a8a8a")
        hInfo.TextXAlignment = Enum.TextXAlignment.Right
        hInfo.Text = "在线 0 · deepseek-flash"
        hInfo.Parent = header

        local tabBar = Instance.new("ScrollingFrame")
        tabBar.Name = "MonoTabBar"
        tabBar.BackgroundTransparency = 1
        tabBar.BorderSizePixel = 0
        tabBar.ScrollBarThickness = 0
        tabBar.CanvasSize = UDim2.new(0, 0, 0, 0)
        tabBar.AutomaticCanvasSize = Enum.AutomaticSize.X
        tabBar.ScrollingDirection = Enum.ScrollingDirection.X
        tabBar.Size = UDim2.new(1, -110, 0, 26)
        tabBar.Position = UDim2.new(0, 0, 0, 4)
        tabBar.Parent = header
        tabBar.ClipsDescendants = true

        local tabList = Instance.new("Frame")
        tabList.Name = "MonoTabList"
        tabList.BackgroundTransparency = 1
        tabList.Size = UDim2.new(0, 0, 0, 26)
        tabList.AutomaticSize = Enum.AutomaticSize.X
        tabList.Parent = tabBar

        local tabLayout = Instance.new("UIListLayout")
        tabLayout.FillDirection = Enum.FillDirection.Horizontal
        tabLayout.Padding = UDim.new(0, 4)
        tabLayout.SortOrder = Enum.SortOrder.LayoutOrder
        tabLayout.VerticalAlignment = Enum.VerticalAlignment.Center
        tabLayout.Parent = tabList

        local hNew = uiButton(header, "＋", 26, 26, Color3.fromHex("#1f1f1f"))
        hNew.Name = "MonoNewConvBtn"
        hNew.TextSize = 15
        hNew.Position = UDim2.new(1, -74, 0, 4)

        local hDel = uiButton(header, "×", 26, 26, Color3.fromHex("#1f1f1f"), Color3.fromHex("#8a8a8a"))
        hDel.Name = "MonoDelConvBtn"
        hDel.TextSize = 15
        hDel.Position = UDim2.new(1, -44, 0, 4)

        local scroll = Instance.new("ScrollingFrame")
        scroll.Name = "ChatScroll"
        scroll.BackgroundColor3 = Color3.fromHex("#0b0b0e")
        scroll.BackgroundTransparency = 0.35
        scroll.BorderSizePixel = 0
        scroll.ScrollBarThickness = 3
        scroll.ScrollBarImageColor3 = Color3.fromHex("#4d6bfe")
        scroll.CanvasSize = UDim2.new(0, 0, 0, 0)
        scroll.AutomaticCanvasSize = Enum.AutomaticSize.Y
        scroll.Size = UDim2.new(1, 0, 1, -92)
        scroll.Position = UDim2.new(0, 0, 0, 34)
        scroll.Parent = root
        uiCorner(scroll, 12)
        uiStroke(scroll, Color3.fromHex("#2e2e36"), 1, 0.2)
        uiPad(scroll, 8, 8, 8, 8)

        local list = Instance.new("Frame")
        list.Name = "MonoChatList"
        list.BackgroundTransparency = 1
        list.Size = UDim2.new(1, 0, 0, 0)
        list.AutomaticSize = Enum.AutomaticSize.Y
        list.Parent = scroll

        local lay = Instance.new("UIListLayout")
        lay.Padding = UDim.new(0, 10)
        lay.SortOrder = Enum.SortOrder.LayoutOrder
        lay.Parent = list

        local bar = Instance.new("Frame")
        bar.Name = "MonoInputBar"
        bar.BackgroundTransparency = 1
        bar.Size = UDim2.new(1, 0, 0, 58)
        bar.Position = UDim2.new(0, 0, 1, 0)
        bar.AnchorPoint = Vector2.new(0, 1)
        bar.Parent = root

        local boxBg = Instance.new("Frame")
        boxBg.Name = "BoxBg"
        boxBg.BackgroundColor3 = Color3.fromHex("#16161a")
        boxBg.BackgroundTransparency = 0.05
        boxBg.BorderSizePixel = 0
        boxBg.Size = UDim2.new(1, -158, 0, 42)
        boxBg.Position = UDim2.new(0, 12, 0, 8)
        boxBg.Parent = bar
        uiCorner(boxBg, 10)
        uiStroke(boxBg, Color3.fromHex("#2e2e36"), 1, 0)

        local box = Instance.new("TextBox")
        box.Name = "MonoChatInput"
        box.BackgroundTransparency = 1
        box.Size = UDim2.new(1, -20, 1, 0)
        box.Position = UDim2.new(0, 10, 0, 0)
        box.Text = ""
        box.PlaceholderText = "给 DeepSeek 发消息..."
        box.PlaceholderColor3 = Color3.fromHex("#8a8a8a")
        box.TextColor3 = Color3.fromHex("#f5f5f5")
        box.TextSize = 15
        box.Font = Enum.Font.Gotham
        box.TextXAlignment = Enum.TextXAlignment.Left
        box.TextYAlignment = Enum.TextYAlignment.Center
        box.ClearTextOnFocus = false
        box.Parent = boxBg

        local clear = uiButton(bar, "清空", 46, 42, Color3.fromHex("#16161a"), Color3.fromHex("#8a8a8a"))
        clear.Position = UDim2.new(1, -140, 0, 8)
        clear.TextSize = 12

        local send = uiButton(bar, "发送", 74, 42, Color3.fromHex("#4d6bfe"))
        send.Position = UDim2.new(1, -86, 0, 8)

        local function reload()
            if not list then
                return
            end
            for _, ch in ipairs(list:GetChildren()) do
                if ch:IsA("Frame") then
                    pcall(function()
                        ch:Destroy()
                    end)
                end
            end
            for _, ch in ipairs(tabList:GetChildren()) do
                if ch:IsA("TextButton") then
                    pcall(function()
                        ch:Destroy()
                    end)
                end
            end
            local conv = currentConv()
            for _, m in ipairs(conv.history) do
                if m.role == "user" then
                    addBubble("user", tostring(m.content or ""), nil)
                else
                    addBubble("assistant", tostring(m.content or ""), "历史")
                end
            end
            for i, c in ipairs(State.convs) do
                local tb = uiButton(tabList, "对话 " .. i, 56, 24, c.id == State.curConvId and Color3.fromHex("#4d6bfe") or Color3.fromHex("#1f1f1f"), c.id == State.curConvId and Color3.fromHex("#ffffff") or Color3.fromHex("#8a8a8a"))
                tb.Name = "ConvTab" .. i
                tb.LayoutOrder = i
                tb.TextSize = 12
                tb.MouseButton1Click:Connect(function()
                    State.curConvId = c.id
                    State.history = c.history
                    saveConfig()
                    reload()
                end)
            end
            if hInfo then
                hInfo.Text = string.format("在线 %d · %s · %s", #Players:GetPlayers(), State.model, State.effort)
            end
        end

        hNew.MouseButton1Click:Connect(function()
            local c = newConv()
            State.convs[#State.convs + 1] = c
            State.curConvId = c.id
            State.history = c.history
            saveConfig()
            reload()
        end)

        hDel.MouseButton1Click:Connect(function()
            if #State.convs <= 1 then
                local c = currentConv()
                c.history = {}
                State.history = c.history
                saveConfig()
                reload()
                return
            end
            local cur = currentConv()
            for i = #State.convs, 1, -1 do
                if State.convs[i].id == cur.id then
                    table.remove(State.convs, i)
                    break
                end
            end
            State.curConvId = State.convs[#State.convs].id
            State.history = currentConv().history
            saveConfig()
            reload()
        end)

        clear.MouseButton1Click:Connect(function()
            local conv = currentConv()
            conv.history = {}
            State.history = conv.history
            saveConfig()
            reload()
        end)

        local function submit()
            local text = box.Text
            if text and #trim(text) > 0 then
                box.Text = ""
                doSend(text)
            end
        end

        send.MouseButton1Click:Connect(submit)
        box.FocusLost:Connect(function(enterPressed)
            if enterPressed then
                submit()
            end
        end)

        UI.scroll = scroll
        UI.list = list
        UI.input = box
        UI.send = send
        UI.clear = clear
        UI.header = hInfo
        UI.tabList = tabList
        UI.newBtn = hNew
        UI.delBtn = hDel
        UI.root = root
        UI.gui = root
        UI.reload = reload
        UI.ready = true
        reload()
    end)
    if not okSetup then
        warn("[MonoAI] setupChatUI 失败: " .. tostring(errSetup))
    end
end

setupChatUI()
-- ==================== 6 个标签的面板内容（自建，不依赖 WindUI） ====================

do
    local function makeLabel(pane, text, y, h, size, bold)
        local l = Instance.new("TextLabel")
        l.Position = UDim2.fromOffset(12, y or 8)
        l.Size = UDim2.new(1, -24, 0, h or 24)
        l.BackgroundTransparency = 1
        l.Text = text
        l.TextColor3 = Color3.fromHex("#f5f5f5")
        l.TextSize = size or 13
        l.Font = bold and Enum.Font.GothamBold or Enum.Font.Gotham
        l.TextXAlignment = Enum.TextXAlignment.Left
        l.TextYAlignment = Enum.TextYAlignment.Top
        l.TextWrapped = true
        l.Parent = pane
        return l
    end

    local function makeButton(pane, text, x, y, w, h, color, cb)
        local b = Instance.new("TextButton")
        b.Position = UDim2.fromOffset(x or 12, y or 0)
        b.Size = UDim2.fromOffset(w or 90, h or 28)
        b.BackgroundColor3 = color or Color3.fromHex("#1f1f1f")
        b.BorderSizePixel = 0
        b.Text = text
        b.TextColor3 = Color3.fromHex("#f5f5f5")
        b.TextSize = 13
        b.Font = Enum.Font.GothamBold
        b.AutoButtonColor = false
        b.Parent = pane
        local c = Instance.new("UICorner"); c.CornerRadius = UDim.new(0, 8); c.Parent = b
        if cb then
            b.MouseButton1Click:Connect(cb)
        end
        return b
    end

    -- ===== 角色卡 =====
    local cardPane = MonoUI.Tabs and MonoUI.Tabs["card"]
    if cardPane then
        makeLabel(cardPane, "角色卡", 8, 24, 14, true)
        makeLabel(cardPane, "这里写下的内容每次请求都会先发给模型并要求它先执行，再回答你的问题。", 34, 18, 11, false)
        local cardBox = Instance.new("TextBox")
        cardBox.Position = UDim2.fromOffset(12, 60)
        cardBox.Size = UDim2.new(1, -24, 0, 150)
        cardBox.BackgroundColor3 = Color3.fromHex("#16161a")
        cardBox.BackgroundTransparency = 0.05
        cardBox.BorderSizePixel = 0
        cardBox.Text = State.card or ""
        cardBox.PlaceholderText = "写角色设定或固定指令，例：先报出我当前坐标再回答……"
        cardBox.PlaceholderColor3 = Color3.fromHex("#8a8a8a")
        cardBox.TextColor3 = Color3.fromHex("#f5f5f5")
        cardBox.TextSize = 13
        cardBox.Font = Enum.Font.Gotham
        cardBox.MultiLine = true
        cardBox.ClearTextOnFocus = false
        cardBox.TextXAlignment = Enum.TextXAlignment.Left
        cardBox.TextYAlignment = Enum.TextYAlignment.Top
        cardBox.Parent = cardPane
        local cc = Instance.new("UICorner"); cc.CornerRadius = UDim.new(0, 8); cc.Parent = cardBox
        local cs = Instance.new("UIStroke"); cs.Color = Color3.fromHex("#2e2e36"); cs.Thickness = 1; cs.Parent = cardBox
        cardBox:GetPropertyChangedSignal("Text"):Connect(function()
            State.card = cardBox.Text
        end)
        makeButton(cardPane, "保存角色卡", 12, 220, 90, 30, Color3.fromHex("#4d6bfe"), function()
            State.card = cardBox.Text
            saveConfig()
            WindUI:Notify({ Title = "角色卡", Content = "已保存", Duration = 3 })
        end)
        makeButton(cardPane, "清空角色卡", 110, 220, 90, 30, Color3.fromHex("#1f1f1f"), function()
            State.card = ""
            cardBox.Text = ""
            saveConfig()
            WindUI:Notify({ Title = "角色卡", Content = "已清空", Duration = 3 })
        end)
    end

    -- ===== 技能 =====
    local skillPane = MonoUI.Tabs and MonoUI.Tabs["skill"]
    if skillPane then
        makeLabel(skillPane, "技能", 8, 24, 14, true)
        makeLabel(skillPane, "从 GitHub 下载技能文本（SKILL.md / .lua / .txt），自动存到工作区 MonoAI_skills 并注入系统提示。", 34, 18, 11, false)
        local urlBox = Instance.new("TextBox")
        urlBox.Position = UDim2.fromOffset(12, 60)
        urlBox.Size = UDim2.new(1, -24, 0, 34)
        urlBox.BackgroundColor3 = Color3.fromHex("#16161a")
        urlBox.BackgroundTransparency = 0.05
        urlBox.BorderSizePixel = 0
        urlBox.Text = ""
        urlBox.PlaceholderText = "https://raw.githubusercontent.com/owner/repo/main/SKILL.md"
        urlBox.PlaceholderColor3 = Color3.fromHex("#8a8a8a")
        urlBox.TextColor3 = Color3.fromHex("#f5f5f5")
        urlBox.TextSize = 12
        urlBox.Font = Enum.Font.Gotham
        urlBox.ClearTextOnFocus = false
        urlBox.Parent = skillPane
        local uc = Instance.new("UICorner"); uc.CornerRadius = UDim.new(0, 8); uc.Parent = urlBox
        local us = Instance.new("UIStroke"); us.Color = Color3.fromHex("#2e2e36"); us.Thickness = 1; us.Parent = urlBox
        local skillInfoLbl = makeLabel(skillPane, "", 106, 120, 12, false)
        local function refreshSkillLbl()
            if #State.skills == 0 then
                skillInfoLbl.Text = "已安装技能: 未安装"
                return
            end
            local parts = {}
            local total = 0
            for i, s in ipairs(State.skills) do
                total = total + 1
                local lib = s.lib or s.name or "?"
                local content = tostring(s.content or "")
                local preview = content:gsub("%s+", " ")
                if #preview > 60 then preview = string.sub(preview, 1, 60) .. "..." end
                parts[#parts + 1] = string.format("%d. %s | %s | %d 字", total, s.name, lib, #content)
            end
            skillInfoLbl.Text = "已安装技能 (" .. #State.skills .. " 个):\n" .. table.concat(parts, "\n")
        end
        refreshSkillLbl()
        makeButton(skillPane, "下载并安装", 12, 240, 96, 30, Color3.fromHex("#4d6bfe"), function()
            local url = trim(urlBox.Text or "")
            if url == "" then
                WindUI:Notify({ Title = "技能", Content = "先填 GitHub 地址", Duration = 3 })
                return
            end
            local ok, res = downloadSkill(url)
            if ok then
                refreshSkillLbl()
                WindUI:Notify({ Title = "技能", Content = "装好了: " .. tostring(res), Duration = 4 })
            else
                WindUI:Notify({ Title = "技能失败", Content = tostring(res), Duration = 5 })
            end
        end)
        makeButton(skillPane, "重新加载", 116, 240, 80, 30, Color3.fromHex("#1f1f1f"), function()
            loadSkills()
            refreshSkillLbl()
            WindUI:Notify({ Title = "技能", Content = "共 " .. #State.skills .. " 个", Duration = 3 })
        end)
    end

    -- ===== 设置 =====
    local setPane = MonoUI.Tabs and MonoUI.Tabs["set"]
    if setPane then
        makeLabel(setPane, "设置", 8, 24, 14, true)

        makeLabel(setPane, "模型", 40, 18, 12, false)
        local modelBtn = makeButton(setPane, State.model, 12, 60, 180, 28, Color3.fromHex("#1f1f1f"), nil)
        local modelIdx = 1
        local modelList = { "deepseek-flash", "deepseek-v4-pro" }
        for i, m in ipairs(modelList) do if m == State.model then modelIdx = i end end
        modelBtn.MouseButton1Click:Connect(function()
            modelIdx = modelIdx % #modelList + 1
            State.model = modelList[modelIdx]
            modelBtn.Text = State.model
            WindUI:Notify({ Title = "模型已切换", Content = State.model, Duration = 3 })
        end)

        makeLabel(setPane, "思考程度", 96, 18, 12, false)
        local effortList = { "none", "low", "high", "max" }
        local effortIdx = 1
        for i, m in ipairs(effortList) do if m == State.effort then effortIdx = i end end
        local effortBtn = makeButton(setPane, State.effort, 12, 116, 180, 28, Color3.fromHex("#1f1f1f"), nil)
        effortBtn.MouseButton1Click:Connect(function()
            effortIdx = effortIdx % #effortList + 1
            State.effort = effortList[effortIdx]
            effortBtn.Text = State.effort
            WindUI:Notify({ Title = "思考程度", Content = State.effort, Duration = 3 })
        end)

        makeLabel(setPane, "API Key", 152, 18, 12, false)
        local keyBox = Instance.new("TextBox")
        keyBox.Position = UDim2.fromOffset(12, 172)
        keyBox.Size = UDim2.new(1, -24, 0, 30)
        keyBox.BackgroundColor3 = Color3.fromHex("#16161a")
        keyBox.BackgroundTransparency = 0.05
        keyBox.BorderSizePixel = 0
        keyBox.Text = State.apiKey or ""
        keyBox.PlaceholderText = "sk-..."
        keyBox.PlaceholderColor3 = Color3.fromHex("#8a8a8a")
        keyBox.TextColor3 = Color3.fromHex("#f5f5f5")
        keyBox.TextSize = 12
        keyBox.Font = Enum.Font.Gotham
        keyBox.ClearTextOnFocus = false
        keyBox.Parent = setPane
        local kc = Instance.new("UICorner"); kc.CornerRadius = UDim.new(0, 8); kc.Parent = keyBox
        local ks = Instance.new("UIStroke"); ks.Color = Color3.fromHex("#2e2e36"); ks.Thickness = 1; ks.Parent = keyBox
        keyBox:GetPropertyChangedSignal("Text"):Connect(function()
            State.apiKey = trim(keyBox.Text)
        end)

        makeLabel(setPane, "显示思考过程", 212, 18, 12, false)
        local thinkBtn = makeButton(setPane, State.showThinking and "开" or "关", 12, 232, 60, 28, Color3.fromHex("#1f1f1f"), nil)
        thinkBtn.MouseButton1Click:Connect(function()
            State.showThinking = not State.showThinking
            thinkBtn.Text = State.showThinking and "开" or "关"
        end)

        makeLabel(setPane, "允许 AI 直接操作", 268, 18, 12, false)
        local toolsBtn = makeButton(setPane, State.toolsOn and "开" or "关", 12, 288, 60, 28, Color3.fromHex("#1f1f1f"), nil)
        toolsBtn.MouseButton1Click:Connect(function()
            State.toolsOn = not State.toolsOn
            toolsBtn.Text = State.toolsOn and "开" or "关"
            WindUI:Notify({ Title = "工具", Content = State.toolsOn and "已开启" or "已关闭（只给代码）", Duration = 3 })
        end)

        makeButton(setPane, "保存配置", 12, 330, 90, 30, Color3.fromHex("#4d6bfe"), function()
            saveConfig()
            WindUI:Notify({ Title = "已保存", Content = "配置已写入 " .. CONFIG_FILE, Duration = 3 })
        end)
        makeButton(setPane, "查询余额", 110, 330, 90, 30, Color3.fromHex("#1f1f1f"), function()
            fetchBalance()
            WindUI:Notify({ Title = "余额", Content = State.balance, Duration = 5 })
        end)
    end

    -- ===== 状态 =====
    local statPane = MonoUI.Tabs and MonoUI.Tabs["stat"]
    if statPane then
        makeLabel(statPane, "状态", 8, 24, 14, true)
        local statLbl = makeLabel(statPane, "初始化...", 40, 200, 12, false)
        local snapLbl = makeLabel(statPane, "", 250, 120, 11, false)
        makeButton(statPane, "刷新快照", 12, 380, 90, 30, Color3.fromHex("#4d6bfe"), function()
            local s = buildSnapshot()
            State.snapshot = s
            snapLbl.Text = "上下文快照 (" .. #s .. " 字符):\n" .. string.sub(s, 1, 1200)
            WindUI:Notify({ Title = "快照", Content = "长度 " .. #s .. " 字符", Duration = 3 })
        end)
        task.spawn(function()
            while task.wait(2) do
                pcall(function()
                    local list = Players:GetPlayers()
                    local lines = {}
                    lines[#lines + 1] = "在线玩家: " .. #list
                    for i, p in ipairs(list) do
                        local extra = ""
                        local ch = p.Character
                        if ch then
                            local hum = ch:FindFirstChildOfClass("Humanoid")
                            if hum then extra = string.format(" HP %.0f", hum.Health) end
                        end
                        lines[#lines + 1] = i .. ". " .. p.Name .. extra
                    end
                    lines[#lines + 1] = "远程流量: " .. #RemoteLog .. " 条"
                    lines[#lines + 1] = "日志: " .. #Logs .. " 条"
                    lines[#lines + 1] = "模型: " .. State.model .. " | 思考: " .. State.effort
                    lines[#lines + 1] = "余额: " .. State.balance
                    lines[#lines + 1] = "角色卡: " .. (#trim(State.card) > 0 and (#trim(State.card) .. " 字") or "空")
                    lines[#lines + 1] = "技能: " .. #State.skills .. " 个"
                    lines[#lines + 1] = "工具: " .. (State.toolsOn and "开" or "关")
                    local txt = table.concat(lines, "\n")
                    if statLbl.Text ~= txt then statLbl.Text = txt end
                end)
            end
        end)
    end

    -- ===== 日志 =====
    local logPane = MonoUI.Tabs and MonoUI.Tabs["log"]
    if logPane then
        makeLabel(logPane, "日志", 8, 24, 14, true)
        local logLbl = makeLabel(logPane, "(暂无日志)", 40, 300, 11, false)
        makeButton(logPane, "复制日志", 12, 380, 90, 30, Color3.fromHex("#1f1f1f"), function()
            setClipboard(table.concat(Logs, "\n"))
        end)
        task.spawn(function()
            while task.wait(2) do
                pcall(function()
                    local tail = {}
                    for i = math.max(1, #Logs - 19), #Logs do
                        tail[#tail + 1] = Logs[i]
                    end
                    local txt = #tail > 0 and table.concat(tail, "\n") or "(暂无日志)"
                    if logLbl.Text ~= txt then logLbl.Text = txt end
                end)
            end
        end)
    end
end

task.spawn(function()
    fetchBalance()
end)

task.spawn(function()
    while task.wait(15) do
        pcall(scanRemotes)
    end
end)

if trim(State.apiKey or "") == "" then
    WindUI:Notify({
        Title = "需要 API Key",
        Content = "打开设置页，把你自己的 DeepSeek Key 填进去",
        Icon = "triangle-alert",
        Duration = 10,
    })
end

WindUI:Notify({
    Title = "Mono",
    Content = "已启动",
    Icon = "circle-check",
    Duration = 5,
})
