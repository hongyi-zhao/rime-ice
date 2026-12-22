-- 用词频在连续汉字上做增量最短路径分词。下标始终是字／音节位置。
-- 语料只在安装时编译。每次上屏读取相同末字或末两字的桶，键入时不查磁盘。
local M = {}
local index
local separators = { r = true, p = true, u = true, c = true, d = true, t = true,
    e = true, y = true, w = true, m = true, q = true }

function M.open()
    if index then return index end
    local f = io.open(rime_api:get_user_data_dir() .. "/build/ice-lexicon.bin", "rb")
    if not f then return end
    local magic = f:read(8)
    local offsets = f:read(4 * 65537)
    if magic ~= "ICESEG1\n" or not offsets or #offsets ~= 4 * 65537 then
        f:close()
        return
    end
    index = { file = f, offsets = offsets, cache = {} }
    return index
end

local function bucket(db, key)
    local slot = key % 256
    local saved = db.cache[slot]
    if saved and saved.key == key then return saved end
    local a, b = string.unpack("<I4I4", db.offsets, 1 + key * 4)
    db.file:seek("set", a)
    local raw = db.file:read(b - a) or ""
    local entries = { key = key }
    for text, tag, cost, heads in raw:gmatch("([^\t\n]+)\t(%a+)\t(%d+)\t(%d+)\n") do
        entries[#entries + 1] = { text = text, tag = tag, cost = tonumber(cost),
            heads = tonumber(heads), n = utf8.len(text) }
    end
    db.cache[slot] = entries
    return entries
end

local unknown = { tag = "x", cost = 1850, heads = 0, n = 1 }

function M.extend(db, line, ch)
    local chars, paths = line.chars, line.paths
    local i = #chars + 1
    chars[i] = ch
    local compound
    local best, score = unknown, paths[i - 1].score + unknown.cost
    local function consider(key)
        for _, item in ipairs(bucket(db, key % 65536)) do
            local start = i - item.n
            if start >= 0 and (item.tag == "nd" or paths[start].score + item.cost < score)
                and table.concat(chars, "", start + 1, i) == item.text then
                if item.tag == "nd" then
                    -- 次级证据只在完整词界上使用，避免提前截取一个长词的前缀。
                    if not compound or start + 1 < compound then compound = start + 1 end
                else
                    best, score = item, paths[start].score + item.cost
                end
            end
        end
    end
    if db then
        local last = utf8.codepoint(ch)
        consider(last)
        if i > 1 then consider(137 * utf8.codepoint(chars[i - 1]) + last) end
    end
    paths[i] = { item = best, score = score, prev = i - best.n, compound = compound }
end

-- 先在词图中选好完整词，再判断虚词，避免把专名内部的连接词拆开。
local function noun(item)
    return item and (item.tag:sub(1, 1) == "n" or item.tag == "vn" or item.tag == "j")
end

local function boundary(item)
    -- 低频的时间词也可作名称修饰语。单音节低频动词可能是人名用字。
    if item.tag == "t" and item.cost >= 1250 then return false end
    return separators[item.tag:sub(1, 1)] or (item.tag == "zg" and item.cost < 950)
        or ((item.tag == "v" or item.tag == "vb") and (item.n > 1 or item.cost < 950))
end

local conjunction = { ["与"] = true, ["和"] = true, ["及"] = true }
local function coordinated(paths, edge, next_item, right)
    return conjunction[edge.item.text] and right.heads >= 8 and next_item ~= right
        and noun(next_item) and noun(paths[edge.prev].item)
end

-- 两个复合词可能共享中间的中心语。如最优路径切在修饰语之后，
-- 还要检查该修饰语和右侧名词的前部是否构成已有名词。
local function overlap(paths, edge, at, following)
    if not following or edge.item.n == 1 then return false end
    for k = at + 1, at + following.n - 1 do
        if paths[k].prev == edge.prev and noun(paths[k].item) then return true end
    end
    return false
end

-- 返回词的起点和自动学习标志。first 仅在用户重输音节时指定，
-- 允许提示尚未收录的名称。自动学习需分词命中或有名词性构词证据。
function M.term(line, last, first)
    local paths, right = line.paths, line.paths[last].item
    local head = right.tag == "nc" or (right.tag:sub(1, 1) == "n" and right.heads >= 8)
        or ((right.tag == "l" or right.tag == "vn") and right.heads >= 32)
    local left = paths[paths[last].prev].item
    if right.tag == "ns" and left and left.tag == "ns" and left.n > 1 and right.n > 1 then head = true end
    if right.tag:sub(1, 1) == "n" and right.heads >= 4 and left and left.tag == "ns"
        and left.n > 1 then head = true end
    local at, certain, next_item = last, true, nil
    while at > 0 and (head or first) do
        local edge = paths[at]
        if first and edge.prev < first - 1 then break end
        local item = edge.item
        local pos = item.tag:sub(1, 1)
        if boundary(item) then
            local modifier = noun(next_item) and (item.tag == "vb" or item.tag == "mb" or
                ((pos == "d" or pos == "v") and overlap(paths, edge, at, next_item)))
            if not modifier and not coordinated(paths, edge, next_item, right) then break end
        elseif not noun(item) and pos ~= "a" and pos ~= "b" and item.tag ~= "i"
            and item.tag ~= "l" and item.tag ~= "t" and item.tag ~= "zg" then
            if not first then break end
            certain = false
        end
        at, next_item = edge.prev, item
        if first and at == first - 1 then break end
    end
    local compound = paths[last].compound
    if compound and ((first and first ~= compound) or (line.start and not line.start[compound])) then
        compound = nil
    end
    if certain and head and at < last - right.n then
        return math.min(at + 1, compound or last), true
    end
    if compound and compound <= last - right.n + 1 then return compound, true end
    if right.n > 1 and (noun(right) or right.tag == "i" or right.tag == "l"
        or right.tag == "v" or right.tag == "vb" or right.tag == "a") and (not first or first == last - right.n + 1) then
        return last - right.n + 1, true
    end
    if first and at < last then return at + 1, false end
end

return M
