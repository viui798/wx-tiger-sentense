-- 官虎整 · 稳定前缀提前上屏（Early Commit）
-- 原理：记录正向输入过程中的完整候选锚点 (raw, text)。
-- 当某锚点前缀在后续连续 N 键中始终保持为首选（及前若干整句候选共识）前缀、
-- 锚点位置仍是当前 spans 的合法分词边界、且尾部保留足够上下文缓冲码长时，
-- 自动提交该稳定前缀并截去对应编码，后半段无缝继续输入。

local K_NOOP = 2

local M = {}
local RAW, TEXT = "ghz_committed_raw", "ghz_committed_text"

-- 已提交的字无法撤回。用完整编码重算首选，只展示尚未上屏的后缀。
local function contextual_candidate(env)
    local ctx = env.engine.context
    local raw = ctx:get_property(RAW)
    if raw == "" or not ctx:get_option("early_commit") then return end
    local tail = ctx.input
    if not tail:match("^[a-z2-9;']+$") or ctx.caret_pos ~= #tail then return end
    local prefix = ctx:get_property(TEXT)
    local full = raw .. tail
    local seg = Segment(0, #full)
    seg.tags = Set({"abc"})
    env.script = env.script or Component.Translator(env.engine, "", "script_translator@translator")
    local trans = env.script:query(full, seg)
    if not trans then return end
    for c in trans:iter() do
        if c._end ~= #full or c.text:sub(1, #prefix) ~= prefix or #c.text <= #prefix then return end
        local pre = c.preedit or ""
        local n = 0
        for part, pos in pre:gmatch("([^%s_]+)()") do
            n = n + #part
            if n == #raw then
                local rest = pre:sub(pos):gsub("^[%s_]+", "")
                if rest:gsub("[%s_]", "") ~= tail then return end
                local result = Candidate("sentence", 0, #tail, c.text:sub(#prefix+1), "")
                result.preedit = rest
                result.quality = c.quality
                return result
            end
        end
        return
    end
end

-- 短串可能同时有多种合法切分。用原词典和模型查询其他首码边界，
-- 将完整候选放在单字之前，不改变原首选或实际输入。
local function alternate_splits(env, first)
    local ctx = env.engine.context
    local raw = ctx.input
    if #raw < 5 or #raw > 8 or not raw:match("^[a-z]+$")
        or ctx.caret_pos ~= #raw or first.type ~= "sentence" then return end
    local head = (first.preedit or ""):match("^[a-z]+")
    local seen = {[first.text] = true}
    env.script = env.script or Component.Translator(env.engine, "", "script_translator@translator")
    for cut = 2, math.min(4, #raw - 2) do
        if not head or cut ~= #head then
            local query = raw:sub(1, cut) .. " " .. raw:sub(cut + 1)
            local seg = Segment(0, #query)
            seg.tags = Set({"abc"})
            local trans = env.script:query(query, seg)
            if trans then
                for c in trans:iter() do
                    if c._end == #query and c.type == "sentence" and not seen[c.text] then
                        seen[c.text] = true
                        local alt = Candidate("sentence", 0, #raw, c.text, "")
                        alt.preedit = c.preedit
                        alt.quality = c.quality
                        yield(alt)
                    end
                    break
                end
            end
        end
    end
end

M.context = {
    func = function(input, env)
        local first = true
        for c in input:iter() do
            if first and c.start == 0 and c._end == #env.engine.context.input then
                local better = contextual_candidate(env)
                if better and better.text ~= c.text then yield(better) end
            end
            yield(c)
            if first and c.start == 0 and c._end == #env.engine.context.input then
                alternate_splits(env, c)
            end
            first = false
        end
    end,
    fini = function(env) env.script = nil end
}

-- 优先从 cand.preedit 按空格/分词符提取每段累加字节长度，
-- 避免长句（>=8 码）时 Rime composition:spans().vertices 折叠为 [0, #input]。
local function collect_vertices(spans, cand, input_len)
    local set = {}
    local pre = cand and cand.preedit
    if type(pre) == "string" and pre ~= "" then
        local total = 0
        local count = 0
        for part in pre:gmatch("[^%s_]+") do
            total = total + #part
            set[total] = true
            count = count + 1
        end
        if count > 0 and total == input_len then
            return set
        end
        set = {}
    end
    if spans and spans.vertices then
        local verts = spans.vertices
        for i = 1, #verts do
            set[verts[i]] = true
        end
    end
    return set
end

local function is_abc_sentence_mode(ctx)
    local comp = ctx.composition
    if not comp or comp:empty() then return false end
    local seg = comp:back()
    if not seg or not seg:has_tag("abc") then return false end
    if seg:has_tag("punct") or seg:has_tag("unicode") or seg:has_tag("number")
        or seg:has_tag("calculator") or seg:has_tag("shijian")
        or seg:has_tag("wanxiang_reverse") or seg:has_tag("super_sym")
        or seg:has_tag("super_emoji")
    then
        return false
    end
    local input = ctx.input or ""
    if input == "" then return false end
    local first = input:sub(1, 1)
    if first == "/" or first == ";" or first == "`" or first == "'"
        or first == "U" or first == "R" or first == "V"
    then
        return false
    end
    -- 光标不在末尾或已有前置确认段时不触发
    if ctx.caret_pos ~= nil and ctx.caret_pos ~= #input then return false end
    if seg.start and seg.start > 0 then return false end
    return true
end

local function check_consensus(seg, prefix, full_len, limit)
    if limit <= 1 then return true end
    local menu = seg and seg.menu
    if not menu or menu:empty() then return true end
    local count = menu:prepare(limit)
    local checked = 0
    for i = 0, count - 1 do
        local c = menu:get_candidate_at(i)
        if c and c._end == full_len then
            checked = checked + 1
            if c.text:sub(1, #prefix) ~= prefix then
                return false
            end
            if checked >= limit then break end
        end
    end
    return true
end

local function reset_state(env)
    env.anchors = {}
    env.last_input = ""
    local ctx = env.engine.context
    if ctx:get_property(RAW) ~= "" then
        ctx:set_property(RAW, "")
        ctx:set_property(TEXT, "")
    end
end

local function on_update(ctx, env)
    if env.committing then return end
    if not ctx:get_option("early_commit") then
        reset_state(env)
        return
    end

    if not is_abc_sentence_mode(ctx) then
        reset_state(env)
        return
    end

    local input = ctx.input or ""
    local prev = env.last_input or ""

    -- 非正向追加（如退格、清空、替换）立即重置，避免在修改过程中误提交
    if prev ~= "" and (#input < #prev or input:sub(1, #prev) ~= prev) then
        reset_state(env)
        env.last_input = input
        return
    end

    if input == prev then return end
    env.last_input = input

    local seg = ctx.composition:back()
    if seg.selected_index and seg.selected_index > 0 then
        reset_state(env)
        env.last_input = input
        return
    end

    local cand = ctx:get_selected_candidate()
    -- 中间半码尚未形成完整整句候选时，直接跳过，不破坏已有锚点
    if not cand or not cand.text or cand.text == "" or cand._end ~= #input then
        for _, anchor in ipairs(env.anchors) do anchor.consec = 0 end
        return
    end

    local spans = ctx.composition:spans()
    local verts = collect_vertices(spans, cand, #input)
    local curr_text = cand.text
    local best_anchor = nil
    local has_current = false
    local kept_anchors = {}

    for i = 1, #env.anchors do
        local a = env.anchors[i]
        if a.raw == input and a.text == curr_text then
            has_current = true
            a.misses = 0
            kept_anchors[#kept_anchors + 1] = a
        elseif #input > #a.raw then
            local valid_boundary = verts[#a.raw] == true
            local prefix_match = curr_text:sub(1, #a.text) == a.text and #curr_text > #a.text
            if valid_boundary and prefix_match then
                a.misses = 0
                kept_anchors[#kept_anchors + 1] = a
                if check_consensus(seg, a.text, #input, env.consensus_candidates) then
                    a.stable = a.stable + 1
                    a.consec = (a.consec or 0) + 1
                    if a.stable >= env.required_steps
                        and a.consec >= env.required_consecutive
                        and (#input - #a.raw) >= env.retained_raw_length
                    then
                        if not best_anchor or #a.raw > #best_anchor.raw then
                            best_anchor = a
                        end
                    end
                else
                    a.consec = 0
                end
            else
                -- 允许单次半码闪现，但重置连续命中计数 consec，杜绝奇偶交替假路径误提交
                a.consec = 0
                a.misses = (a.misses or 0) + 1
                if a.misses < 2 then
                    kept_anchors[#kept_anchors + 1] = a
                end
            end
        end
    end

    env.anchors = kept_anchors

    -- 登记当前完整候选为新锚点
    if not has_current and #input >= 2 and verts[#input] == true then
        env.anchors[#env.anchors + 1] = {
            raw = input,
            text = curr_text,
            stable = 0,
            consec = 0,
            misses = 0,
        }
    end

    if best_anchor then
        local cut_raw_len = #best_anchor.raw
        local cut_text_len = #best_anchor.text
        local remainder = input:sub(cut_raw_len + 1)
        if remainder ~= "" then
            -- 平移保留剩余后缀上的已有锚点，让后续长句可以持续丝滑提前上屏
            local shifted = {}
            for i = 1, #env.anchors do
                local a = env.anchors[i]
                if #a.raw > cut_raw_len
                    and a.raw:sub(1, cut_raw_len) == best_anchor.raw
                    and a.text:sub(1, cut_text_len) == best_anchor.text
                then
                    local sub_raw = a.raw:sub(cut_raw_len + 1)
                    local sub_text = a.text:sub(cut_text_len + 1)
                    if sub_raw ~= "" and sub_text ~= "" then
                        shifted[#shifted + 1] = {
                            raw = sub_raw,
                            text = sub_text,
                            stable = a.stable,
                            consec = a.consec, misses = a.misses,
                        }
                    end
                end
            end

            env.committing = true
            env.anchors = shifted
            env.last_input = remainder
            env.engine:commit_text(best_anchor.text)
            ctx:set_property(RAW, ctx:get_property(RAW) .. best_anchor.raw)
            ctx:set_property(TEXT, ctx:get_property(TEXT) .. best_anchor.text)
            ctx.input = remainder
            env.committing = false
        end
    end
end

function M.init(env)
    local cfg = env.engine.schema and env.engine.schema.config
    env.required_steps = (cfg and cfg:get_int("early_commit/required_steps")) or 2
    env.required_consecutive = (cfg and cfg:get_int("early_commit/required_consecutive")) or 2
    env.retained_raw_length = (cfg and cfg:get_int("early_commit/retained_raw_length")) or 3
    env.consensus_candidates = (cfg and cfg:get_int("early_commit/consensus_candidates")) or 2
    env.committing = false
    reset_state(env)

    local ctx = env.engine.context
    if ctx and ctx.update_notifier then
        env.update_conn = ctx.update_notifier:connect(function(context)
            on_update(context, env)
        end)
    end
    if ctx and ctx.commit_notifier then
        env.commit_conn = ctx.commit_notifier:connect(function()
            if not env.committing then
                require("ghz_learning").record(ctx)
                reset_state(env)
            end
        end)
    end
end

function M.fini(env)
    if env.update_conn then env.update_conn:disconnect(); env.update_conn = nil end
    if env.commit_conn then env.commit_conn:disconnect(); env.commit_conn = nil end
    reset_state(env)
end

function M.func(key, env)
    -- 横排时 Down 是翻页。直接移动菜单高亮，保留编码和已提交的上下文。
    if not key:release() then
        local kc = key.keycode
        if (kc == 0xff09 or kc == 0xfe20) and not (key:ctrl() or key:alt() or key:super()) then
            local ctx = env.engine.context
            if ctx:has_menu() then
                local seg = ctx.composition:back()
                local backwards = kc == 0xfe20 or key:shift()
                local target = seg.selected_index + (backwards and -1 or 1)
                if target >= 0 and seg.menu:prepare(target + 1) > target then
                    ctx:highlight(target)
                end
                return 1
            end
        end
        if kc == 0xff1b
            or (kc >= 0xff51 and kc <= 0xff56)
        then
            reset_state(env)
        end
    end
    return K_NOOP
end

return M
