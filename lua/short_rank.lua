-- 全拼按需启用。仅重排同一段已匹配的候选，保留原对象供用户词典学习。
local M = {}

function M.init(env)
    if not env.engine.schema.config:get_bool("short_rank/enabled") then return end
    local file = io.open(rime_api:get_user_data_dir() .. "/ice-prior.tsv", "r")
    if not file then return end
    local prior = {}
    for line in file:lines() do
        local word, score = line:match("^([^\t]+)\t([%d.]+)$")
        if word then prior[word] = tonumber(score) end
    end
    file:close()
    env.prior = prior
    env.page_size = env.engine.schema.config:get_int("menu/page_size") or 5
end

local function phrase(c)
    return c.type == "phrase" or c.type == "user_phrase"
end

-- 从引擎已选定的切分识别简拼，包括 zh/ch/sh 和首音节全拼。
local function eligible(c, code)
    if not phrase(c) or c.start ~= 0 or c._end ~= #code then return false end
    if utf8.len(c.text) == 1 then return c.preedit == code end
    for token in c.preedit:gmatch("[a-z]+") do
        if token:match("^[b-df-hj-np-tv-z]$") or token:match("^[zcs]h$") then
            return true
        end
    end
    return false
end

local function weight(c, index, single, env, preferred)
    if c.type == "simplified" then return -100 end
    local base = -(single and 0.7 or 0.55) * math.log(index)
    if not phrase(c) or (utf8.len(c.text) == 1) ~= single then return base - 1.5 end
    if c.text == preferred then return 100 end
    -- 对已经用过且能在首页选到的短语，跨页换位需要更强的词频证据。
    local learned = 0
    if c.type == "user_phrase" then
        learned = single and 1.3 or (index <= env.page_size and 1.7 or 1.1)
    end
    return base + learned + (env.prior[c.text] or 3.8) - 3.8
end

local function earlier(a, b)
    if a.score == b.score then return a.index < b.index end
    return a.score > b.score
end

function M.func(input, env)
    local ctx = env.engine.context
    local code = ctx.input
    if env.prior and #code >= 2 and #code <= 8 and code:match("^[a-z]+$")
        and ctx.caret_pos == #code and not ctx:get_option("traditionalization") then
        local buffer, single, preferred, remainder = {}
        for c in input:iter() do
            if single == nil then
                -- 永远保留首选。完整词、英文、造句、反查等走原顺序。
                local active = eligible(c, code)
                single = utf8.len(c.text) == 1
                yield(c)
                if not active then break end
                preferred = env.engine.schema.config:get_string("short_rank/prefer/" .. code)
            elseif c.start ~= 0 or c._end ~= #code then
                remainder = c
                break
            else
                local index = #buffer + 2
                buffer[#buffer + 1] = {
                    candidate = c, index = index, score = weight(c, index, single, env, preferred),
                }
                if index == 26 then break end
            end
        end
        table.sort(buffer, earlier)
        for _, item in ipairs(buffer) do yield(item.candidate) end
        if remainder then yield(remainder) end
    end
    for c in input:iter() do yield(c) end
end

return M
