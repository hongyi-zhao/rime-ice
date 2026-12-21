-- 按键型融合字词频率、字幕语境覆盖度、原始排名及 Rime 的学习信号。
-- 短期记忆只在此引擎内生效。分次上屏的完整拼音由 recent_phrases 处理。
local recent_phrases = require("recent_phrases")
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

-- 主动改选按同码记忆。近期上屏的完整词可在换成简拼时靠前，保留原首选。
local function rememberable(c, code)
    if not phrase(c) or c.start ~= 0 or c._end ~= #code then return false end
    local n = utf8.len(c.text)
    if n < 2 or n > 4 then return false end
    for _, cp in utf8.codes(c.text) do
        if cp < 0x4e00 or cp > 0x9fff then return false end
    end
    return true
end

local function remember(env, ctx)
    recent_phrases.commit(env.joined, ctx)
    local slot = env.turn % 32 + 1
    env.turn = env.turn + 1
    local old = env.ring[slot]
    if old and env.recent[old.code] == old then env.recent[old.code] = nil end
    if old and env.words[old.word] == old then env.words[old.word] = nil end
    env.ring[slot] = nil
    local code = ctx.input
    if ctx:get_option("incognito") or ctx:get_option("traditionalization") then return end
    if #code > 24 or not code:match("^[a-z]+$") then return end
    if ctx.composition:empty() then return end
    local seg = ctx.composition:back()
    if not seg then return end
    local c = ctx:get_selected_candidate()
    if not c or c.text ~= ctx:get_commit_text() then return end
    local choice = { code = code, word = c.text, turn = env.turn }
    if rememberable(c, code) then
        env.ring[slot], env.words[c.text] = choice, choice
    end
    if code == env.active and seg.selected_index > 0 then
        env.recent[code] = nil
        if profile(c, code) then
            env.ring[slot], env.recent[code] = choice, choice
        end
    end
end

function M.init(env)
    local config = env.engine.schema.config
    if not config:get_bool("short_rank/enabled") or not load_prior() then return end
    env.joined = recent_phrases.init(env.engine)
    env.page_size = config:get_int("menu/page_size") or 5
    env.ring, env.recent, env.words, env.turn = {}, {}, {}, 0
    env.connection = env.engine.context.commit_notifier:connect(function(ctx) remember(env, ctx) end)
end

function M.fini(env)
    if env.connection then env.connection:disconnect() end
    recent_phrases.fini(env.joined)
end

local function weight(c, i, p, env, recent)
    if recent and c.text == recent.word and phrase(c) then return 100 end
    if p == profiles.shortcut then return -i end
    if c.type == "simplified" then return -100 end
    local base = -p.decay * math.log(i)
    if not phrase(c) or (utf8.len(c.text) == 1) ~= (p == profiles.single) then return base - 1.5 end
    -- 只有其他拼法也召回同一候选时才提升，最多覆盖最近 8 次上屏。
    local used = env.words[c.text]
    if used and used.code ~= env.active and env.turn - used.turn < 8 then
        return 20 + used.turn - env.turn
    end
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
    local extra = recent_phrases.lookup(env.joined, ctx)
    local emit = yield
    if extra then
        -- 一次只加一项，保留首选，已有的同名候选由后面的 uniquifier 合并。
        emit = function(c)
            emit = yield
            yield(c)
            if c.start == 0 and c.text ~= extra.text then yield(extra) end
        end
    end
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
                if not p then emit(c) break end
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
        for _, item in ipairs(buffer) do emit(item.candidate) end
        if remainder then emit(remainder) end
    end
    for c in input:iter() do emit(c) end
end

return M
