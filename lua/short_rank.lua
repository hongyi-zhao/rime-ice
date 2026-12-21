-- 按键型融合字词频率、字幕语境覆盖度、原始排名及 Rime 的学习信号。
-- 短期学习只在此引擎内生效，不记日志、不合成候选。
local M = {}
local prior
local profiles = {
    single = { divisor = 1, decay = 0.55, limit = 22 },
    initials = { divisor = 1, decay = 0.50, limit = 32 },
    digraph = { divisor = 10000, decay = 0.35, limit = 22 },
    mixed = { divisor = 100000000, decay = 0.50, limit = 26 },
    shortcut = { limit = 26 },
}

-- 三列权重各保留三位小数。每词一个整数，避免每次 Lua GC 扫描几万张小表。
local function fixed(value)
    return math.floor(tonumber(value) * 1000 + 0.5)
end

local function load_prior()
    if prior then return prior end
    local file = io.open(rime_api:get_user_data_dir() .. "/ice-prior.tsv", "r")
    if not file then return end
    local header = file:read("l")
    if not header or not header:match("^# ice%-v2\t") then
        file:close()
        return
    end
    prior = {}
    for line in file:lines() do
        local word, a, b, c = line:match("^([^\t]+)\t([%d.]+)\t([%d.]+)\t([%d.]+)$")
        if word then prior[word] = fixed(a) + fixed(b) * 10000 + fixed(c) * 100000000 end
    end
    file:close()
    return prior
end

local function phrase(c)
    return c.type == "phrase" or c.type == "user_phrase"
end

local function profile(c, code)
    if not phrase(c) or c.start ~= 0 or c._end ~= #code then return end
    if utf8.len(c.text) == 1 then
        if c.preedit == code then return profiles.single end
        return
    end
    local abbreviated, full = false, false
    for token in c.preedit:gmatch("[a-z]+") do
        if token:match("^[b-df-hj-np-tv-z]$") or token:match("^[zcs]h$") then
            abbreviated = true
        else
            full = true
        end
    end
    if not abbreviated then return end
    if full then return profiles.mixed end
    if code:find("[zcs]h") then return profiles.digraph end
    return profiles.initials
end

-- 仅短时保留最近 32 次上屏之内主动改选的完整中文候选。
local function remember(env, ctx)
    local slot = env.turn % 32 + 1
    env.turn = env.turn + 1
    local old = env.ring[slot]
    if old and env.recent[old.code] == old then env.recent[old.code] = nil end
    env.ring[slot] = nil
    local code = ctx.input
    if code ~= env.active or ctx:get_option("incognito") then return end
    if ctx.composition:empty() then return end
    local seg = ctx.composition:back()
    if not seg or seg.selected_index == 0 then return end
    local c = ctx:get_selected_candidate()
    if not c or not profile(c, code) or c.text ~= ctx:get_commit_text() then
        env.recent[code] = nil
        return
    end
    local choice = { code = code, word = c.text }
    env.ring[slot], env.recent[code] = choice, choice
end

function M.init(env)
    local config = env.engine.schema.config
    if not config:get_bool("short_rank/enabled") or not load_prior() then return end
    env.page_size = config:get_int("menu/page_size") or 5
    env.ring, env.recent, env.turn = {}, {}, 0
    env.connection = env.engine.context.commit_notifier:connect(function(ctx) remember(env, ctx) end)
end

function M.fini(env)
    if env.connection then env.connection:disconnect() end
end

local function weight(c, i, p, env, recent)
    if recent and c.text == recent.word and phrase(c) then return 100 end
    if p == profiles.shortcut then return -i end
    if c.type == "simplified" then return -100 end
    local base = -p.decay * math.log(i)
    if not phrase(c) or (utf8.len(c.text) == 1) ~= (p == profiles.single) then return base - 1.5 end
    if c.type == "user_phrase" then
        if p == profiles.single then
            base = base + 1.6
        else
            local on_page = p == profiles.mixed and 2.0 or (p == profiles.initials and 1.8 or 1.7)
            base = base + (i <= env.page_size and on_page or 1.2)
        end
    end
    -- 输入 zh/ch/sh 时，也会有按两个声母切开的候选，仍保留其可选性。
    if p == profiles.digraph and c.preedit:find("[zcs] h") then base = base - 0.8 end
    local scores = prior[c.text]
    return base + (scores and (scores // p.divisor % 10000) / 1000 or 0)
end

local function earlier(a, b)
    if a.score == b.score then return a.index < b.index end
    return a.score > b.score
end

function M.func(input, env)
    local ctx = env.engine.context
    local code = ctx.input
    env.active = nil
    if env.recent and #code <= 8 and code:match("^[a-z]+$")
        and ctx.caret_pos == #code and not ctx:get_option("traditionalization")
        and not ctx:get_option("incognito") then
        local buffer, p, remainder = {}
        local recent = env.recent[code]
        env.active = code
        for c in input:iter() do
            if not p then
                -- 单键通常还在输入首音节，仅在主动改选后查找原候选。
                if #code >= 2 then p = profile(c, code) end
                -- 日期等快捷码默认原样保留。主动改选同码中文时仅移动所选项。
                if not p and recent then p = profiles.shortcut end
                if not p then yield(c) break end
                -- 默认保留原首选，用户刚刚主动改选同码时才允许调整。
                buffer[1] = { candidate = c, index = 1, score = 50 }
            elseif c.start ~= 0 or c._end ~= #code then
                remainder = c
                break
            else
                local i = #buffer + 1
                buffer[i] = { candidate = c, index = i, score = weight(c, i, p, env, recent) }
                if i == p.limit then break end
            end
        end
        table.sort(buffer, earlier)
        for _, item in ipairs(buffer) do yield(item.candidate) end
        if remainder then yield(remainder) end
    end
    for c in input:iter() do yield(c) end
end

return M
