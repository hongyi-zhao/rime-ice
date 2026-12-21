-- 只把相邻的全拼上屏片段作为短时提示。选中后由 script_translator 正常学习。
-- luacheck: globals Phrase
local M = {}

local function clear(state)
    state.parts = {}
end

local function available(ctx)
    return not ctx:get_option("incognito") and not ctx:get_option("traditionalization")
        and not ctx:get_option("ascii_mode")
end

-- 从引擎取本次实际选定的读音和音节编号，不能从汉字反查猜读音。
local function read_part(state, ctx)
    local input = ctx.input
    if not available(ctx) or #input > 24 or not input:match("^[a-z']+$") then return end
    local text = ctx:get_commit_text()
    local n = utf8.len(text)
    if not n or n < 1 or n > 3 then return end
    for _, cp in utf8.codes(text) do
        if cp < 0x3400 or cp > 0x9fff then return end
    end
    local ids, sounds, words = {}, {}, {}
    for _, seg in ipairs(ctx.composition:toSegmentation():get_segments()) do
        local c = seg:get_selected_candidate()
        local p = c and c:get_genuine():to_phrase()
        if not p or p.lang_name ~= state.dict.lang_name then return end
        words[#words + 1] = p.text
        for _, spelling in ipairs(state.dict:decode(p.code)) do
            sounds[#sounds + 1] = spelling
        end
        for id in p.code:print():gmatch("%d+") do ids[#ids + 1] = tonumber(id) end
    end
    if #ids == n and #sounds == n and table.concat(words) == text
        and table.concat(sounds) == input:gsub("'", "") then
        return { text = text, ids = ids, sounds = sounds }
    end
end

function M.init(engine)
    local config = engine.schema.config
    if not config:get_string("recent_phrases/dictionary") then return end
    -- 只读词典提供语言标识和解码能力，避免创建第二个学习库写入者。
    local state = { parts = {}, dict = Memory(engine, engine.schema, "recent_phrases") }
    local ctx = engine.context
    state.boundary = ctx.unhandled_key_notifier:connect(function(_, key)
        if key:release() then return end
        -- 换行后仍可用缩写找回上一行的组合，但不能把两行首尾拼成新词。
        if key.keycode == 0xff0d or key.keycode == 0xff8d then  -- Return / KP_Enter
            if state.parts[1] then state.parts[1].line_end = true end
        else
            clear(state)
        end
    end)
    state.mode = ctx.option_update_notifier:connect(function(context)
        if not available(context) then clear(state) end
    end)
    state.deleted = ctx.delete_notifier:connect(function() clear(state) end)
    return state
end

function M.fini(state)
    if not state then return end
    state.boundary:disconnect()
    state.mode:disconnect()
    state.deleted:disconnect()
end

function M.commit(state, ctx)
    if not state then return end
    local part = read_part(state, ctx)
    if not part then return clear(state) end
    table.insert(state.parts, 1, part)
    state.parts[9] = nil
end

-- 一次匹配 2 到 4 个音节，每个可用全拼、声母或首字母。
local function match(parts, i, stop, code, offset, tokens)
    if i < stop then return offset > #code end
    local function syllable(j, pos)
        local sound = parts[i].sounds[j]
        if not sound then return match(parts, i - 1, stop, code, pos, tokens) end
        if code:sub(pos, pos) ~= sound:sub(1, 1) then return false end
        local function take(len)
            local next_pos = pos + len
            local token = sound:sub(1, len)
            if code:sub(pos, next_pos - 1) ~= token then return false end
            tokens[#tokens + 1] = token
            if syllable(j + 1, next_pos) then return true end
            tokens[#tokens] = nil
            return false
        end
        return take(#sound) or (sound:match("^[zcs]h.") and take(2)) or (#sound > 1 and take(1))
    end
    return syllable(1, offset)
end

local function joined(state, first, last, code, tokens)
    local entry = DictEntry()
    local ids, sounds, words = entry.code, {}, {}
    for i = first, last, -1 do
        local part = state.parts[i]
        words[#words + 1] = part.text
        for _, id in ipairs(part.ids) do ids:push(id) end
        for _, sound in ipairs(part.sounds) do sounds[#sounds + 1] = sound end
    end
    entry.text = table.concat(words)
    entry.code = ids
    entry.preedit = table.concat(tokens, " ")
    entry.comment = "[" .. table.concat(sounds, " ") .. "]"
    return Phrase(state.dict, "phrase", 0, #code, entry):toCandidate()
end

function M.lookup(state, ctx)
    if not state or #state.parts < 2 then return end
    local code = ctx.input
    if #code < 2 or #code > 24 or ctx.caret_pos ~= #code or not code:match("^[a-z]+$")
        or not available(ctx) then return end
    local parts = state.parts
    for last = 1, #parts - 1 do
        local n = #parts[last].ids
        for first = last + 1, #parts do
            if parts[first].line_end then break end
            n = n + #parts[first].ids
            if n > 4 or n > #code then break end
            if parts[first].sounds[1]:sub(1, 1) == code:sub(1, 1) then
                local tokens = {}
                if match(parts, first, last, code, 1, tokens) then
                    return joined(state, first, last, code, tokens)
                end
            end
        end
    end
end

return M
