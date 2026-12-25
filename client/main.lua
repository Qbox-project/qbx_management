local config = require 'config.client'
local isLoggedIn = LocalPlayer.state.isLoggedIn
local dynamicMenuItems = {}
local zones = {}
local lastMenuTime = -math.huge
local isEditingGrade = false
local bossMenus = {
    openBossMenu = true,
    memberListMenu = true,
    memberMenu = true,
    hireMenu = true,
    gradeMenu = true,
}

---Submenus load from the server while no menu is open, so a short gap does not count as closed
---@return boolean
local function isMenuOpen()
    if isEditingGrade or lib.getOpenContextMenu() then lastMenuTime = GetGameTimer() end
    return GetGameTimer() - lastMenuTime < 2000
end

local function onMenuExit()
    lastMenuTime = -math.huge
end

-- Not cached: during a join, core still holds the default shared groups when this script starts
---@param groupName string
---@param groupType GroupType
---@return Job|Gang?
local function getGroup(groupName, groupType)
    if groupType == 'gang' then
        return exports.qbx_core:GetGang(groupName)
    end
    return exports.qbx_core:GetJob(groupName)
end

-- Adds item to the boss/gang menu.
---@param menuItem ContextMenuItem Requires args.type to be set to know which menu to place in.
---@return number? menuId ID of the menu item added
local function addMenuItem(menuItem)
    local menuId = #dynamicMenuItems + 1
    if not menuItem.args.type then return end
    dynamicMenuItems[menuId] = lib.table.deepclone(menuItem)
    return menuId
end
exports('AddBossMenuItem', addMenuItem)
exports('AddGangMenuItem', addMenuItem)

-- Remove menu item at particular id
---@param id number Menu ID to remove
local function removeMenuItem(id)
    dynamicMenuItems[id] = nil
end
exports('RemoveBossMenuItem', removeMenuItem)
exports('RemoveGangMenuItem', removeMenuItem)

-- Finds nearby players and returns a table of server ids
---@return table
local function findPlayers()
    local coords = GetEntityCoords(cache.ped)
    local closePlayers = lib.getNearbyPlayers(coords, 10, false)
    for _, v in pairs(closePlayers) do
        v.id = GetPlayerServerId(v.id)
    end
    return lib.callback.await('qbx_management:server:getPlayers', false, closePlayers)
end

---@param grades table<integer, JobGradeData|GangGradeData>
---@return integer[]
local function getSortedLevels(grades)
    local levels = {}
    for level in pairs(grades) do
        levels[#levels + 1] = level
    end
    table.sort(levels)
    return levels
end

-- Presents a menu to manage a specific employee including changing grade or firing them
---@param player table Player data for managing a specific employee
---@param groupName string Name of job/gang of employee being managed
---@param groupType GroupType
local function manageEmployee(player, groupName, groupType)
    local employeeMenu = {}
    local grades = getGroup(groupName, groupType).grades
    local levels = getSortedLevels(grades)
    local ownLevel = QBX.PlayerData[groupType].grade.level
    local canManage = player.grade < ownLevel
    for i = 1, #levels do
        local level = levels[i]
        employeeMenu[#employeeMenu + 1] = {
            title = grades[level].name,
            description = locale('menu.grade')..level,
            disabled = not canManage or level >= ownLevel,
            onSelect = function()
                lib.callback.await('qbx_management:server:updateGrade', false, player.cid, player.grade, level, groupType)
                OpenBossMenu(groupType)
            end,
        }
    end

    employeeMenu[#employeeMenu + 1] = {
        title = groupType == 'gang' and locale('menu.expel_gang') or locale('menu.fire_employee'),
        icon = 'user-large-slash',
        disabled = not canManage,
        onSelect = function()
            lib.callback.await('qbx_management:server:fireEmployee', false, player.cid, groupType)
            OpenBossMenu(groupType)
        end,
    }

    lib.registerContext({
        id = 'memberMenu',
        title = player.name,
        menu = 'memberListMenu',
        onExit = onMenuExit,
        options = employeeMenu,
    })

    lib.showContext('memberMenu')
end

---Opens a menu to edit a grade
---@param groupType GroupType
---@param groupData Job|Gang
---@param grade integer
local function editGrade(groupType, groupData, grade)
    local gradeData = groupData.grades[grade]
    local rows = {
        { type = 'input', label = locale('grade.label'), default = gradeData.name, required = true, max = 50 },
    }
    if groupType == 'job' then
        rows[#rows+1] = { type = 'number', label = locale('grade.pay'), default = gradeData.payment, required = true, min = 0, max = math.max(100000, gradeData.payment or 0) }
        rows[#rows+1] = { type = 'checkbox', label = locale('grade.boss'), checked = gradeData.isboss }
        rows[#rows+1] = { type = 'checkbox', label = locale('grade.bank'), checked = gradeData.bankAuth }
    end
    isEditingGrade = true
    local data = lib.inputDialog(("%s: %s"):format(groupData.label, gradeData.name), rows)
    isEditingGrade = false

    if data then
        gradeData.name = data[1]
        if groupType == 'job' then
            gradeData.payment = data[2]
            gradeData.isboss = data[3]
            gradeData.bankAuth = data[4]
        end
        lib.callback.await('qbx_management:server:modifyGrade', nil, groupType, grade, gradeData)
    end

    lib.showContext('openBossMenu')
end

-- Presents a menu of employees the work for a job or gang.
-- Allows selection of an employee to perform further actions
---@param groupType GroupType
local function employeeList(groupType)
    local employeesMenu = {}
    local groupName = QBX.PlayerData[groupType].name
    local employees = lib.callback.await('qbx_management:server:getEmployees', false, groupName, groupType)
    if not employees then return end

    local grades = getGroup(groupName, groupType).grades
    for _, employee in pairs(employees) do
        local gradeData = grades[employee.grade]
        local employeesData = {
            title = employee.name,
            description = gradeData and gradeData.name or locale('menu.grade')..employee.grade,
            onSelect = function()
                manageEmployee(employee, groupName, groupType)
            end,
        }
        if employee.hours and employee.last_checkin then
            employeesData.metadata = {
                { label = locale('menu.employee_status'), value = employee.onduty and locale('menu.on_duty') or locale('menu.off_duty') },
                { label = locale('menu.hours_in_days'), value = employee.hours },
                { label = locale('menu.last_checkin'), value = employee.last_checkin },
            }
        end
        employeesMenu[#employeesMenu + 1] = employeesData
    end

    lib.registerContext({
        id = 'memberListMenu',
        title = groupType == 'gang' and locale('menu.manage_gang') or locale('menu.manage_employees'),
        menu = 'openBossMenu',
        onExit = onMenuExit,
        options = employeesMenu,
    })

    lib.showContext('memberListMenu')
end

-- Presents a list of possible employees to hire for a job or gang.
---@param groupType GroupType
local function showHireMenu(groupType)
    local hireMenu = {}
    local players = findPlayers()
    local hireName = QBX.PlayerData[groupType].name
    for _, player in pairs(players) do
        if player[groupType].name ~= hireName then
            hireMenu[#hireMenu + 1] = {
                title = player.name,
                description = locale('menu.citizen_id')..player.citizenid..' - '..locale('menu.id')..player.source,
                onSelect = function()
                    lib.callback.await('qbx_management:server:hireEmployee', false, player.source, groupType)
                    OpenBossMenu(groupType)
                end,
            }
        end
    end

    lib.registerContext({
        id = 'hireMenu',
        title = groupType == 'gang' and locale('menu.hire_gang') or locale('menu.hire_civilians'),
        menu = 'openBossMenu',
        onExit = onMenuExit,
        options = hireMenu,
    })

    lib.showContext('hireMenu')
end

---Opens grade management menu
---@param groupType GroupType
local function showGradeMenu(groupType)
    local gradeOpts = {}
    local groupName = QBX.PlayerData[groupType].name
    local groupData = getGroup(groupName, groupType)

    local levels = getSortedLevels(groupData.grades)
    for i = 1, #levels do
        local level = levels[i]
        gradeOpts[#gradeOpts+1] = {
            title = groupData.grades[level].name,
            description = locale(("menu.manage_%s_grade"):format(groupType)),
            icon = 'pen-to-square',
            disabled = QBX.PlayerData[groupType].grade.level <= level,
            onSelect = function()
                editGrade(groupType, groupData, level)
            end,
        }
    end

    lib.registerContext({
        id = 'gradeMenu',
        title = locale(("menu.manage_%s_grades"):format(groupType)),
        menu = 'openBossMenu',
        onExit = onMenuExit,
        options = gradeOpts,
    })

    lib.showContext('gradeMenu')
end

-- Opens main boss menu changing function based on the group provided.
---@param groupType GroupType
function OpenBossMenu(groupType)
    if groupType ~= 'gang' and groupType ~= 'job' or not QBX.PlayerData[groupType].name or not QBX.PlayerData[groupType].isboss then return end

    local bossMenu = {
        {
            title = groupType == 'gang' and locale('menu.manage_gang') or locale('menu.manage_employees'),
            description = groupType == 'gang' and locale('menu.check_gang') or locale('menu.check_employee'),
            icon = 'list',
            onSelect = function()
                employeeList(groupType)
            end,
        },
        {
            title = groupType == 'gang' and locale('menu.hire_members') or locale('menu.hire_employees'),
            description = groupType == 'gang' and locale('menu.hire_gang') or locale('menu.hire_civilians'),
            icon = 'hand-holding',
            onSelect = function()
                showHireMenu(groupType)
            end,
        },
    }

    if GetConvar('qbx:enableGroupManagement', 'false') == 'true' then
        bossMenu[#bossMenu+1] = {
            title = locale(("menu.manage_%s_grades"):format(groupType)),
            description = locale(("menu.manage_%s_grades_desc"):format(groupType)),
            icon = 'clipboard-list',
            onSelect = function()
                showGradeMenu(groupType)
            end,
        }
    end

    for _, menuItem in pairs(dynamicMenuItems) do
        if string.lower(menuItem.args.type) == groupType then
            bossMenu[#bossMenu + 1] = menuItem
        end
    end

    lib.registerContext({
        id = 'openBossMenu',
        title = groupType == 'gang' and string.upper(QBX.PlayerData.gang.label) or string.upper(QBX.PlayerData.job.label),
        onExit = onMenuExit,
        options = bossMenu,
    })

    lib.showContext('openBossMenu')
end

exports('OpenBossMenu', OpenBossMenu)

local zoneGeneration = 0
local isLoadingZones = false

---@param zoneInfo MenuInfo
---@return boolean
local function canOpenMenu(zoneInfo)
    local group = QBX.PlayerData[zoneInfo.type]
    return group and group.name == zoneInfo.groupName and group.isboss or false
end

---@param zone CZone
local function hidePrompt(zone)
    if not zone.textShown then return end
    zone.textShown = false

    local _, text = lib.isTextUIOpen()
    if text == zone.prompt then lib.hideTextUI() end
end

---@param zoneInfo MenuInfo
local function createZone(zoneInfo)
    local zone
    if config.useTarget then
        zone = exports.ox_target:addBoxZone({
            coords = zoneInfo.coords,
            size = zoneInfo.size or vec3(1.5, 1.5, 1.5),
            rotation = zoneInfo.rotation or 0.0,
            debug = config.debugPoly,
            options = {
                {
                    name = zoneInfo.groupName..'_menu',
                    icon = 'right-to-bracket',
                    label = zoneInfo.type == 'gang' and locale('menu.gang_menu') or locale('menu.boss_menu'),
                    canInteract = function()
                        return canOpenMenu(zoneInfo)
                    end,
                    onSelect = function()
                        OpenBossMenu(zoneInfo.type)
                    end
                }
            }
        })
    else
        zone = lib.zones.box({
            coords = zoneInfo.coords,
            size = zoneInfo.size or vec3(1.5, 1.5, 1.5),
            rotation = zoneInfo.rotation or 0.0,
            debug = config.debugPoly,
            prompt = zoneInfo.type == 'gang' and locale('menu.gang_management') or locale('menu.boss_management'),
            onExit = hidePrompt,
            inside = function(self)
                if not canOpenMenu(zoneInfo) then return hidePrompt(self) end

                self.menuOpened = (self.menuOpened or bossMenus[lib.getOpenContextMenu()]) and isMenuOpen()

                if self.menuOpened then
                    hidePrompt(self)
                elseif not self.textShown then
                    self.textShown = true
                    lib.showTextUI(self.prompt)
                end

                if IsControlJustPressed(0, 51) then -- E
                    OpenBossMenu(zoneInfo.type)
                    hidePrompt(self)
                    self.menuOpened = isMenuOpen()
                end
            end
        })
    end
    zones[#zones + 1] = { zone = zone, menuId = zoneInfo.id }
end

---@param zone CZone|integer
local function removeZone(zone)
    if config.useTarget then
        exports.ox_target:removeZone(zone)
    else
        hidePrompt(zone)
        zone:remove()
    end
end

local function removeZones()
    for i = 1, #zones do
        removeZone(zones[i].zone)
    end
    zones = {}
end

local function initZones()
    zoneGeneration = zoneGeneration + 1
    local generation = zoneGeneration
    isLoadingZones = true
    removeZones()

    local menus = lib.callback.await('qbx_management:server:getBossMenus', false)
    if generation ~= zoneGeneration or not isLoggedIn or not menus then return end

    isLoadingZones = false
    for _, menuInfo in pairs(menus) do
        createZone(menuInfo)
    end
end

RegisterNetEvent('qbx_management:client:bossMenuRegistered', function(menuInfo)
    if not isLoggedIn then return end
    -- The pending reply may already contain this menu, creating it here could duplicate the zone
    if isLoadingZones then return initZones() end
    createZone(menuInfo)
end)

---@param menuIds integer[]
RegisterNetEvent('qbx_management:client:bossMenusRemoved', function(menuIds)
    if not isLoggedIn then return end
    -- The pending reply may still contain these menus
    if isLoadingZones then return initZones() end
    for i = #zones, 1, -1 do
        if lib.table.contains(menuIds, zones[i].menuId) then
            removeZone(table.remove(zones, i).zone)
        end
    end
end)

if GetConvar('qbx:enablebridge', 'true') == 'true' then
    RegisterNetEvent('qb-bossmenu:client:OpenMenu', function()
        OpenBossMenu('job')
    end)
    RegisterNetEvent('qb-gangmenu:client:OpenMenu', function()
        OpenBossMenu('gang')
    end)
end

RegisterNetEvent('QBCore:Client:OnPlayerLoaded', function()
    isLoggedIn = true
    initZones()
end)

RegisterNetEvent('QBCore:Client:OnPlayerUnload', function()
    isLoggedIn = false
    removeZones()
end)

CreateThread(function()
    if not isLoggedIn then return end
    initZones()
end)

lib.callback.register('qbx_management:client:confirmHire', function(targetFullName, organizationLabel)
    local alert = lib.alertDialog({
        header = locale('menu.confirm_hire_header'),
        content = locale('menu.confirm_hire_content', targetFullName, organizationLabel),
        centered = true,
        cancel = true
    })
    return alert
end)
