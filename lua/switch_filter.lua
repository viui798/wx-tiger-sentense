local M = {}

-- 缺字词只在完整虎码命中时追加，不向主词典加入新音节或短码。
local rare_words
local function load_rare_words()
    local words = {}
    local file = io.open(rime_api.get_user_data_dir() .. "/tiger_dicts/tiger_rare.txt", "r")
    if not file then return words end
    for line in file:lines() do
        local text, code = line:match("^([^\t]+)\t([a-z]+)\t")
        if code then
            words[code] = words[code] or {}
            table.insert(words[code], text)
        end
    end
    file:close()
    return words
end

function M.init(env)
    local id = env.engine.schema.schema_id
    env.rare_enabled = id == "tiger" or id == "mets" or id == "xumn"
    local delimiter = env.engine.schema.config:get_string("speller/delimiter") or ""
    env.underscore_delimiter = delimiter:find("_", 1, true) ~= nil
end

function M.func(input, env)
    local context = env.engine.context
    local code = context.input
    local input_len = #code
    local input_lower = code:lower()

    local extra, seen
    if env.rare_enabled and input_len >= 3 and code:match("^[a-z]+$")
        and context.caret_pos == input_len and context:get_option("sentence") then
        rare_words = rare_words or load_rare_words()
        extra = rare_words[code]
        if extra then seen = {} end
    end
    for cand in input:iter() do
        if extra and cand.start == 0 and cand._end == input_len then seen[cand.text] = true end
        local text_equals_input = input_len == 1 and (input_lower == cand.text:lower())
        local cand_comment = cand.comment or ""
        if cand_comment ~= "" then
          cand_comment = cand_comment:gsub("'", ""):gsub("%-", ""):gsub(",", ""):gsub("0", ""):gsub("￣", "")
        end
        local new_cand = cand:to_shadow_candidate(cand.type, cand.text, cand_comment)
        if env.underscore_delimiter and cand.type == "punct"
            and cand.start > 0 and cand._end == cand.start + 1
            and code:sub(cand._end, cand._end) == "_" then
            -- 光标在分词符前选字时，Rime 将剩下的 _ 单独分为标点段。
            -- 保留该段的编码范围并消耗分词符，不把破折号写入上屏文本。
            yield(Candidate("punct", cand.start, cand._end, "", ""))
        elseif cand.type == "tiger_file" then
            -- 上游滤镜会清空注释，在最后一层恢复确认提示。
            yield(Candidate(cand.type, cand.start, cand._end, "", cand.text))
        elseif cand.type == "tiger_start" then
            yield(Candidate(cand.type, cand.start, cand._end, "", "开始临时统计"))
        elseif not (cand.type == "completion" and text_equals_input) then
            yield(new_cand)
        end
    end
    if extra and not context.composition:empty() then
        local seg = context.composition:back()
        if seg.start == 0 and seg:has_tag("abc") then
            for _, text in ipairs(extra) do
                if not seen[text] then yield(Candidate("phrase", 0, input_len, text, "")) end
            end
        end
    end
end

return M
