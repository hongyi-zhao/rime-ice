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
    local signals = f:read(8 * 65536)
    local offsets = f:read(4 * 65537)
    if magic ~= "ICESEG2\n" or not offsets or #offsets ~= 4 * 65537 then
        f:close()
        return
    end
    index = { file = f, signals = signals, offsets = offsets, cache = {} }
    return index
end

local function bucket(db, key)
    local slot = key % 256
    local saved = db.cache[slot]
    if saved and saved.key == key then return saved end
    local a, b = string.unpack("<I4I4", db.offsets, 1 + key * 4)
    db.file:seek("set", a)
    local raw = db.file:read(b - a) or ""
    local entries = { key = key, lengths = {} }
    for text, tag, cost, heads in raw:gmatch("([^\t\n]+)\t(%a+)\t(%d+)\t(%d+)\n") do
        local n = utf8.len(text)
        if not entries[n] then
            entries.lengths[#entries.lengths + 1] = n
            entries[n] = {}
        end
        entries[n][text] = { text = text, tag = tag, cost = tonumber(cost), heads = tonumber(heads), n = n }
    end
    db.cache[slot] = entries
    return entries
end

-- 在最优分词以外保留专名路径。单字也可能是动词、数词或译音字。
-- 对名词似然进行截断，避免某一个字抵消前面整段的证据。
local connectors = { ["和"] = true, ["及"] = true, ["与"] = true, ["之"] = true }
local function extend_name(paths, edge, value, endings)
    local item, prev = edge.item, paths[edge.prev]
    local pos, tag = item.tag:sub(1, 1), item.tag
    local total = (paths[edge.prev + item.n - 1].sum or 0) + math.max(-240, math.min(200, value))
    edge.sum = total
    local evidence = total - (prev.sum or 0)
    local join = connectors[item.text] and prev.begin
    local predicate = tag == "v" and prev.item and prev.item.tag == "n"
        and prev.item.n > 1 and item.cost < 950
    local clause = predicate or pos == "u" or pos == "y" or pos == "e" or pos == "w" or tag == "mq"
        or (pos == "r" and (item.cost < 950 or evidence < -100))
        or (pos == "p" and evidence < -100)
        or (pos == "d" and item.cost < 1050 and evidence < -100)
        or (pos == "t" and item.cost < 1200 and evidence < 60)
        or (tag == "m" and item.cost < 1000 and item.n > 1 and evidence < -100)
        or (tag == "l" and item.heads == 0 and evidence < -200)
        or ((tag == "v" or tag == "zg") and item.cost < 1200
            and (evidence < -100 or item.n > 1 or (item.cost < 780 and evidence < 0)))
    edge.cut, edge.barrier = prev.cut, prev.barrier
    if not join and (clause or (pos == "c" and not (connectors[item.text] and evidence > 0))) then
        edge.cut = edge.prev + item.n
        -- 已在词典中出现过的复合词可跨越低频动作词，普通语句不行。
        if tag ~= "v" or item.cost < 950 or (prev.item and prev.item.tag == "ns") then
            edge.barrier = edge.cut
        end
        return
    end
    -- 并列的两地、两人不能仅靠合计的专名分数连成一个词。
    if pos == "c" then
        edge.joined = true
    elseif prev.joined and item.n > 1 and pos == "n" and item.heads == 0 then
        edge.cut, edge.barrier = edge.prev, edge.prev
    end
    if join then evidence = 0 end
    if tag == "m" or tag == "mb" then evidence = math.max(0, evidence) end
    local inherit = prev.begin and edge.cut ~= edge.prev
    edge.begin = inherit and prev.begin or edge.prev + 1
    edge.support = (inherit and prev.support or 0) + evidence
    local named = pos == "n" and tag ~= "n" and tag ~= "ng"
    edge.anchors = (inherit and prev.anchors or 0) + ((named or item.heads > 0) and 1 or 0)
    if not inherit or join then return end
    local terminal = pos == "n" or tag == "j" or (value > 40 and endings >= 10)
    local score = edge.support + math.min(2, edge.anchors) * 90
    local root = item.n > 1 or edge.anchors >= 2 or (prev.anchors > 0 and prev.begin <= prev.prev)
    local pair = item.n > 1 and prev.item.n > 1 and prev.item.tag:sub(1, 1) == "n"
    if terminal and root and ((score >= 350 and edge.anchors > 0) or (pair and score >= 250)) then
        edge.name = edge.begin
    elseif score >= 120 then
        edge.suggest = edge.begin
    end
end

local unknown = { tag = "x", cost = 1850, heads = 0, n = 1 }

function M.extend(db, line, ch)
    local chars, paths = line.chars, line.paths
    local i = #chars + 1
    chars[i] = ch
    local compound, nominal_suffix
    local best, score = unknown, paths[i - 1].score + unknown.cost
    local value, endings, initial, following = 0, 0, 0, 0
    local function consider(key)
        local entries = bucket(db, key % 65536)
        for _, n in ipairs(entries.lengths) do
            local start = i - n
            local item = start >= 0 and entries[n][table.concat(chars, "", start + 1, i)]
            if item and n > 1 and item.tag:sub(1, 1) == "n" then nominal_suffix = true end
            if item and (item.tag == "nd" or paths[start].score + item.cost < score) then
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
        if last < 65536 then
            value, endings, initial, following = string.unpack("<i2I2i2i2", db.signals, 1 + last * 8)
        end
        consider(last)
        if i > 1 then consider(137 * utf8.codepoint(chars[i - 1]) + last) end
    end
    paths[i] = { item = best, score = score, prev = i - best.n, compound = compound, nominal_suffix = nominal_suffix }
    if db then
        local edge = paths[i]
        extend_name(paths, edge, value, endings)
        -- 姓名词首、后续用字分别统计。按后续用字的平均证据判断，
        -- 不枚举固定字数，也不把输入法的普通名词切成若干人名。
        edge.initial = initial
        edge.following = (paths[i - 1].following or 0) + following
        if edge.begin and edge.begin < i then
            local start = paths[edge.begin]
            local mean = (edge.following - start.following) / (i - edge.begin)
            if start.initial > 0 and mean >= 25 and start.initial + mean >= 200 then
                edge.name = edge.begin
            elseif start.initial > 0 and mean >= 0 then
                edge.suggest = edge.begin
            end
        end
    end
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

local function coordinated(paths, edge, next_item, right)
    return connectors[edge.item.text] and right.heads >= 8 and next_item ~= right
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

-- 中间的动作词可能修饰机构或职务，也可能是句子的谓语。
-- 看它能否和右边的中心语、相邻动词构成一个名词性成分。
local function modifies(item, before, after, right)
    local head = right.tag == "n" and right.heads >= 8
    if after == right then
        if head and (item.cost >= 950 or before.n == 1) then return true end
        if right.n == 1 and right.tag:sub(1, 1) == "n" then return true end
    end
    if item.cost < 1000 then return false end
    return right.tag == "a" or (head and after.n > 1
        and (after.tag:sub(1, 1) == "v" or before.tag:sub(1, 1) == "v"))
end

-- 词频代价越高，词素独立用作日常谓语的证据越弱。先排除明确的
-- 句法边界，再判断姓名用字，避免一个兼作虚词的字截断整个名字。
local function clause(item, before, after, lead)
    local tag, cost = item.tag, item.cost
    local pos = tag:sub(1, 1)
    if pos == "r" then
        local surname = not before and cost >= 900 and lead > 0
        local tagged = not after and before and before.cost >= 1500 and before.heads > 0
        return not (surname or tagged)
    end
    if pos == "y" or pos == "e" or pos == "w" or tag == "ul" or tag == "ug" or tag == "uz"
        or (tag == "t" and item.n > 1 and cost < 1250)
        or (pos == "d" and item.n > 1 and cost < 1150)
        or (pos == "c" and not connectors[item.text]) then return true end
    return not before and tag == "v" and after and after.tag == "ns" and after.n > 1 and cost < 1000
end

-- 不能让另一条专名路径靠累计分数越过明确的谓语。保留谓语右侧的独立词。
local function predicate(paths, at, before, after, right)
    if not before then return false end
    local step = paths[at]
    local item = step.item
    if not after then
        return item.tag == "v" and item.n > 1 and before.tag == "n" and before.n > 1 and before.cost < 1000
    end
    if item.n < 2 or before.n < 2 or after.n < 2 then return false end
    if item.tag == "vn" and before.tag == "nr" and after.tag == "n" then
        local title = paths[paths[step.prev].prev].item
        return title and title.tag == "n" and title.heads > 0
    end
    if after.tag ~= "ns" then return false end
    if item.tag == "v" then return not modifies(item, before, after, right) end
    -- 低频专名也可能把两个动词合在一起，检查它的另一条分词路径。
    if item.tag == "nz" and before.tag == "n" then
        for i = step.prev + 1, at - 1 do
            local part = paths[i]
            if part.prev == step.prev and part.item.n > 1 and part.item.tag == "v" then return true end
        end
    end
    return false
end

-- 逐字或分片选定的独立名称可以有另一种切分。只在段末回溯一次，
-- 只提出整个跨度，不枚举前缀或把段内的任意相邻词拼在一起。
local function isolated(line, last)
    local paths, right = line.paths, line.paths[last].item
    local at, count, nouns, rare = last, 0, 0, 0
    local attributive = false
    local after, simple, proper, action = nil, true, false, false
    local lead = paths[1].initial
    while at > 0 do
        local step = paths[at]
        local item, before = step.item, paths[step.prev].item
        local tag, cost = item.tag, item.cost
        if predicate(paths, at, before, after, right) then return false, at end
        if tag == "p" and before and after and not connectors[item.text] and (before.n > 1 or after.n > 1)
            and (after ~= right or before.cost < 1000 or after.cost < 1000) then
            return false, cost < 900 and at or nil
        end
        if clause(item, before, after, lead) then return false end
        if tag == "uj" and right.tag == "n" and right.heads >= 8 and noun(before) then attributive = true end
        if item.n > 1 then simple = false end
        if tag:sub(1, 1) == "n" and tag ~= "n" and tag ~= "ng" then proper = true end
        if noun(item) then nouns = nouns + 1 end
        if cost >= 1000 then rare = rare + 1 end
        if (tag == "v" and item.n == 1 and cost < 730) or (tag == "d" and cost < 950)
            or (tag == "zg" and cost < 800 and after) or (tag == "m" and item.n > 1 and cost < 900)
            or (not before and tag == "v" and cost < 800 and after and after.n > 1) then
            action = true
        end
        if tag == "v" and before and after and not attributive then
            if item.n > 1 then
                if not modifies(item, before, after, right) then return false end
            elseif (before.tag == "n" and before.n > 1 and cost < 950)
                or (after.n > 1 and after.tag == "nz" and cost < 800) then
                action = true
            end
        end
        count, after, at = count + 1, item, step.prev
    end
    local root, left = after, paths[paths[last].prev].item
    if count == 1 then return right.tag == "z" and right.cost >= 1200 end
    if simple then
        local given = (paths[last].following - paths[1].following) / (last - 1)
        return (lead >= 150 or given > 0 or (rare > 0 and not action))
            and not (right.tag == "v" and right.cost < 640)
    end
    if action then return false end
    -- 两个完整词需要额外构词证据。单字后缀可与前词末尾重叠。
    if root.tag == "v" and right.tag == "n" and left.tag == "vn" then return true end
    if count == 2 then
        if root.tag == "n" and right.n > 1 then return false end
        if root.tag == "ns" and right.tag == "n" and right.n == 1 then return paths[last].nominal_suffix end
        if root.tag == "v" then return (right.heads > 0 and right.cost >= 1000) or root.cost >= 1400 end
        if root.tag == "z" or root.tag:sub(1, 2) == "nr" then return right.n == 1 end
        if root.n == 1 and lead >= 180 and right.tag == "n" then return true end
        if right.n == 1 and root.cost >= 1500 and root.tag ~= "l" then return true end
    end
    if count == 3 and root.n > 1 and right.n > 1 and connectors[left.text] then return false end
    -- 位置、数量或动作词也可作专名的最后一个成分，须有匹配的前置成分。
    if right.tag == "v" then
        if right.n == 1 then return proper and count > 2 end
        return (root.n == 1 and root.tag == "nr" and left.tag == "n" and right.cost > 1000)
            or (root.tag == "nz" and nouns >= 3)
    end
    if right.tag == "m" then return left.tag == "s" end
    if right.tag == "a" then return count > 2 and proper and right.n == 1 and right.cost >= 800 end
    if right.tag == "f" then return right.cost > 900 end
    if right.tag == "mb" then return root.tag == "z" end
    if right.tag == "vb" then return proper end
    if right.tag == "vn" then return false end
    if right.tag == "j" or right.tag == "zg" or right.tag == "uv" then return rare > 0 end
    if not noun(right) and right.tag ~= "s" and right.tag ~= "b" then return false end
    return rare > 0 and (nouns >= 2 or right.heads > 0 or proper)
end

-- 返回词的起点和自动学习标志。first 仅在用户重输音节时指定，
-- 允许提示尚未收录的名称。自动学习需分词命中或有名词性构词证据。
function M.term(line, last, first)
    local paths, edge = line.paths, line.paths[last]
    local right = edge.item
    if not first and last == #line.chars and last > 1 and edge.initial and line.stop[last] ~= 1 then
        edge.whole, edge.predicate = isolated(line, last)
        if edge.whole then return 1, true end
    end
    local limit = edge.predicate or 0
    if first and first <= limit then return end
    if first == 1 and edge.whole then return first, false end
    -- 用户主动按同一段的完整音节重输时，可以放宽专名阈值。仅供提示。
    if first and (first == edge.name or first == edge.suggest
        or (first == 1 and last == #line.chars and not edge.barrier and edge.sum
            and ((edge.anchors or 0) > 0 or edge.sum >= 350))) then
        return first, false
    end
    local head = right.tag == "nc" or (right.tag:sub(1, 1) == "n" and right.heads >= 8)
        or ((right.tag == "l" or right.tag == "vn") and right.heads >= 32)
    local left = paths[paths[last].prev].item
    if right.tag == "ns" and left and left.tag == "ns" and left.n > 1 and right.n > 1 then head = true end
    if right.tag:sub(1, 1) == "n" and right.heads >= 4 and left and left.tag == "ns"
        and left.n > 1 then head = true end
    local at, certain, next_item = last, true, nil
    while at > limit and (head or first) do
        local step = paths[at]
        if first and step.prev < first - 1 then break end
        local item = step.item
        local pos = item.tag:sub(1, 1)
        if boundary(item) then
            if step.cut == at and pos == "t" then break end
            local modifier = noun(next_item) and (item.tag == "vb" or item.tag == "mb" or
                ((pos == "d" or pos == "v") and overlap(paths, step, at, next_item)))
            if not modifier and not coordinated(paths, step, next_item, right) then break end
        elseif step.cut == at and item.tag == "l" then
            break
        elseif not noun(item) and pos ~= "a" and pos ~= "b" and item.tag ~= "i"
            and item.tag ~= "l" and item.tag ~= "t" and item.tag ~= "zg" then
            if not first then break end
            certain = false
        end
        at, next_item = step.prev, item
        if first and at == first - 1 then break end
    end
    local compound = edge.compound
    if compound and edge.barrier and edge.barrier > compound then compound = nil end
    if edge.name and line.start[edge.name] then compound = math.min(compound or last, edge.name) end
    if compound and (compound <= limit or (first and first ~= compound)
        or (line.start and not line.start[compound])) then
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
