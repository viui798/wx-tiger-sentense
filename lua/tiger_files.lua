-- 万象虎文件操作。先写同目录临时文件，校验成功后再替换原件。
local M = {}
function M.read(path)
    local f, err = io.open(path, "rb")
    if not f then return nil, err end
    local data, why = f:read("*a")
    f:close()
    return data, why
end

function M.exists(path)
    local f, _, code = io.open(path, "rb")
    if f then f:close(); return true end
    return code ~= 2 -- 权限不足等情况按已存在处理
end

local function unused(path)
    for i = 0, 99 do
        local name = path .. (i == 0 and "" or "." .. i)
        if not M.exists(name) then return name end
    end
end

function M.write(path, data, backup)
    local tmp = unused(path .. ".tmp")
    if not tmp then return nil, "找不到可用临时文件" end
    local f, err = io.open(tmp, "wb")
    if not f then return nil, err end
    local wrote, why = f:write(data)
    local closed, close_err = f:close()
    if not wrote or not closed or M.read(tmp) ~= data then
        os.remove(tmp)
        return nil, why or close_err or "写入校验失败"
    end
    local saved
    if M.exists(path) and (backup or package.config:sub(1,1) == "\\") then
        saved = unused(path .. ".bak")
        if not saved then os.remove(tmp); return nil, "无法创建备份" end
        local moved, reason = os.rename(path, saved)
        if not moved then os.remove(tmp); return nil, reason end
    end
    local ok, reason = os.rename(tmp, path)
    if not ok then
        os.remove(tmp)
        if saved and not os.rename(saved, path) then return nil, "请从备份恢复 " .. saved end
        return nil, reason
    end
    if saved and not backup then os.remove(saved) end
    return true
end

function M.report_error(message)
    if log and log.error then log.error("万象虎 " .. tostring(message)) end
end

return M
