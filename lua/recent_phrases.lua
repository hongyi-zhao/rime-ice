-- 在实际选字的音节上识别词界。保留当前行与上一行；词长不作为淘汰条件。
-- luacheck: globals Phrase
local boundary = require("term_boundary")
local M = {}

local function clear(state)
    state.line, state.previous = nil, nil
end

local function available(ctx)
    return not ctx:get_option("incognito") and not ctx:get_option("traditionalization")
        and not ctx:get_option("ascii_mode")
end

local function han(cp)
    return (cp >= 0x3400 and cp <= 0x9fff) or (cp >= 0xf900 and cp <= 0xfaff)
        or (cp >= 0x20000 and cp <= 0x323af)
end

-- 从末音节向左走。每个 (音节, 按键位置) 只保留一条路径，避免递归枚举
-- 同一个 zh/ch/sh 既可作声母又可拆分时的所有组合。
local function match(line, last, code, align)
    -- 纯首字母只需核对同样多的音节。未命中再处理全拼、分音与混拼。
    if not align and last >= #code then
        local first = last - #code + 1
        if line.start[first] then
            local i = last
            while i >= first and line.sounds[i]:byte() == code:byte(i - first + 1) do i = i - 1 end
            if i < first and boundary.term(line, last, first) == first then
                local tokens = {}
                for j = 1, #code do tokens[j] = code:sub(j, j) end
                return first, tokens
            end
        end
    end
    local frontier = { [#code] = true }
    for i = last, 1, -1 do
        local sound = line.sounds[i]
        local next_layer = {}
        for pos, suffix in pairs(frontier) do
            local function take(n)
                local left = pos - n
                if left < 0 or code:sub(left + 1, pos) ~= sound:sub(1, n) then return end
                if left > 1 and code:sub(left, left) == "'" then left = left - 1 end
                if not next_layer[left] then
                    next_layer[left] = { token = sound:sub(1, n), suffix = suffix }
                end
            end
            take(#sound)
            if sound:match("^[zcs]h.") then take(2) end
            if #sound > 1 then take(1) end
        end
        if align and i == 1 then return next_layer[0] end
        if not align and next_layer[0] and line.start[i] and i < last and boundary.term(line, last, i) == i then
            local tokens, path = {}, next_layer[0]
            while path ~= true do
                tokens[#tokens + 1] = path.token
                path = path.suffix
            end
            return i, tokens
        end
        next_layer[0] = nil
        if not next(next_layer) then return end
        frontier = next_layer
    end
end

-- 直接从所选候选读取读音，保留多音字。拒绝补全、纠错后拼音不符的片段。
local function read_part(state, ctx)
    local input = ctx.input
    if not input:match("^[a-z']+$") or ctx.composition:empty() then return end
    local text = ctx:get_commit_text()
    local chars, ids, sounds, words = {}, {}, {}, {}
    for _, cp in utf8.codes(text) do
        if not han(cp) then return end
        chars[#chars + 1] = utf8.char(cp)
    end
    if #chars == 0 then return end
    for _, seg in ipairs(ctx.composition:toSegmentation():get_segments()) do
        local c = seg:get_selected_candidate()
        local p = c and c:get_genuine():to_phrase()
        if not p or p.lang_name ~= state.dict.lang_name then return end
        words[#words + 1] = p.text
        for _, sound in ipairs(state.dict:decode(p.code)) do sounds[#sounds + 1] = sound end
        for id in p.code:print():gmatch("%d+") do ids[#ids + 1] = tonumber(id) end
    end
    if #ids == #chars and #sounds == #chars and table.concat(words) == text
        and (table.concat(sounds) == input:gsub("'", "")
            or (#chars > 1 and match({ sounds = sounds }, #chars, input, true))) then
        return chars, ids, sounds
    end
end

local function entry_for(line, first, last)
    local entry = DictEntry()
    local ids = entry.code
    for i = first, last do ids:push(line.ids[i]) end
    entry.text = table.concat(line.chars, "", first, last)
    entry.code = ids
    return entry
end

-- 到句界再沿最终的最优路径回溯。只补学跨上屏的完整词，
-- 不写入未确认的猜测，也不逐次学习长词的中间前缀。
local function finish(state)
    local line = state.line
    if not line then return end
    local last = #line.chars
    while state.writable and last > 1 do
        local first, strong = boundary.term(line, last)
        if strong and line.start[first] and line.stop[last] and first < line.stop[last] then
            state.tran:update_entry(entry_for(line, first, last), 1, "")
        end
        last = first and first - 1 or line.paths[last].prev
    end
    state.previous, state.line = line, nil
end

function M.init(state)
    local engine = state.engine
    state.tran = Component.ScriptTranslator(engine, "translator", "script_translator")
    local config = engine.schema.config
    if not config:get_bool("short_rank/enabled") then return end
    state.lexicon = boundary.open()
    state.dict = Memory(engine, engine.schema, "recent_phrases")
    state.writable = config:get_bool("translator/enable_user_dict") ~= false and state.tran.user_dict ~= nil
    local ctx = engine.context
    state.committed = ctx.commit_notifier:connect(function(context) M.commit(state, context) end)
    state.boundary = ctx.unhandled_key_notifier:connect(function(context, key)
        if key:release() then return end
        if available(context) and (key.keycode == 0xff0d or key.keycode == 0xff8d) then
            finish(state)
        else
            clear(state)
        end
    end)
    state.mode = ctx.option_update_notifier:connect(function(context)
        if not available(context) then clear(state) end
    end)
    state.deleted = ctx.delete_notifier:connect(function() clear(state) end)
end

function M.fini(state)
    if not state.committed then return end
    state.committed:disconnect()
    state.boundary:disconnect()
    state.mode:disconnect()
    state.deleted:disconnect()
end

function M.commit(state, ctx)
    if not available(ctx) then return clear(state) end
    local chars, ids, sounds = read_part(state, ctx)
    if not chars then
        local mark = ctx:get_commit_text()
        if mark:match("^[%p%s]+$") or (#mark > 0 and ("，。！？、；："):find(mark, 1, true)) then
            return finish(state)
        end
        return clear(state)
    end
    local line = state.line or { chars = {}, ids = {}, sounds = {}, start = {}, stop = {}, ends = {},
        paths = { [0] = { score = 0 } } }
    state.line = line
    local first = #line.chars + 1
    for i, ch in ipairs(chars) do
        line.ids[#line.ids + 1] = ids[i]
        line.sounds[#line.sounds + 1] = sounds[i]
        boundary.extend(state.lexicon, line, ch)
    end
    local last = #line.chars
    line.start[first], line.stop[last] = last, first
    -- 用末键索引片段终点，避免每次按键都遍历全行。
    local sound = line.sounds[last]
    local endings = { [sound:sub(1, 1)] = true, [sound:sub(-1)] = true }
    if sound:match("^[zcs]h.") then endings.h = true end
    for key in pairs(endings) do
        local ends = line.ends[key] or {}
        ends[#ends + 1] = last
        line.ends[key] = ends
    end
end

local function lookup(state, line, code)
    local ends = line and line.ends[code:sub(-1)]
    if not ends then return end
    for i = #ends, 1, -1 do
        local last = ends[i]
        local first, tokens = match(line, last, code)
        if first then
            local entry = entry_for(line, first, last)
            entry.preedit = table.concat(tokens, " ")
            entry.comment = "[" .. table.concat(line.sounds, " ", first, last) .. "]"
            return Phrase(state.dict, "ice_term", 0, #code, entry):toCandidate()
        end
    end
end

-- 简拼中的声母、韵母可能实际来自两个字。只在确有切分歧义时另查
-- 原生用户库，保留原首选，不向静态词典或造句结果借词。
local function split_initials(state, code)
    if not state.writable or state.tran.user_dict.tick == 0 then return end
    local split
    if not code:find("[iuv']") and (code:find(".[aeo]") or code:find("[aeo]n")) then
        split = code:gsub(".", "%0'"):sub(1, -2)
    elseif code:find("[zcs]h") then
        split = code:gsub("([zcs])h()", function(c, pos)
            if not code:sub(pos, pos):match("[aeiouv']") then return c .. "'h" end
        end)
    end
    if not split or split == code then return end
    local seg = Segment(0, #split)
    seg.tags = { abc = true }
    local result = state.tran:query(split, seg)
    if not result then return end
    local scanned = 0
    for c in result:iter() do
        scanned = scanned + 1
        if c._end ~= #split or scanned > 10 then return end
        if c.type == "user_phrase" then
            local p = c:get_genuine():to_phrase()
            local sounds = state.dict:decode(p.code)
            if match({ sounds = sounds }, #sounds, code, true) then
                local entry = DictEntry()
                local ids = entry.code
                for id in p.code:print():gmatch("%d+") do ids:push(tonumber(id)) end
                entry.text, entry.code = c.text, ids
                entry.preedit = c.preedit:gsub("'", " ")
                entry.comment = "[" .. table.concat(sounds, " ") .. "]"
                return Phrase(state.dict, "ice_term", 0, #code, entry):toCandidate()
            end
        end
    end
end

local function suggest(state, ctx)
    if not state.dict or not available(ctx) then return end
    local code = ctx.input
    if #code < 2 or ctx.caret_pos ~= #code or not code:match("^[a-z][a-z']*[a-z]$")
        or code:find("''", 1, true) then return end
    return lookup(state, state.line, code) or lookup(state, state.previous, code)
        or split_initials(state, code)
end

-- 沿用原生查询、学习、撤销与删除。只为整个拼音串增加一项，保留原首选。
function M.func(input, seg, state)
    local ctx = state.engine.context
    local extra = seg.start == 0 and input == ctx.input and seg:has_tag("abc") and suggest(state, ctx)
    local result = state.tran:query(input, seg)
    if result then
        for c in result:iter() do
            yield(c)
            if extra then
                if c.text ~= extra.text then
                    -- 多翻译器按质量合流。零分占位会让后面的中文候选被英文挤出菜单。
                    extra.quality = c.quality
                    yield(extra)
                end
                extra = nil
            end
        end
    end
    if extra then yield(extra) end
end

return M
