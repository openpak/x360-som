-- Dash.MP.ContentExplorer.lua - OpenPak signed-in Content Explorer & My Games
--
-- Clean-room OpenPak Lua 5.1 replacement for Dash.MP.ContentExplorer.lex on the
-- Xbox 360 17559 dashboard. Served via x360-som in system.online.manifest so
-- signed-in navigation no longer fails XAM manifest lookup with 8B050009.
--
-- Host entry-point contract (17559 dash luadashapp host, FUN_927cef98):
--   - SetAppConfig(cfg)  -- optional global in _G ({ BackgroundApp = bool })
--   - Main(args)         -- required global in _G (args = nil | uri string | table)
--   - BackgroundApp()    -- optional global no-op
--
-- Routes handled:
--   hub:root:Dash.MP.ContentExplorer.lex:{contentlibrary,contentdetails,
--     contentlist,appdetails,appsmp,ActivityFeed,ActivityDetails,ActivityAlerts}:%s
--   dash:pamoverlay:...:overlay
--   (plus bare shorthand URIs: contentlibrary:, gameslibrary:, applibrary:,
--    contentlist:, contentdetails:, gamedetails:, appdetails:, appsmp:, etc.)

local _G = _G
local type = type
local pairs = pairs
local ipairs = ipairs
local pcall = pcall
local require = require
local select = select
local tostring = tostring
local tonumber = tonumber
local string = string
local table = table

module("Dash.MP.ContentExplorer", package.seeall)

pcall(require, "Xbox.App")
if type(_G.import) == "function" then
    pcall(_G.import, "App.Extensions")
    pcall(_G.import, "App.UI")
end

-- ------------------------------------------------------------------ state
local _cfg = {}

-- ------------------------------------------------------------------ utils
local function Trim(s)
    if type(s) ~= "string" then
        return ""
    end
    return (string.gsub(s, "^%s*(.-)%s*$", "%1"))
end

local function Lower(s)
    if type(s) ~= "string" then
        return ""
    end
    return string.lower(s)
end

local function ParseBool(v)
    if type(v) == "boolean" then
        return v
    end
    if type(v) == "number" then
        return v ~= 0
    end
    local s = Lower(Trim(v))
    return s == "true" or s == "1" or s == "yes"
end

local function ParseInt(v, fallback)
    local n = tonumber(v)
    if n then
        return n
    end
    return fallback
end

local function GetParam(params, ...)
    if type(params) ~= "table" then
        return nil
    end
    local count = select("#", ...)
    for i = 1, count do
        local key = select(i, ...)
        if params[key] ~= nil then
            return params[key]
        end
    end
    local lowered = {}
    for k, v in pairs(params) do
        if type(k) == "string" then
            lowered[string.lower(k)] = v
        end
    end
    for i = 1, count do
        local key = select(i, ...)
        if type(key) == "string" then
            local v = lowered[string.lower(key)]
            if v ~= nil then
                return v
            end
        end
    end
    return nil
end

-- Parse semicolon- or ampersand-delimited parameter strings:
--   "_SlotCount=10;SortOrder=2;_Launch=true;_Quickplay"
local function ParseParamString(raw)
    local out = {}
    if type(raw) ~= "string" or raw == "" then
        return out
    end
    for token in string.gmatch(raw, "[^;&]+") do
        local item = Trim(token)
        if item ~= "" then
            local k, v = string.match(item, "^([^=]+)=(.*)$")
            if k then
                k = Trim(k)
                v = Trim(v)
                if k ~= "" then
                    local lv = string.lower(v)
                    if lv == "true" then
                        out[k] = true
                    elseif lv == "false" then
                        out[k] = false
                    else
                        out[k] = v
                    end
                end
            else
                out[item] = true
            end
        end
    end
    return out
end

-- Parse a dash launch URI or table into (normalizedRoute, paramsTable).
function ParseLaunchArgs(args)
    if args == nil then
        return "contentlibrary", {}
    end

    if type(args) == "table" then
        if type(args.uri) == "string" and args.uri ~= "" then
            local route, parsed = ParseLaunchArgs(args.uri)
            for k, v in pairs(args) do
                if k ~= "uri" and parsed[k] == nil then
                    parsed[k] = v
                end
            end
            return route, parsed
        end
        local params = {}
        for k, v in pairs(args) do
            params[k] = v
        end
        local route = Lower(Trim(args.route or args.view or args.page or args.action or "contentlibrary"))
        if route == "" then
            route = "contentlibrary"
        end
        return route, params
    end

    if type(args) ~= "string" then
        return "contentlibrary", {}
    end

    local raw = Trim(args)
    if raw == "" then
        return "contentlibrary", {}
    end

    local lowerRaw = string.lower(raw)

    -- 1. dash:pamoverlay:<body...>:overlay
    if string.sub(lowerRaw, 1, 16) == "dash:pamoverlay:" then
        local body = string.sub(raw, 17)
        local lowerBody = string.lower(body)
        if string.sub(lowerBody, -8) == ":overlay" then
            body = string.sub(body, 1, #body - 8)
        elseif lowerBody == "overlay" then
            body = ""
        end
        local params = { _Overlay = true, _OverlayTarget = body }
        -- If the overlay wraps a known sub-route (e.g. contentdetails:TitleId=...),
        -- extract its key/value parameters while preserving the pamoverlay route.
        local sep = string.find(body, ":", 1, true)
        if sep then
            local subHead = Lower(Trim(string.sub(body, 1, sep - 1)))
            local subTail = string.sub(body, sep + 1)
            if subHead == "dash.mp.contentexplorer.lex" then
                local subSep = string.find(subTail, ":", 1, true)
                if subSep then
                    params._OverlaySubRoute = Lower(Trim(string.sub(subTail, 1, subSep - 1)))
                    local subParams = ParseParamString(string.sub(subTail, subSep + 1))
                    for k, v in pairs(subParams) do
                        params[k] = v
                    end
                else
                    params._OverlaySubRoute = Lower(Trim(subTail))
                end
            else
                params._OverlaySubRoute = subHead
                local subParams = ParseParamString(subTail)
                for k, v in pairs(subParams) do
                    params[k] = v
                end
            end
        elseif body ~= "" then
            params._OverlaySubRoute = Lower(Trim(body))
        end
        return "pamoverlay", params
    end

    -- 2. hub:root:Dash.MP.ContentExplorer.lex:<route>[:<params>]
    local hubPrefix = "hub:root:dash.mp.contentexplorer.lex:"
    if string.sub(lowerRaw, 1, #hubPrefix) == hubPrefix then
        raw = string.sub(raw, #hubPrefix + 1)
    elseif string.sub(lowerRaw, 1, 9) == "hub:root:" then
        raw = string.sub(raw, 10)
    end

    -- 3. <route>[:<params>]
    local route, paramStr
    local colon = string.find(raw, ":", 1, true)
    if colon then
        route = Lower(Trim(string.sub(raw, 1, colon - 1)))
        paramStr = string.sub(raw, colon + 1)
    else
        route = Lower(Trim(raw))
        paramStr = ""
    end

    if route == "" then
        route = "contentlibrary"
    end

    return route, ParseParamString(paramStr)
end

-- ------------------------------------------------------------------ UI helpers
local function SafeCreateScene(sceneName)
    local app = _G.App
    if app and app.UI and type(app.UI.CreateScene) == "function" then
        local ok, scene = pcall(app.UI.CreateScene, sceneName)
        if ok and scene ~= nil then
            return scene
        end
    end
    return {
        sceneName = sceneName,
        lists = {},
    }
end

local function SafeCreateList(scene, listName)
    local app = _G.App
    if app and app.UI and type(app.UI.CreateList) == "function" then
        local ok, list = pcall(app.UI.CreateList, scene, listName)
        if ok and list ~= nil then
            return list
        end
    end
    local list = { name = listName, items = {} }
    if type(scene) == "table" then
        scene.lists = scene.lists or {}
        scene.lists[#scene.lists + 1] = list
    end
    return list
end

local function SafeAddItem(list, label, data, onPress)
    local text = tostring(label or "")
    local app = _G.App
    if app and app.UI and type(app.UI.AddListItem) == "function" then
        local ok, item = pcall(app.UI.AddListItem, list, text)
        if ok and item ~= nil then
            if type(item) == "table" or type(item) == "userdata" then
                pcall(function()
                    item.data = data
                    if onPress then
                        item.OnPress = onPress
                    end
                end)
            end
            return item
        end
    end
    local item = { label = text, data = data, OnPress = onPress }
    if type(list) == "table" and type(list.items) == "table" then
        list.items[#list.items + 1] = item
    end
    return item
end

local function SafeShowScene(scene)
    local app = _G.App
    if app and app.UI and type(app.UI.Show) == "function" then
        pcall(app.UI.Show, scene)
    end
    return scene
end

-- ------------------------------------------------------------------ content data
local function NormalizeItem(rec)
    if type(rec) ~= "table" and type(rec) ~= "userdata" then
        return nil
    end
    local function field(a, b, c, d)
        local ok, v
        for _, k in ipairs({ a, b, c, d }) do
            if k ~= nil then
                ok, v = pcall(function() return rec[k] end)
                if ok and v ~= nil then
                    return v
                end
            end
        end
        return nil
    end

    local title = field("Title", "DisplayName", "Name", "title")
        or field("name", "displayName", "TitleName", nil)
    local titleId = field("TitleId", "TitleID", "titleId", "title_id")
    local contentId = field("ContentId", "ContentID", "contentId", "content_id")
        or field("Id", "id", nil, nil)
    local contentType = field("ContentType", "Type", "contentType", "type")
    local category = field("Category", "category", nil, nil)
    local libraryType = field("LibraryType", "libraryType", nil, nil)
    local path = field("Path", "FilePath", "path", "filePath")
    local description = field("Description", "description", nil, nil)
    local publisher = field("Publisher", "publisher", nil, nil)
    local lastPlayed = ParseInt(field("LastPlayed", "lastPlayed", "LastPlayedUtc", nil), 0)
    local isAppVal = field("IsApp", "isApp", nil, nil)

    local isApp = ParseBool(isAppVal)
    if not isApp and type(libraryType) == "string" and Lower(libraryType) == "apps" then
        isApp = true
    end
    if not isApp and type(contentType) == "string" and Lower(contentType) == "app" then
        isApp = true
    end

    if (not title or title == "") and titleId then
        title = tostring(titleId)
    end
    if not title or title == "" then
        return nil
    end

    return {
        title       = tostring(title),
        titleId     = titleId and tostring(titleId) or "",
        contentId   = contentId and tostring(contentId) or "",
        contentType = contentType and tostring(contentType) or "",
        category    = category and tostring(category) or "",
        libraryType = libraryType and tostring(libraryType) or (isApp and "apps" or "games"),
        path        = path and tostring(path) or "",
        description = description and tostring(description) or "",
        publisher   = publisher and tostring(publisher) or "",
        lastPlayed  = lastPlayed,
        isApp       = isApp,
        raw         = rec,
    }
end

local function QueryRawContent(userIndex, libraryType)
    local xbox = _G.Xbox
    local candidates = {}

    if xbox and type(xbox) == "table" then
        if xbox.ContentImpl then
            if type(xbox.ContentImpl.GetContentList) == "function" then
                candidates[#candidates + 1] = { xbox.ContentImpl.GetContentList, userIndex, libraryType }
            end
            if type(xbox.ContentImpl.EnumerateContent) == "function" then
                candidates[#candidates + 1] = { xbox.ContentImpl.EnumerateContent, userIndex, libraryType }
            end
        end
        if xbox.UserImpl then
            if type(xbox.UserImpl.GetContent) == "function" then
                candidates[#candidates + 1] = { xbox.UserImpl.GetContent, userIndex, libraryType }
            end
            if type(xbox.UserImpl.GetTitleHistory) == "function" then
                candidates[#candidates + 1] = { xbox.UserImpl.GetTitleHistory, userIndex }
            end
        end
        if xbox.App then
            if type(xbox.App.GetContentList) == "function" then
                candidates[#candidates + 1] = { xbox.App.GetContentList, userIndex, libraryType }
            end
            if type(xbox.App.EnumerateContent) == "function" then
                candidates[#candidates + 1] = { xbox.App.EnumerateContent, userIndex, libraryType }
            end
        end
    end

    local dataset = _G.DataSet
    if dataset and dataset.Library and type(dataset.Library.GetItems) == "function" then
        candidates[#candidates + 1] = { dataset.Library.GetItems, userIndex, libraryType }
    end

    for _, call in ipairs(candidates) do
        local fn = call[1]
        local ok, res = pcall(fn, call[2], call[3])
        if ok and type(res) == "table" and #res > 0 then
            return res
        end
    end
    return {}
end

local function MatchesFilter(item, libraryType, category)
    if libraryType == "apps" and not item.isApp then
        return false
    end
    if libraryType == "games" and item.isApp then
        return false
    end
    if libraryType == "video" then
        if Lower(item.libraryType) ~= "video" and tostring(item.category) ~= "4" then
            return false
        end
    end
    if category and category ~= "" and item.category ~= "" then
        if tostring(item.category) ~= tostring(category) then
            return false
        end
    end
    return true
end

local function EnumerateContent(userIndex, opts)
    opts = opts or {}
    local libraryType = Lower(Trim(opts.libraryType or ""))
    local category = opts.category and Trim(tostring(opts.category)) or ""
    local sortOrder = ParseInt(opts.sortOrder, 0)
    local quickplay = ParseBool(opts.quickplay)
    local slotCount = ParseInt(opts.slotCount, 0)

    local rawItems = QueryRawContent(userIndex, libraryType ~= "" and libraryType or nil)
    local items = {}
    local seen = {}

    for _, raw in ipairs(rawItems) do
        local norm = NormalizeItem(raw)
        if norm and MatchesFilter(norm, libraryType, category) then
            local dedupKey = (norm.contentId ~= "" and norm.contentId)
                or (norm.titleId ~= "" and (norm.titleId .. ":" .. norm.title))
                or norm.title
            if not seen[dedupKey] then
                seen[dedupKey] = true
                items[#items + 1] = norm
            end
        end
    end

    if sortOrder == 2 or quickplay then
        table.sort(items, function(a, b)
            if a.lastPlayed ~= b.lastPlayed then
                return a.lastPlayed > b.lastPlayed
            end
            return Lower(a.title) < Lower(b.title)
        end)
    else
        table.sort(items, function(a, b)
            return Lower(a.title) < Lower(b.title)
        end)
    end

    if slotCount and slotCount > 0 and #items > slotCount then
        local trimmed = {}
        for i = 1, slotCount do
            trimmed[i] = items[i]
        end
        return trimmed
    end

    return items
end

-- ------------------------------------------------------------------ actions
local function LaunchItem(item, userIndex)
    if not item then
        return false
    end
    local xbox = _G.Xbox
    if xbox and type(xbox) == "table" then
        if xbox.ContentImpl and type(xbox.ContentImpl.LaunchContent) == "function" then
            local ok, res = pcall(xbox.ContentImpl.LaunchContent, userIndex, item.raw or item)
            if ok and res ~= false then
                return true
            end
        end
        if xbox.App and type(xbox.App.LaunchTitle) == "function" then
            local ok, res = pcall(xbox.App.LaunchTitle, item.titleId, item.path)
            if ok and res ~= false then
                return true
            end
        end
    end
    if type(_G.EcLaunchFromSystemPackage) == "function" and item.path ~= "" then
        local ok = pcall(_G.EcLaunchFromSystemPackage, item.path)
        if ok then
            return true
        end
    end
    if type(_G.LaunchTitle) == "function" and item.titleId ~= "" then
        local ok = pcall(_G.LaunchTitle, item.titleId)
        if ok then
            return true
        end
    end
    return false
end

local function OpenAchievements(item, userIndex)
    local titleId = item and item.titleId or ""
    local xbox = _G.Xbox
    if xbox and xbox.App and type(xbox.App.ShowAchievementsUI) == "function" then
        local ok = pcall(xbox.App.ShowAchievementsUI, userIndex, titleId)
        if ok then
            return true
        end
    end
    if type(_G.ShowAchievementsUI) == "function" then
        local ok = pcall(_G.ShowAchievementsUI, userIndex, titleId)
        if ok then
            return true
        end
    end
    if type(_G.EcShowAchievementsUI) == "function" then
        local ok = pcall(_G.EcShowAchievementsUI, titleId)
        if ok then
            return true
        end
    end
    return false
end

-- Forward declarations for mutual navigation between library and details views.
local ShowContentLibrary
local ShowContentDetails

-- ------------------------------------------------------------------ views
local function ResolveDetailsItem(userIndex, params, isApp)
    local item = nil
    if type(params) == "table" and type(params.item) == "table" then
        item = NormalizeItem(params.item)
    end

    local titleId = GetParam(params, "TitleId", "titleId", "TitleID", "title_id")
    local contentId = GetParam(params, "ContentId", "contentId", "ContentID", "content_id", "Id", "id")
    local title = GetParam(params, "Title", "Name", "_RootTitle", "DisplayName")
    local description = GetParam(params, "Description")
    local publisher = GetParam(params, "Publisher")

    if not item and (titleId or contentId) then
        local installed = EnumerateContent(userIndex, {})
        local wantTitle = titleId and Lower(tostring(titleId)) or ""
        local wantContent = contentId and Lower(tostring(contentId)) or ""
        for _, cand in ipairs(installed) do
            if (wantContent ~= "" and Lower(cand.contentId) == wantContent)
                or (wantTitle ~= "" and Lower(cand.titleId) == wantTitle) then
                item = cand
                break
            end
        end
    end

    if not item then
        item = {
            title       = (title and tostring(title) ~= "" and tostring(title))
                or (titleId and ("Title " .. tostring(titleId)))
                or (isApp and "App Details" or "Game Details"),
            titleId     = titleId and tostring(titleId) or "",
            contentId   = contentId and tostring(contentId) or "",
            contentType = isApp and "app" or "game",
            category    = "",
            libraryType = isApp and "apps" or "games",
            path        = "",
            description = description and tostring(description) or "",
            publisher   = publisher and tostring(publisher) or "",
            lastPlayed  = 0,
            isApp       = isApp == true,
            raw         = nil,
        }
    end
    return item
end

ShowContentDetails = function(userIndex, params, isApp)
    local item = ResolveDetailsItem(userIndex, params, isApp)
    local scene = SafeCreateScene("DashAppHostScene")
    local listName = isApp and "AppDetailsList" or "ContentDetailsList"
    local panel = SafeCreateList(scene, listName)

    if type(scene) == "table" then
        scene.route = isApp and "appdetails" or "contentdetails"
        scene.title = item.title
        scene.item = item
    end

    local playLabel = item.isApp and "Launch App" or "Play Game"
    SafeAddItem(panel, playLabel, { action = "launch", item = item }, function()
        LaunchItem(item, userIndex)
    end)

    if not item.isApp then
        SafeAddItem(panel, "Achievements", { action = "achievements", item = item }, function()
            OpenAchievements(item, userIndex)
        end)
    end

    if item.titleId ~= "" then
        SafeAddItem(panel, "Title ID: " .. item.titleId, { action = "info", titleId = item.titleId })
    end
    if item.publisher ~= "" then
        SafeAddItem(panel, "Publisher: " .. item.publisher, { action = "info" })
    end
    if item.description ~= "" then
        SafeAddItem(panel, item.description, { action = "info" })
    end

    local backLib = item.isApp and "apps" or "games"
    SafeAddItem(panel, "Back to Library", { action = "back", libraryType = backLib }, function()
        ShowContentLibrary(userIndex, { _LibraryType = backLib }, backLib, "contentlibrary")
    end)

    return SafeShowScene(scene)
end

ShowContentLibrary = function(userIndex, params, defaultLibraryType, routeName)
    params = params or {}
    local libraryType = Lower(Trim(GetParam(params, "_LibraryType", "LibraryType", "libraryType") or defaultLibraryType or ""))
    local category = GetParam(params, "Category", "category")
    local slotCount = ParseInt(GetParam(params, "_SlotCount", "SlotCount", "slotCount"), 0)
    local sortOrder = ParseInt(GetParam(params, "SortOrder", "sortOrder"), 0)
    local quickplay = ParseBool(GetParam(params, "_Quickplay", "Quickplay"))
    local directLaunch = ParseBool(GetParam(params, "_Launch", "Launch"))

    local defaultTitle = "My Games"
    if libraryType == "apps" then
        defaultTitle = "My Apps"
    elseif libraryType == "video" then
        defaultTitle = "Video Collection"
    elseif quickplay then
        defaultTitle = "Recent"
    elseif routeName == "contentlist" then
        defaultTitle = "Content"
    end
    local rootTitle = GetParam(params, "_RootTitle", "RootTitle", "Title") or defaultTitle

    local items = EnumerateContent(userIndex, {
        libraryType = libraryType,
        category    = category,
        slotCount   = slotCount,
        sortOrder   = sortOrder,
        quickplay   = quickplay,
    })

    local scene = SafeCreateScene("DashAppHostScene")
    local listName = (routeName == "contentlist") and "ContentList" or "ContentLibraryList"
    local panel = SafeCreateList(scene, listName)

    if type(scene) == "table" then
        scene.route = routeName or "contentlibrary"
        scene.title = tostring(rootTitle)
        scene.libraryType = libraryType
        scene.itemCount = #items
    end

    if #items == 0 then
        local emptyMsg = "No games found"
        if libraryType == "apps" then
            emptyMsg = "No apps found"
        elseif libraryType == "video" then
            emptyMsg = "No videos found"
        elseif routeName == "contentlist" then
            emptyMsg = "No content found"
        end
        SafeAddItem(panel, emptyMsg, { action = "empty", libraryType = libraryType })
    else
        for _, entry in ipairs(items) do
            local captured = entry
            SafeAddItem(panel, captured.title, captured, function()
                if directLaunch then
                    if not LaunchItem(captured, userIndex) then
                        ShowContentDetails(userIndex, { item = captured }, captured.isApp)
                    end
                else
                    ShowContentDetails(userIndex, { item = captured }, captured.isApp)
                end
            end)
        end
    end

    return SafeShowScene(scene)
end

local function ShowMarketplaceFallback(userIndex, params, routeName)
    local scene = SafeCreateScene("DashAppHostScene")
    local panel = SafeCreateList(scene, "MarketplaceFallbackList")
    local libType = "games"
    local heading = "Games Marketplace"
    if routeName == "appsmp" then
        libType = "apps"
        heading = "Apps Marketplace"
    elseif routeName == "videosmp" then
        libType = "video"
        heading = "Video Marketplace"
    end

    if type(scene) == "table" then
        scene.route = routeName
        scene.title = heading
    end

    SafeAddItem(panel, "OpenPak: Browse installed items in your library", { action = "notice", route = routeName })
    SafeAddItem(panel, libType == "apps" and "Open My Apps" or "Open My Games", { action = "library", libraryType = libType }, function()
        ShowContentLibrary(userIndex, { _LibraryType = libType }, libType, "contentlibrary")
    end)

    return SafeShowScene(scene)
end

local function ShowActivityView(userIndex, params, routeName)
    local scene = SafeCreateScene("DashAppHostScene")
    local panel = SafeCreateList(scene, "ActivityList")

    local heading = "Activity Feed"
    local emptyMsg = "No recent activity"
    if routeName == "activityalerts" then
        heading = "Activity Alerts"
        emptyMsg = "No activity alerts"
    elseif routeName == "activitydetails" then
        heading = "Activity Details"
        emptyMsg = "Activity item unavailable"
    end

    if type(scene) == "table" then
        scene.route = routeName
        scene.title = heading
    end

    SafeAddItem(panel, emptyMsg, { action = "empty", route = routeName })
    SafeAddItem(panel, "Open My Games", { action = "library", libraryType = "games" }, function()
        ShowContentLibrary(userIndex, { _LibraryType = "games" }, "games", "contentlibrary")
    end)

    return SafeShowScene(scene)
end

local function DispatchRoute(route, userIndex, params)
    if route == "contentlibrary" or route == "nativecontentlibrary" then
        return ShowContentLibrary(userIndex, params, "", "contentlibrary")
    elseif route == "gameslibrary" then
        return ShowContentLibrary(userIndex, params, "games", "contentlibrary")
    elseif route == "applibrary" then
        return ShowContentLibrary(userIndex, params, "apps", "contentlibrary")
    elseif route == "contentlist" then
        return ShowContentLibrary(userIndex, params, "", "contentlist")
    elseif route == "contentdetails" or route == "gamedetails" then
        return ShowContentDetails(userIndex, params, false)
    elseif route == "appdetails" then
        return ShowContentDetails(userIndex, params, true)
    elseif route == "appsmp" or route == "gamesmp" or route == "videosmp" then
        return ShowMarketplaceFallback(userIndex, params, route)
    elseif route == "activityfeed" or route == "activitydetails" or route == "activityalerts" then
        return ShowActivityView(userIndex, params, route)
    elseif route == "pamoverlay" then
        local sub = params and params._OverlaySubRoute or ""
        if sub ~= "" and sub ~= "pamoverlay" and sub ~= "overlay" then
            if sub == "contentlibrary" or sub == "gameslibrary" or sub == "applibrary"
                or sub == "contentlist" or sub == "contentdetails" or sub == "gamedetails"
                or sub == "appdetails" or sub == "appsmp" or sub == "gamesmp"
                or sub == "activityfeed" or sub == "activitydetails" or sub == "activityalerts" then
                return DispatchRoute(sub, userIndex, params)
            end
        end
        local scene = SafeCreateScene("DashAppHostScene")
        local panel = SafeCreateList(scene, "PamOverlayList")
        if type(scene) == "table" then
            scene.route = "pamoverlay"
            scene.title = "OpenPak"
            scene.overlay = true
        end
        SafeAddItem(panel, "Open My Games", { action = "library", libraryType = "games" }, function()
            ShowContentLibrary(userIndex, { _LibraryType = "games" }, "games", "contentlibrary")
        end)
        return SafeShowScene(scene)
    end

    -- Unknown route: degrade safely to the signed-in games library.
    return ShowContentLibrary(userIndex, params, "games", "contentlibrary")
end

-- ----------------------------------------------------------- entry points
-- [V] called by the 17559 dash host (FUN_927cef98) before Main, if defined.
function SetAppConfig(cfg)
    _cfg = type(cfg) == "table" and cfg or {}
end

-- [V] required global; the host calls Main(args) with nil or a launch URI string.
function Main(args)
    local route, params = ParseLaunchArgs(args)
    local userIndex = ParseInt(GetParam(params, "userIndex", "UserIndex", "_UserIndex"), nil)
        or ParseInt(_cfg and _cfg.userIndex, 0)
    return DispatchRoute(route, userIndex, params)
end

-- Optional background entry; safe no-op.
function BackgroundApp()
end

-- Export entry points into _G as well as the module table: dash FUN_927cef98
-- looks up SetAppConfig and Main via lua_getfield(L, LUA_GLOBALSINDEX, ...).
_G.SetAppConfig  = SetAppConfig
_G.Main          = Main
_G.BackgroundApp = BackgroundApp
