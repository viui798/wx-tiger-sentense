local storage = require("tiger_files")
local file_exists = storage.exists
local begin_marker = "# >>> 万象虎自动配置"
local end_marker = "# <<< 万象虎自动配置"

-- 只替换本模块生成的块。无法识别的 YAML 保留原件，不尝试重写。
local function merge_patch(original, generated, legacy_marker)
    local text = original:gsub("\r\n", "\n")
    local bom = text:match("^\239\187\191") or ""
    text = text:sub(#bom + 1)
    local first = text:find(begin_marker, 1, true)
    local last = text:find(end_marker, 1, true)
    if first or last then
        if not first or not last or first >= last then return nil end
        text = text:sub(1, first - 1) .. text:sub(last + #end_marker):gsub("^\n", "")
    else
        local legacy = text:find(legacy_marker, 1, true)
        if legacy then
            if not text:match("^patch:\n  speller/algebra:") then return nil end
            text = text:sub(legacy + #legacy_marker):gsub("^\n", "")
            if text:match("^ +[^ ]") then text = "patch:\n" .. text end
        end
    end
    if text ~= "" and text:sub(-1) ~= "\n" then text = text .. "\n" end
    local offset, indent, inside
    local pos = 1
    for line in text:gmatch("([^\n]*)\n") do
        local key = line:gsub([[^["']patch["']%s*:]], "patch:")
        if key:match("^patch%s*:") then
            if offset or not (key:match("^patch%s*:%s*$") or key:match("^patch%s*:%s*#")) then return nil end
            offset, inside = pos + #line + 1, true
        elseif not line:match("^%s*#") and line:find("%S") then
            if line:match("^%.%.%.") then return nil end
            if line:match("^%S") then inside = false end
            if inside then
                indent = indent or line:match("^( +)")
                local name = line:match([[^%s*["']?([%w_/]+)["']?%s*:]])
                if not indent or line:sub(#indent+1, #indent+1) == "-" then return nil end
                if name and (name == "speller/algebra" or name == "sentence/prism"
                    or name == "speller/delimiter" or name == "speller/alphabet") then return nil end
            end
        end
        pos = pos + #line + 1
    end
    if not offset then
        text = text .. "patch:\n"
        offset = #text + 1
    end
    indent = indent or "  "
    local body = generated:sub(#"patch:\n" + 1):gsub("  ([^\n]*)\n", function(line)
        return indent .. line .. "\n"
    end)
    local merged = text:sub(1, offset - 1) .. begin_marker .. "\n" .. body .. end_marker .. "\n" .. text:sub(offset)
    if original:find("\r\n", 1, true) then merged = merged:gsub("\n", "\r\n") end
    return bom .. merged
end

-- 替换方案函数
local function replace_schema(file_path, target_schema, source)
    local f = io.open(source or file_path, "rb")
    if not f then 
        return false 
    end
    local content = f:read("*a")
    f:close()
    if not content then return false end

    -- 根据文件名决定替换模式
    if file_path:find("wanxiang_reverse") then
        content = content:gsub("([%s]*__include:%s*wanxiang_algebra:/reverse/)%S+", "%1" .. target_schema)
    elseif file_path:find("wanxiang_mixedcode") then
        content = content:gsub("([%s]*__patch:%s*wanxiang_algebra:/mixed/)%S+", "%1" .. target_schema)
    elseif file_path:find("wanxiang_english") then
        content = content:gsub("([%s]*__patch:%s*wanxiang_algebra:/english/)%S+", "%1" .. target_schema)
    elseif file_path:find("wanxiang%.custom") or file_path:find("wanxiang_pro%.custom") then
        content = content:gsub("([%s%-]*wanxiang_algebra:/pro/)%S+",  "%1" .. target_schema, 1)
        content = content:gsub("([%s%-]*wanxiang_algebra:/base/)%S+", "%1" .. target_schema, 1)
    end

    return storage.write(file_path, content)
end

-- translator 主函数
local function translator(input, seg, env)
    local schema_id = env.engine.schema.schema_id

    -- 快捷切换到独立方案「官虎整」（guanhuzheng）
    if input == "/ghz" and schema_id ~= "guanhuzheng" then
        yield(Candidate("switch_schema:guanhuzheng", seg.start, seg._end, "", "切换到〔官虎整〕"))
        return
    end

    -- 万象拼音原生支持 /znabc，这里只补充 README 中的别名。
    if schema_id == "wanxiang_pro" and input ~= "/abc" then
        return
    end

    local user_dir = rime_api.get_user_data_dir()

    -- ================= 新指令逻辑 ================= --
    local new_base_cmds = {
        ["/wxh"] = "万象虎",
        ["/mets"] = "虎码二三整句",
        ["/xumn"] = "虎码原码整句",
        ["/kjzb"] = "九键虎",
        ["/wxwb"] = "万象五笔"
    }

    local new_mid_cmds = {
        ["/shiba"] = "18jian",
        ["/shiwu"] = "15jian",
        ["/shisi"] = "14jian"
    }

    -- 动态获取默认基础指令（仅在找不到已有基础指令时回退用）
    local schema_to_rule = {
        tiger = "万象虎",
        mets = "虎码二三整句",
        xumn = "虎码原码整句",
        wubi = "万象五笔"
    }

    if new_base_cmds[input] or new_mid_cmds[input] then
        local target_file = user_dir .. "/" .. schema_id .. ".custom.yaml"
        local marker = "##########################以上格式受指令初始化控制，最好保持格式不变，如果发生变更请不要使用指令修改相关数据#####################################"
        
        -- 1. 先读取原有文件内容
        local old_content = ""
        if file_exists(target_file) then
            old_content = storage.read(target_file)
            if not old_content then
                yield(Candidate("switch", seg.start, seg._end, "读取配置失败，未修改", ""))
                return
            end
        end
        local head_part = old_content

        -- 3. 构造新的头部 YAML 内容
        local yaml_head = "patch:\n" ..
                          "  speller/algebra:\n" ..
                          "    __patch:\n"
        
        local current_base = "" -- 用于记录当前最终使用的基础指令

        if new_base_cmds[input] then
            -- 【基础指令】：直接覆盖，只写入新的基础指令和通配符（重置中间指令为空）
            current_base = new_base_cmds[input]
            yaml_head = yaml_head .. "      - wxh_algebra:" .. current_base .. "\n"
            yaml_head = yaml_head .. "      - wxh_algebra:/通配符\n"
        elseif new_mid_cmds[input] then
            -- 【中间指令】：需要保留当前已有的基础指令
            current_base = schema_to_rule[schema_id] or "万象虎"
            
            -- 遍历头部所有 wxh_algebra:xxx 的规则
            for rule in string.gmatch(head_part, "wxh_algebra:([^%s\r\n]+)") do
                -- 只要不是通配符，也不是中间指令，那就是我们要保留的基础指令
                if rule ~= "/通配符" and rule ~= "18jian" and rule ~= "15jian" and rule ~= "14jian" then
                    current_base = rule
                    break -- 找到第一个匹配的基础指令就停止
                end
            end

            -- 写入：保留的基础指令 -> 新的中间指令 -> 通配符
            yaml_head = yaml_head .. "      - wxh_algebra:" .. current_base .. "\n"
            yaml_head = yaml_head .. "      - wxh_algebra:" .. new_mid_cmds[input] .. "\n"
            yaml_head = yaml_head .. "      - wxh_algebra:/通配符\n"
        end
        
        -- ★ 新增：如果当前基础指令是"虎码原码整句"，则追加相关配置
        if current_base == "虎码原码整句" then
            yaml_head = yaml_head .. "  speller/delimiter: \" _\"\n"
            yaml_head = yaml_head .. "  speller/alphabet: zyxwvutsrqponmlkjihgfedcbaZYXWVUTSRQPONMLKJIHGFEDCBA7890_;*/'[]\n"
            yaml_head = yaml_head .. "  sentence/prism: xumn\n"
        end
        if current_base == "虎码二三整句" then
            yaml_head = yaml_head .. "  sentence/prism: mets\n"
        end
        if current_base == "九键虎" then
            yaml_head = yaml_head .. "  sentence/prism: 9jianhu\n"
        end

        local final_content = merge_patch(old_content, yaml_head, marker)
        if not final_content then
            yield(Candidate("switch", seg.start, seg._end, "已有配置冲突，未修改 " .. schema_id .. ".custom.yaml", ""))
        elseif final_content == old_content or storage.write(target_file, final_content) then
            yield(Candidate("switch", seg.start, seg._end, "已更新 " .. schema_id .. ".custom.yaml，请手动重新部署", ""))
        else
            yield(Candidate("switch", seg.start, seg._end, "更新文件失败", ""))
        end
        return
    end

    -- 处理直接辅助/间接辅助切换 (统一只处理 wanxiang_pro)
    if input == "/zjf" or input == "/jjf" then
        local target_aux = (input == "/zjf") and "直接辅助" or "间接辅助"
        local paths = {
            user_dir .. "/wanxiang_pro.custom.yaml",
        }

        local total_hits, touched = 0, 0
        for _, p in ipairs(paths) do
            if file_exists(p) then
                local content = storage.read(p)
                if not content then
                    yield(Candidate("switch", seg.start, seg._end, "读取配置失败，未修改", ""))
                    return
                end

                local n1, n2 = 0, 0
                content, n1 = content:gsub("(%-+%s*wanxiang_algebra:/pro/)直接辅助(%s*#?.*)", "%1" .. target_aux .. "%2")
                content, n2 = content:gsub("(%-+%s*wanxiang_algebra:/pro/)间接辅助(%s*#?.*)", "%1" .. target_aux .. "%2")
                local n = n1 + n2

                if n > 0 then
                    if not storage.write(p, content) then
                        yield(Candidate("switch", seg.start, seg._end, "更新文件失败", ""))
                        return
                    end
                    total_hits = total_hits + n
                    touched = touched + 1
                end
            end
        end

        local msg = (total_hits > 0)
            and ("已切换到〔" .. target_aux .. "〕，请重新部署")
            or  "未找到可切换的条目"
        yield(Candidate("switch", seg.start, seg._end, msg, ""))
        return
    end

    -- 方案映射表
    local schema_map = {
        ["/flypy"] = "小鹤双拼",
        ["/mspy"] = "微软双拼",
        ["/zrm"] = "自然码",
        ["/sogou"] = "搜狗双拼",
        ["/abc"] = "智能ABC",
        ["/znabc"] = "智能ABC",
        ["/ziguang"] = "紫光双拼",
        ["/pyjj"] = "拼音加加",
        ["/gbpy"] = "国标双拼",
        ["/lxsq"] = "乱序17",
        ["/zrlong"] = "自然龙",
        ["/hxlong"] = "汉心龙",
        ["/pinyin"] = "全拼",
        ["/wxsp"] = "万象双拼",
    }

    local target_schema = schema_map[input]
    if target_schema then
        local shared_dir = rime_api.get_shared_data_dir()

        -- 统一只处理 wanxiang_pro
        local pro_file = user_dir .. "/wanxiang_pro.custom.yaml"
        local custom_file_exists = file_exists(pro_file)

        local files = {
            "wanxiang_mixedcode.custom.yaml",
            "wanxiang_reverse.custom.yaml",
            "wanxiang_english.custom.yaml"
        }

        local fourth_file = "wanxiang_pro.custom.yaml"
        table.insert(files, fourth_file)

        for _, name in ipairs(files) do
            -- 1. 优先尝试从 系统目录/custom/ 下寻找
            local src = shared_dir .. "/custom/" .. name
            
            -- 2. 如果系统目录没有，尝试从 用户目录/custom/ 下寻找（作为后备）
            if not file_exists(src) then
                src = user_dir .. "/custom/" .. name
            end
            
            local dest = user_dir .. "/" .. name

            if file_exists(dest) then src = dest end
            if file_exists(src) then
                if not replace_schema(dest, target_schema, src) then
                    yield(Candidate("switch", seg.start, seg._end, "更新失败 " .. name, ""))
                    return
                end
            elseif name == fourth_file then
                yield(Candidate("switch", seg.start, seg._end, "缺少 " .. name, ""))
                return
            end
        end

        -- 返回提示候选
        local location_tip = "系统"
        if custom_file_exists then
            yield(Candidate("switch", seg.start, seg._end, "检测到已有配置，已切换到〔" .. target_schema .. "〕，请手动重新部署", ""))
        else
            yield(Candidate("switch", seg.start, seg._end, "已从"..location_tip.."目录复制并切换到〔" .. target_schema .. "〕，请手动重新部署", ""))
        end
    end
end

local function init(env)
    local ctx = env.engine and env.engine.context
    if not ctx or not ctx.commit_notifier then return end
    env.switch_commit_conn = ctx.commit_notifier:connect(function(context)
        local cand = context:get_selected_candidate()
        if not cand or type(cand.type) ~= "string" then return end
        local target_id = cand.type:match("^switch_schema:([%w_]+)$")
        if target_id and Schema and env.engine and env.engine.apply_schema then
            env.engine:apply_schema(Schema(target_id))
        end
    end)
end

local function fini(env)
    if env.switch_commit_conn then
        env.switch_commit_conn:disconnect()
        env.switch_commit_conn = nil
    end
end

return setmetatable({ init = init, func = translator, fini = fini }, {
    __call = function(_, ...)
        return translator(...)
    end,
})
