-- /zuci 从拼音表更新词条与权重。已修复的虎码表须保留显式编码和简词分解。
local files = require("tiger_files")
local M = {}
local marker = "# Tiger in-place repair v1"

local function load_codes(path)
    local header, paths, seen = {}, {}, {}
    local in_body = false
    for line in io.lines(path) do
        local line = line:gsub("\r$", "")
        if not in_body then
            header[#header+1] = line
            in_body = line == "..."
        else
            local word, code = line:match("^([^#\t][^\t]*)\t[^\t]*\t(.+)$")
            if word then
                paths[word] = paths[word] or {}
                local key = word .. "\t" .. code
                if not seen[key] then
                    table.insert(paths[word], code)
                    seen[key] = true
                end
            end
        end
    end
    if not in_body or header[1] ~= marker then return nil end
    return header, paths
end

function M.refresh(root, targets)
    local dir = root .. "/zuci/"
    local excluded = {}
    -- 仅有简码、没有逐字分解的词已在简词表中；显式多码路径优先保留。
    for _, file in ipairs({"tiger_rare.txt", "tigress_ci.dict.yaml"}) do
        local path = root .. "/tiger_dicts/" .. file
        if not files.exists(path) then return nil, "缺少虎码词表 " .. file end
        for line in io.lines(path) do
            local word = line:match("^([^#\t][^\t]*)\t")
            if word then excluded[word] = true end
        end
    end
    local pending = {}
    for _, name in ipairs(targets) do
        local src, dst = root .. "/dicts/" .. name, dir .. name
        if not files.exists(src) or not files.exists(dst) then return nil, "缺少词表 " .. name end
        local out, paths = load_codes(dst)
        if not out then return nil, "组词表版本不一致，请先运行词库修复工具" end
        local body, count = false, 0
        for line in io.lines(src) do
            local line = line:gsub("\r$", "")
            if not body then
                body = line == "..."
            elseif line ~= "" and line:sub(1,1) ~= "#" then
                local word, weight = line:match("^([^\t]+)\t[^\t]*\t?(%d*)")
                if not word then return nil, "无效词条 " .. name end
                local base = word .. "\t" .. weight
                if paths[word] then
                    for _, code in ipairs(paths[word]) do
                        out[#out+1] = base .. "\t" .. code
                    end
                elseif word == "肺І核初Н涂阳" then
                    out[#out+1] = "# Unsupported source: " .. base
                elseif not excluded[word] then
                    out[#out+1] = base
                end
                count = count + 1
            end
        end
        if count == 0 then return nil, "空词表 " .. name end
        local data = table.concat(out, "\n") .. "\n"
        if data ~= files.read(dst) then pending[dst] = data end
    end
    for dst, data in pairs(pending) do
        local ok, err = files.write(dst, data, true)
        if not ok then return nil, err end
    end
    return true
end

return M
