-- HackrLFG: a compact, modern view of the Group Finder's search results.
--
-- Every listing becomes one row:
--   [TANK] [HEALER] [DPS] [DPS] [DPS]   Title / activity          age
--                                       notes...
-- Each slot shows the member's class icon and level on a role-coloured chip.
-- Empty slots stay in place, tinted by the role they are waiting for.
--
-- The search box filters on activity, leader and member names and zones.
-- Several words must ALL match; a word starting with "-" excludes. Listing
-- titles and notes reach addons only as protected "|K...|k" tokens, so they
-- are shown but cannot be searched.
--
-- Forever runs a modern engine: inside dungeons and raids some listing values
-- are "secret" and erroring to compare, concatenate or lowercase. Everything
-- read from C_LFGList goes through Readable() before it is used in Lua logic;
-- secret values are still handed straight to SetText, which accepts them.

local ADDON_NAME = ...

---------------------------------------------------------------------------
-- Theme
---------------------------------------------------------------------------

local FONT = "Fonts\\ARIALN.TTF"

-- shadcn/ui "zinc" dark palette, with the Hackr family green as primary.
local C = {
	bg      = { 0.035, 0.035, 0.043, 0.98 }, -- zinc-950 background
	popover = { 0.035, 0.035, 0.043, 1 },
	panel   = { 1, 1, 1, 0.03 },             -- input / outline-button fill
	hover   = { 1, 1, 1, 0.06 },             -- accent (hover) fill
	line    = { 1, 1, 1, 0.08 },
	border  = { 0.153, 0.153, 0.165, 1 },    -- zinc-800
	control = { 0.32, 0.32, 0.35, 1 },       -- checkbox edge
	badge   = { 0.153, 0.153, 0.165, 1 },    -- secondary badge
	text    = { 0.98, 0.98, 0.98 },          -- zinc-50
	muted   = { 0.63, 0.63, 0.67 },          -- zinc-400
	faint   = { 0.44, 0.44, 0.48 },          -- zinc-500
	accent  = { 0.2, 1, 0.6 },               -- Hackr family green (same as HackrAH)
}

local ROLE_COLOR = {
	TANK    = { 0.23, 0.46, 0.96 }, -- blue
	HEALER  = { 0.19, 0.72, 0.43 }, -- green
	DAMAGER = { 0.89, 0.26, 0.31 }, -- red
	NONE    = { 0.42, 0.45, 0.52 }, -- unknown role
}
local ROLE_LETTER = { TANK = "T", HEALER = "H", DAMAGER = "D" }
local SLOT_ORDER = { "TANK", "HEALER", "DAMAGER", "DAMAGER", "DAMAGER" }

local WIDTH      = 640
local NUM_ROWS   = 12
local ROW_H      = 34
local ROW_GAP    = 2
local PAD        = 12
local SLOT_W     = 44
local SLOT_H     = 22
local SLOT_GAP   = 3
local SLOTS_W    = #SLOT_ORDER * SLOT_W + (#SLOT_ORDER - 1) * SLOT_GAP
local HEADER_H   = 44
local SEARCH_H   = 32
local FILTER_H   = 28
local COLHEAD_H  = 24
local FOOTER_H   = 26
local LIST_H     = NUM_ROWS * ROW_H + (NUM_ROWS - 1) * ROW_GAP
local TOOLBAR_TOP = HEADER_H + 12
local FILTER_TOP  = TOOLBAR_TOP + SEARCH_H + 8
local COL_TOP     = FILTER_TOP + FILTER_H + 6
local HEIGHT     = COL_TOP + COLHEAD_H + LIST_H + 8 + FOOTER_H

---------------------------------------------------------------------------
-- Secret-safe helpers
---------------------------------------------------------------------------

local canaccess = canaccessvalue or function() return true end

local function Readable(value, fallback)
	if value == nil or not canaccess(value) then
		return fallback
	end
	return value
end

local function ReadableString(value)
	value = Readable(value, nil)
	if type(value) == "string" and value ~= "" then
		return value
	end
end

-- Listing titles and notes can arrive as protected "|K...|k" tokens: the
-- client draws them as text, but Lua only sees the token. Try to get plain
-- text back by letting a FontString resolve it; nil means it stays protected.
local decoder = UIParent:CreateFontString(nil, "OVERLAY")
decoder:SetFont(FONT, 12, "")
decoder:Hide()

local function IsProtected(s)
	return s:find("|K", 1, true) ~= nil
end

local function PlainText(value)
	local s = ReadableString(value)
	if not s then return nil end
	if not IsProtected(s) then return s end
	decoder:SetText(s)
	local t = decoder:GetText()
	if t and canaccess(t) and type(t) == "string" and not IsProtected(t) then return t end
	return nil
end

local CLASS_ATLAS = {}
for _, class in ipairs(CLASS_SORT_ORDER or {}) do
	CLASS_ATLAS[class] = "groupfinder-icon-class-" .. class:lower()
end

local function SetClassIcon(tex, class)
	class = Readable(class, nil)
	if not class then
		tex:Hide()
		return
	end
	local atlas = CLASS_ATLAS[class]
	if atlas and C_Texture and C_Texture.GetAtlasInfo and C_Texture.GetAtlasInfo(atlas) then
		tex:SetAtlas(atlas, false)
		tex:SetTexCoord(0, 1, 0, 1)
		tex:Show()
		return
	end
	local coords = CLASS_ICON_TCOORDS and CLASS_ICON_TCOORDS[class]
	if coords then
		tex:SetTexture("Interface\\GLUES\\CHARACTERCREATE\\UI-CHARACTERCREATE-CLASSES")
		tex:SetTexCoord(coords[1] + 0.015, coords[2] - 0.015, coords[3] + 0.015, coords[4] - 0.015)
		tex:Show()
		return
	end
	tex:Hide()
end

local function ClassColor(class)
	class = Readable(class, nil)
	local c = class and RAID_CLASS_COLORS and RAID_CLASS_COLORS[class]
	if c then return c.r, c.g, c.b end
	return C.text[1], C.text[2], C.text[3]
end

local function FormatAge(age)
	age = Readable(age, nil)
	if type(age) ~= "number" then return "" end
	if age < 60 then return "now" end
	if age < 3600 then return math.floor(age / 60) .. "m" end
	return math.floor(age / 3600) .. "h"
end

---------------------------------------------------------------------------
-- Data
---------------------------------------------------------------------------

local activityNames = {}
local function ActivityName(activityID)
	activityID = Readable(activityID, nil)
	if not activityID then return nil end
	local cached = activityNames[activityID]
	if cached ~= nil then return cached or nil end
	local name
	local info = C_LFGList.GetActivityInfoTable and C_LFGList.GetActivityInfoTable(activityID)
	if info then
		if LFGUtil_GetActivityInfoName then
			local ok, n = pcall(LFGUtil_GetActivityInfoName, info)
			if ok then name = ReadableString(n) end
		end
		name = name or ReadableString(info.fullName) or ReadableString(info.shortName)
	end
	activityNames[activityID] = name or false
	return name
end

-- The most players an activity allows (5 for a dungeon, 10 for UBRS, ...);
-- 0 when the client doesn't say.
local activitySizes = {}
local function ActivityMaxPlayers(activityID)
	activityID = Readable(activityID, nil)
	if not activityID then return 0 end
	if activitySizes[activityID] then return activitySizes[activityID] end
	local size = 0
	local info = C_LFGList.GetActivityInfoTable and C_LFGList.GetActivityInfoTable(activityID)
	if info then
		local n = Readable(info.maxNumPlayers, nil)
		if type(n) == "number" then size = n end
	end
	activitySizes[activityID] = size
	return size
end

local ROLE_TOKEN = { TANK = "TANK", HEALER = "HEALER", DAMAGER = "DAMAGER", DPS = "DAMAGER" }

local function MemberRole(info)
	local assigned = Readable(info.assignedRole, nil)
	if type(assigned) == "string" and ROLE_TOKEN[assigned] then
		return ROLE_TOKEN[assigned]
	end
	local roles = Readable(info.lfgRoles, nil)
	if type(roles) == "table" then
		if roles.tank then return "TANK" end
		if roles.healer then return "HEALER" end
		if roles.dps then return "DAMAGER" end
	end
	return "NONE"
end

local function ReadMember(resultID, index)
	local getter = C_LFGList.GetSearchResultPlayerInfo or C_LFGList.GetSearchResultMemberInfo
	if not getter then return nil end
	local ok, info = pcall(getter, resultID, index)
	if not ok or type(info) ~= "table" then return nil end
	return {
		name   = info.name,         -- may be secret: only SetText it
		class  = info.classFilename,
		level  = info.level,
		area   = info.areaName,
		role   = MemberRole(info),
		roles  = Readable(info.lfgRoles, nil),
	}
end

-- Fill TANK / HEALER / DPS / DPS / DPS in that order. Members whose role does
-- not fit a free matching slot (a 2nd tank, an unknown role) take the next
-- empty slot, DPS slots first, and keep their own colour.
-- Big groups (UBRS, raids) get two parties' worth of slots: T H D D D twice,
-- so the second tank and healer have a visible home in row two.
local function BuildSlots(members, big)
	local slots = {}
	for pass = 1, big and 2 or 1 do
		for _, role in ipairs(SLOT_ORDER) do
			slots[#slots + 1] = { role = role }
		end
	end
	local leftovers = {}
	for _, m in ipairs(members) do
		local placed = false
		for _, slot in ipairs(slots) do
			if not slot.member and slot.role == m.role then
				slot.member, placed = m, true
				break
			end
		end
		if not placed then leftovers[#leftovers + 1] = m end
	end
	local overflow = 0
	for _, m in ipairs(leftovers) do
		local placed = false
		for _, slot in ipairs(slots) do -- empty DPS slots first, then T/H
			if slot.role == "DAMAGER" and not slot.member then
				slot.member, placed = m, true
				break
			end
		end
		if not placed then
			for _, slot in ipairs(slots) do
				if not slot.member then
					slot.member, placed = m, true
					break
				end
			end
		end
		if not placed then overflow = overflow + 1 end
	end
	return slots, overflow
end

local function ReadResult(resultID)
	local ok, info = pcall(C_LFGList.GetSearchResultInfo, resultID)
	if not ok or type(info) ~= "table" then return nil end
	if Readable(info.isDelisted, false) == true then return nil end

	local r = {
		id      = resultID,
		info    = info,
		leader  = info.leaderName,
		notes   = info.comment,
		title   = info.name,
		age     = info.age,
		hasSelf = Readable(info.hasSelf, false) == true,
		acts    = {},
		members = {},
	}

	local activityIDs = Readable(info.activityIDs, nil)
	if type(activityIDs) ~= "table" then activityIDs = { info.activityID } end
	r.maxPlayers = 0
	for _, id in ipairs(activityIDs) do
		local n = ActivityName(id)
		if n then r.acts[#r.acts + 1] = n end
		r.maxPlayers = math.max(r.maxPlayers, ActivityMaxPlayers(id))
	end

	local num = Readable(info.numMembers, nil)
	if type(num) == "number" then
		r.num = num
		for i = 1, num do
			local m = ReadMember(resultID, i)
			if m then r.members[#r.members + 1] = m end
		end
	end
	r.isSolo = r.num == 1
	-- A solo player can sign up for several roles (e.g. Tank OR DPS). Keep
	-- them all, in slot order, so the chip can show every one.
	local solo = r.isSolo and r.members[1]
	if solo and type(solo.roles) == "table" then
		local offered = {}
		if solo.roles.tank then offered[#offered + 1] = "TANK" end
		if solo.roles.healer then offered[#offered + 1] = "HEALER" end
		if solo.roles.dps then offered[#offered + 1] = "DAMAGER" end
		if #offered > 1 then
			solo.offered = offered
			solo.role = offered[1] -- sits in its first role's slot
		end
	end
	-- Two rows when the dungeon allows more than 5, or the group already has
	-- more than 5 (in case the activity's size can't be read).
	r.big = r.maxPlayers > 5 or (r.num or 0) > 5
	r.slots, r.overflow = BuildSlots(r.members, r.big)
	if r.big then
		local tally = { TANK = 0, HEALER = 0, DAMAGER = 0, NONE = 0 }
		for _, m in ipairs(r.members) do tally[m.role] = (tally[m.role] or 0) + 1 end
		r.tally = tally
	end

	-- Search haystack: only readable strings, lowercased once.
	local parts = {}
	local function add(v)
		local s = PlainText(v)
		if s then parts[#parts + 1] = s end
	end
	local rawNotes = ReadableString(info.comment)
	r.notesHidden = rawNotes ~= nil and PlainText(rawNotes) == nil
	add(info.comment); add(info.name); add(info.leaderName)
	for _, a in ipairs(r.acts) do add(a) end
	for _, m in ipairs(r.members) do add(m.name); add(m.area) end
	local okHay, hay = pcall(function() return table.concat(parts, "\n"):lower() end)
	r.hay = okHay and hay or ""
	r.searchable = #parts > 0
	return r
end

local function GetResultIDs()
	-- Unfiltered on purpose: Blizzard's filtered list applies its own rules.
	local fn = C_LFGList.GetSearchResults or C_LFGList.GetFilteredSearchResults
	if not fn then return {} end
	local ok, a, b = pcall(fn)
	if not ok then return {} end
	if type(b) == "table" then return b end
	if type(a) == "table" then return a end
	return {}
end

---------------------------------------------------------------------------
-- UI primitives
---------------------------------------------------------------------------

local function Fill(parent, color, layer, sublevel)
	local t = parent:CreateTexture(nil, layer or "BACKGROUND", nil, sublevel or 0)
	t:SetColorTexture(color[1], color[2], color[3], color[4] or 1)
	return t
end

local function Outline(frame, color)
	local edges = {}
	for i = 1, 4 do
		local t = frame:CreateTexture(nil, "BORDER")
		t:SetColorTexture(color[1], color[2], color[3], color[4] or 1)
		edges[i] = t
	end
	edges[1]:SetPoint("TOPLEFT"); edges[1]:SetPoint("TOPRIGHT"); edges[1]:SetHeight(1)
	edges[2]:SetPoint("BOTTOMLEFT"); edges[2]:SetPoint("BOTTOMRIGHT"); edges[2]:SetHeight(1)
	edges[3]:SetPoint("TOPLEFT"); edges[3]:SetPoint("BOTTOMLEFT"); edges[3]:SetWidth(1)
	edges[4]:SetPoint("TOPRIGHT"); edges[4]:SetPoint("BOTTOMRIGHT"); edges[4]:SetWidth(1)
	return edges
end

local function SetOutline(edges, r, g, b, a)
	if edges.isRound then return edges:SetColorTexture(r, g, b, a) end
	for _, t in ipairs(edges) do t:SetColorTexture(r, g, b, a) end
end

-- Rounded shapes (shadcn's rounded-md) ---------------------------------------
-- WoW has no border-radius, so the addon ships small white rounded textures
-- (textures/*.tga, made by media/make_textures.py) and 9-slices them: corners
-- stay crisp, edges and middle stretch. Tinted with vertex colour.
local TEX = "Interface\\AddOns\\" .. ADDON_NAME .. "\\textures\\"
local SLICE = 12 / 32

local Round = {}
Round.__index = Round
function Round:SetColorTexture(r, g, b, a)
	for _, t in ipairs(self) do t:SetVertexColor(r, g, b, a or 1) end
end
function Round:SetShown(shown) for _, t in ipairs(self) do t:SetShown(shown) end end
function Round:Show() self:SetShown(true) end
function Round:Hide() self:SetShown(false) end
function Round:SetAllPoints() end -- it already fills its parent

-- file: "round" (fill), "ring" (1px border), "halo" (3px focus ring, use
-- radius 9 / out 3), "ring_sm" (1px border at radius 4).
-- out: grow past the parent's edges by this much.
local function NineSlice(parent, file, color, layer, sublevel, radius, out)
	radius, out = radius or 6, out or 0
	local s = setmetatable({ isRound = true }, Round)
	local tc = { 0, SLICE, 1 - SLICE, 1 }
	for row = 1, 3 do
		for col = 1, 3 do
			local t = parent:CreateTexture(nil, layer or "BACKGROUND", nil, sublevel or 0)
			t:SetTexture(TEX .. file)
			t:SetTexCoord(tc[col], tc[col + 1], tc[row], tc[row + 1])
			s[#s + 1] = t
		end
	end
	local tl, tm, tr, ml, mm, mr, bl, bm, br = unpack(s)
	for _, c in ipairs({ tl, tr, bl, br }) do c:SetSize(radius, radius) end
	tl:SetPoint("TOPLEFT", -out, out)
	tr:SetPoint("TOPRIGHT", out, out)
	bl:SetPoint("BOTTOMLEFT", -out, -out)
	br:SetPoint("BOTTOMRIGHT", out, -out)
	tm:SetPoint("TOPLEFT", tl, "TOPRIGHT");   tm:SetPoint("BOTTOMRIGHT", tr, "BOTTOMLEFT")
	bm:SetPoint("TOPLEFT", bl, "TOPRIGHT");   bm:SetPoint("BOTTOMRIGHT", br, "BOTTOMLEFT")
	ml:SetPoint("TOPLEFT", tl, "BOTTOMLEFT"); ml:SetPoint("BOTTOMRIGHT", bl, "TOPRIGHT")
	mr:SetPoint("TOPLEFT", tr, "BOTTOMLEFT"); mr:SetPoint("BOTTOMRIGHT", br, "TOPRIGHT")
	mm:SetPoint("TOPLEFT", tl, "BOTTOMRIGHT"); mm:SetPoint("BOTTOMRIGHT", br, "TOPLEFT")
	s:SetColorTexture(color[1], color[2], color[3], color[4] or 1)
	return s
end

local function Icon(parent, file, size, color, layer)
	local t = parent:CreateTexture(nil, layer or "OVERLAY")
	t:SetTexture(TEX .. file)
	t:SetSize(size, size)
	t:SetVertexColor(color[1], color[2], color[3], color[4] or 1)
	return t
end

-- Card / popover surface: rounded fill, 1px border, soft shadow.
local function Surface(frame, fill, border)
	NineSlice(frame, "halo", { 0, 0, 0, 0.35 }, "BACKGROUND", -8, 9, 3)
	frame.bg = NineSlice(frame, "round", fill or C.popover, "BACKGROUND", -7)
	frame.edges = NineSlice(frame, "ring", border or C.border, "BORDER")
end

local function Label(parent, size, color, justify)
	local fs = parent:CreateFontString(nil, "OVERLAY")
	fs:SetFont(FONT, size, "")
	fs:SetTextColor(color[1], color[2], color[3], color[4] or 1)
	fs:SetJustifyH(justify or "LEFT")
	fs:SetWordWrap(false)
	return fs
end

local function FlatButton(parent, text, width)
	-- shadcn "outline" button: faint fill, zinc-800 border, lighter on hover.
	local b = CreateFrame("Button", nil, parent)
	b:SetSize(width, 28)
	b.bg = NineSlice(b, "round", C.panel)
	b.edges = NineSlice(b, "ring", C.border, "BORDER")
	b.label = Label(b, 13, C.text, "CENTER")
	b.label:SetPoint("CENTER")
	b.label:SetText(text)
	b:SetScript("OnEnter", function(self) self.bg:SetColorTexture(unpack(C.hover)) end)
	b:SetScript("OnLeave", function(self) self.bg:SetColorTexture(unpack(C.panel)) end)
	return b
end

---------------------------------------------------------------------------
-- Main window
---------------------------------------------------------------------------

local db
local results, visible = {}, {}
local offset = 0

local F = CreateFrame("Frame", "HackrLFGFrame", UIParent)
F:SetSize(WIDTH, HEIGHT)
F:SetFrameStrata("HIGH")
F:SetToplevel(true)
F:SetClampedToScreen(true)
F:SetMovable(true)
F:EnableMouse(true)
F:RegisterForDrag("LeftButton")
F:Hide()
tinsert(UISpecialFrames, "HackrLFGFrame")

-- Card: rounded, soft shadow, green-tinted edge (Hackr family).
Surface(F, C.bg, { 0.2, 1, 0.6, 0.3 })

F:SetScript("OnDragStart", function(self) self:StartMoving() end)
F:SetScript("OnDragStop", function(self)
	self:StopMovingOrSizing()
	local point, _, relPoint, x, y = self:GetPoint()
	db.pos = { point, relPoint, x, y }
	db.moved = true
end)

-- Header: same title bar as HackrAH ("> HackrAH  v0.1.5") -----------------
local HACKR_GREEN = { 0.2, 1, 0.6 }
local STD_FONT = STANDARD_TEXT_FONT or "Fonts\\FRIZQT__.TTF"

local function HackrText(parent, size, color, justify)
	local fs = parent:CreateFontString(nil, "OVERLAY")
	fs:SetFont(STD_FONT, size, "")
	fs:SetShadowOffset(1, -1)
	fs:SetShadowColor(0, 0, 0, 0.9)
	fs:SetTextColor(color[1], color[2], color[3])
	fs:SetJustifyH(justify or "LEFT")
	fs:SetWordWrap(false)
	return fs
end

local title = HackrText(F, 17, C.text)
title:SetPoint("LEFT", F, "TOPLEFT", 14, -HEADER_H / 2)
title:SetText("|cff33ff99>|r |cff33ff99Hackr|r|cffffffffLFG|r")

local GetMeta = (C_AddOns and C_AddOns.GetAddOnMetadata) or GetAddOnMetadata
local version = GetMeta and GetMeta(ADDON_NAME, "Version")
local versionText = HackrText(F, 10, C.muted)
versionText:SetPoint("LEFT", title, "RIGHT", 8, -2)
-- The packager writes the git tag (e.g. "v1.0.1") into the .toc; running
-- straight from the source folder it is still "@project-version@".
if type(version) == "string" and version:find("@", 1, true) then
	versionText:SetText("dev")
elseif type(version) == "string" then
	versionText:SetText("v" .. version:gsub("^v", ""))
end

local countText = Label(F, 12, C.muted)
countText:SetPoint("LEFT", versionText, "RIGHT", 14, 1)

local closeBtn = CreateFrame("Button", nil, F)
closeBtn:SetSize(28, 28)
closeBtn:SetPoint("TOPRIGHT", -7, -(HEADER_H - 28) / 2)
closeBtn.label = HackrText(closeBtn, 17, C.muted, "CENTER")
closeBtn.label:SetPoint("CENTER")
closeBtn.label:SetText("x")
closeBtn:SetScript("OnEnter", function(self) self.label:SetTextColor(1, 0.38, 0.38) end)
closeBtn:SetScript("OnLeave", function(self) self.label:SetTextColor(C.muted[1], C.muted[2], C.muted[3]) end)
closeBtn:SetScript("OnClick", function() F:Hide() end)

local headerLine = Fill(F, { HACKR_GREEN[1], HACKR_GREEN[2], HACKR_GREEN[3], 0.18 }, "ARTWORK")
headerLine:SetHeight(1)
headerLine:SetPoint("TOPLEFT", 0, -HEADER_H)
headerLine:SetPoint("TOPRIGHT", 0, -HEADER_H)

-- Toolbar: [Select dungeon] [Input] [Search] ---------------------------------
-- Styled after shadcn/ui: outline controls, rounded-md, zinc borders, a
-- green focus ring, and a solid primary button.

-- Select trigger
local dropBtn = FlatButton(F, "", 210)
dropBtn:SetHeight(SEARCH_H)
dropBtn:SetPoint("TOPLEFT", PAD, -TOOLBAR_TOP)
dropBtn.label:ClearAllPoints()
dropBtn.label:SetPoint("LEFT", 12, 0)
dropBtn.label:SetPoint("RIGHT", -30, 0)
dropBtn.label:SetJustifyH("LEFT")
dropBtn.chevron = Icon(dropBtn, "chevron", 14, C.faint)
dropBtn.chevron:SetPoint("RIGHT", -10, 0)

-- Primary button
local goBtn = FlatButton(F, "Search", 88)
goBtn:SetHeight(SEARCH_H)
goBtn:SetPoint("TOPRIGHT", -PAD, -TOOLBAR_TOP)
local PRIMARY, PRIMARY_HOVER = { 0.16, 0.85, 0.52 }, { 0.30, 0.92, 0.64 }
local function MakePrimary(b)
	b.label:SetFont(FONT, 13, "")
	b.label:SetTextColor(0.02, 0.07, 0.04)
	b.label:SetShadowOffset(0, 0)
	b.bg:SetColorTexture(PRIMARY[1], PRIMARY[2], PRIMARY[3], 1)
	SetOutline(b.edges, PRIMARY[1], PRIMARY[2], PRIMARY[3], 1)
	b:SetScript("OnEnter", function(self) self.bg:SetColorTexture(PRIMARY_HOVER[1], PRIMARY_HOVER[2], PRIMARY_HOVER[3], 1) end)
	b:SetScript("OnLeave", function(self) self.bg:SetColorTexture(PRIMARY[1], PRIMARY[2], PRIMARY[3], 1) end)
end
MakePrimary(goBtn)

-- Input
local search = CreateFrame("EditBox", "HackrLFGSearchBox", F)
search:SetHeight(SEARCH_H)
search:SetPoint("TOPLEFT", dropBtn, "TOPRIGHT", 8, 0)
search:SetPoint("TOPRIGHT", goBtn, "TOPLEFT", -8, 0)
search:SetAutoFocus(false)
search:SetFont(FONT, 13, "")
search:SetTextColor(unpack(C.text))
search:SetTextInsets(32, 28, 0, 0)
search.bg = NineSlice(search, "round", C.panel)
search.edges = NineSlice(search, "ring", C.border, "BORDER")
search.ring = NineSlice(search, "halo", { C.accent[1], C.accent[2], C.accent[3], 0.25 }, "BACKGROUND", -2, 9, 3)
search.ring:Hide()

local glass = Icon(search, "search", 14, C.faint, "ARTWORK")
glass:SetPoint("LEFT", 11, 0)

local placeholder = Label(search, 13, C.faint)
placeholder:SetPoint("LEFT", search, "LEFT", 32, 0)
placeholder:SetText("Filter players, dungeons, zones…")

local clearBtn = CreateFrame("Button", nil, search)
clearBtn:SetSize(22, 22)
clearBtn:SetPoint("RIGHT", -5, 0)
clearBtn.icon = Icon(clearBtn, "x", 12, C.faint)
clearBtn.icon:SetPoint("CENTER")
clearBtn:SetScript("OnEnter", function(self) self.icon:SetVertexColor(unpack(C.text)) end)
clearBtn:SetScript("OnLeave", function(self) self.icon:SetVertexColor(unpack(C.faint)) end)
clearBtn:Hide()
clearBtn:SetScript("OnClick", function() search:SetText(""); search:ClearFocus() end)

search:SetScript("OnEscapePressed", search.ClearFocus)
search:SetScript("OnEnterPressed", search.ClearFocus)
search:SetScript("OnEditFocusGained", function(self)
	SetOutline(self.edges, C.accent[1], C.accent[2], C.accent[3], 0.9)
	self.ring:Show()
end)
search:SetScript("OnEditFocusLost", function(self)
	SetOutline(self.edges, unpack(C.border))
	self.ring:Hide()
end)

---------------------------------------------------------------------------
-- Filter bar: [+ Hide classes | Rogue Mage] [x No Rogue] [Reset x] ... [Sort]
--
-- db.hideClasses = { ROGUE = true, ... }: listings with any of these classes
-- are hidden. "No <my class>" is a one-click shortcut for my own class.
---------------------------------------------------------------------------

local function MyClass()
	local localized, file = UnitClass("player")
	return file, localized
end

local function HiddenClasses()
	if not db then return {} end
	if type(db.hideClasses) ~= "table" then
		db.hideClasses = {}
		if db.noMyClass then -- setting from the first version of the toggle
			local mine = MyClass()
			if mine then db.hideClasses[mine] = true end
		end
		db.noMyClass = nil
	end
	return db.hideClasses
end

local function HiddenCount()
	local n = 0
	for _, on in pairs(HiddenClasses()) do if on then n = n + 1 end end
	return n
end

-- Every playable class on this client, alphabetical.
local classList
local function AllClasses()
	if classList then return classList end
	classList = {}
	local n = GetNumClasses and GetNumClasses() or 0
	if GetClassInfo then
		for i = 1, math.max(n, 12) do
			local ok, name, file = pcall(GetClassInfo, i)
			if ok and name and file then classList[#classList + 1] = { file = file, name = name } end
		end
	end
	if #classList == 0 then
		local names = LOCALIZED_CLASS_NAMES_MALE or {}
		for _, file in ipairs({ "WARRIOR", "PALADIN", "HUNTER", "ROGUE", "PRIEST", "SHAMAN", "MAGE", "WARLOCK", "DRUID" }) do
			classList[#classList + 1] = { file = file, name = names[file] or (file:sub(1, 1) .. file:sub(2):lower()) }
		end
	end
	table.sort(classList, function(a, b) return a.name < b.name end)
	return classList
end

local function HasHiddenClass(r, hidden)
	for _, m in ipairs(r.members) do
		local c = Readable(m.class, nil)
		if c and hidden[c] then return true end
	end
	return false
end

local OnClassFilterChanged -- set once ApplyFilter exists

-- shadcn Checkbox: 14px, rounded-sm; empty outline off, solid green + tick on.
local function CheckBox(parent, size)
	local box = CreateFrame("Frame", nil, parent)
	box:SetSize(size, size)
	box.bg = NineSlice(box, "round", { 0, 0, 0, 0 }, "ARTWORK", 0, 4)
	box.edges = NineSlice(box, "ring_sm", C.control, "ARTWORK", 1, 4)
	box.tick = Icon(box, "check", size - 2, { 0.02, 0.07, 0.04 })
	box.tick:SetPoint("CENTER")
	function box:SetChecked(on)
		if on then
			self.bg:SetColorTexture(C.accent[1], C.accent[2], C.accent[3], 1)
			SetOutline(self.edges, C.accent[1], C.accent[2], C.accent[3], 1)
		else
			self.bg:SetColorTexture(0, 0, 0, 0)
			SetOutline(self.edges, unpack(C.control))
		end
		self.tick:SetShown(on)
	end
	box:SetChecked(false)
	return box
end

-- Class badge: the class icon in a small rounded box outlined in class colour.
local BADGE = 20
local function ClassBadge(parent)
	local b = CreateFrame("Frame", nil, parent)
	b:SetSize(BADGE, BADGE)
	b.bg = NineSlice(b, "round", C.badge, "ARTWORK", 0, 4)
	b.edges = NineSlice(b, "ring_sm", C.border, "ARTWORK", 1, 4)
	b.icon = b:CreateTexture(nil, "OVERLAY")
	b.icon:SetSize(BADGE - 6, BADGE - 6)
	b.icon:SetPoint("CENTER")
	function b:SetClass(class)
		local r, g, bl = ClassColor(class)
		self.bg:SetColorTexture(r, g, bl, 0.18)
		SetOutline(self.edges, r, g, bl, 1)
		SetClassIcon(self.icon, class)
	end
	return b
end

-- Outline button with an icon on the left, sized to its label.
local function SmallButton(parent, iconFile)
	local b = FlatButton(parent, "", 60)
	b:SetHeight(FILTER_H)
	b.label:ClearAllPoints()
	b.label:SetFont(FONT, 12, "")
	if iconFile then
		b.icon = Icon(b, iconFile, 14, C.muted)
		b.icon:SetPoint("LEFT", 9, 0)
		b.label:SetPoint("LEFT", b.icon, "RIGHT", 6, 0)
	else
		b.label:SetPoint("LEFT", 10, 0)
	end
	return b
end

-- "+ Hide classes" faceted filter (shadcn data-table pattern)
local classesChip = SmallButton(F, "plus")
classesChip.label:SetText("Hide classes")
classesChip.sep = Fill(classesChip, C.border, "ARTWORK")
classesChip.sep:SetSize(1, 14)
classesChip.badges = {}

-- "No <my class>" toggle: pinned on the left, fixed width, so it never moves.
local myChip = SmallButton(F)
myChip:SetPoint("TOPLEFT", PAD, -FILTER_TOP)
myChip.box = CheckBox(myChip, 14)
myChip.box:SetPoint("LEFT", 8, 0)
myChip.label:ClearAllPoints()
myChip.label:SetPoint("LEFT", myChip.box, "RIGHT", 7, 0)

-- "Reset x" ghost button, only while a class filter is on
local resetBtn = CreateFrame("Button", nil, F)
resetBtn:SetHeight(FILTER_H)
resetBtn:SetPoint("RIGHT", classesChip, "LEFT", -4, 0)
resetBtn.bg = NineSlice(resetBtn, "round", { 0, 0, 0, 0 })
resetBtn.label = Label(resetBtn, 12, C.muted)
resetBtn.label:SetPoint("LEFT", 10, 0)
resetBtn.label:SetText("Reset")
resetBtn.icon = Icon(resetBtn, "x", 11, C.muted)
resetBtn.icon:SetPoint("LEFT", resetBtn.label, "RIGHT", 6, 0)
resetBtn:SetWidth(10 + resetBtn.label:GetStringWidth() + 6 + 11 + 10)
resetBtn:SetScript("OnEnter", function(self)
	self.bg:SetColorTexture(unpack(C.hover))
	self.label:SetTextColor(unpack(C.text)); self.icon:SetVertexColor(unpack(C.text))
end)
resetBtn:SetScript("OnLeave", function(self)
	self.bg:SetColorTexture(0, 0, 0, 0)
	self.label:SetTextColor(unpack(C.muted)); self.icon:SetVertexColor(unpack(C.muted))
end)
resetBtn:Hide()

-- Sort: outline button on the right of the filter bar.
-- Off (server order) -> newest first -> oldest first.
local SORT_LABEL = { new = "Newest first", old = "Oldest first" }
local ageSortBtn = SmallButton(F, "sort")
ageSortBtn:SetPoint("TOPRIGHT", -PAD, -FILTER_TOP)
-- Right-aligned group grows leftwards: [Reset x] [+ Hide classes | icons] [Sort]
classesChip:SetPoint("RIGHT", ageSortBtn, "LEFT", -8, 0)

-- Whisper message: fills the gap between the left toggle and the right group.
-- Clicking a listing opens a whisper with this text already typed (not sent).
-- Its right edge leaves room for Reset, so it doesn't resize when Reset shows.
local whisperBox = CreateFrame("EditBox", "HackrLFGWhisperBox", F)
whisperBox:SetHeight(FILTER_H)
whisperBox:SetPoint("LEFT", myChip, "RIGHT", 8, 0)
whisperBox:SetPoint("RIGHT", classesChip, "LEFT", -(resetBtn:GetWidth() + 12), 0)
whisperBox:SetAutoFocus(false)
whisperBox:SetMaxLetters(240)
whisperBox:SetFont(FONT, 12, "")
whisperBox:SetTextColor(unpack(C.text))
whisperBox.bg = NineSlice(whisperBox, "round", C.panel)
whisperBox.edges = NineSlice(whisperBox, "ring", C.border, "BORDER")
whisperBox.ring = NineSlice(whisperBox, "halo", { C.accent[1], C.accent[2], C.accent[3], 0.25 }, "BACKGROUND", -2, 9, 3)
whisperBox.ring:Hide()
whisperBox.prefix = Label(whisperBox, 12, C.faint)
whisperBox.prefix:SetPoint("LEFT", 10, 0)
whisperBox.prefix:SetText("Whisper:")
whisperBox:SetTextInsets(10 + whisperBox.prefix:GetStringWidth() + 6, 8, 0, 0)
whisperBox.hint = Label(whisperBox, 12, C.faint)
whisperBox.hint:SetPoint("LEFT", whisperBox.prefix, "RIGHT", 6, 0)
whisperBox.hint:SetPoint("RIGHT", -8, 0)
whisperBox.hint:SetText("e.g. 60 Rogue, LFG UBRS, have key")
whisperBox.hint:SetAlpha(0.6)

local function UpdateWhisperBox()
	whisperBox:SetText(db and db.whisper or "")
	whisperBox.hint:SetShown((db and db.whisper or "") == "")
end
whisperBox:SetScript("OnTextChanged", function(self, user)
	local text = self:GetText() or ""
	self.hint:SetShown(text == "")
	if user and db then db.whisper = text:match("^%s*(.-)%s*$") end
end)
whisperBox:SetScript("OnEscapePressed", whisperBox.ClearFocus)
whisperBox:SetScript("OnEnterPressed", whisperBox.ClearFocus)
whisperBox:SetScript("OnEditFocusGained", function(self)
	SetOutline(self.edges, C.accent[1], C.accent[2], C.accent[3], 0.9)
	self.ring:Show()
end)
whisperBox:SetScript("OnEditFocusLost", function(self)
	SetOutline(self.edges, unpack(C.border))
	self.ring:Hide()
end)
whisperBox:SetScript("OnEnter", function(self)
	GameTooltip:SetOwner(self, "ANCHOR_TOP")
	GameTooltip:AddLine("Whisper message", 1, 1, 1)
	GameTooltip:AddLine("Clicking a listing opens a whisper with this already typed. Press Enter in chat to send it.", C.muted[1], C.muted[2], C.muted[3], true)
	GameTooltip:Show()
end)
whisperBox:SetScript("OnLeave", function() GameTooltip:Hide() end)

local function UpdateSortLabel()
	local mode = db and db.sort
	local on = SORT_LABEL[mode] ~= nil
	ageSortBtn.label:SetText(SORT_LABEL[mode] or "Sort by age")
	ageSortBtn.label:SetTextColor(unpack(on and C.text or C.muted))
	ageSortBtn.icon:SetVertexColor(unpack(on and C.accent or C.muted))
	ageSortBtn:SetWidth(9 + 14 + 6 + ageSortBtn.label:GetStringWidth() + 12)
end
ageSortBtn:SetScript("OnEnter", function(self)
	self.bg:SetColorTexture(unpack(C.hover))
	GameTooltip:SetOwner(self, "ANCHOR_TOP")
	GameTooltip:AddLine("Sort by age", 1, 1, 1)
	GameTooltip:AddLine("Click: newest first  >  oldest first  >  off", C.muted[1], C.muted[2], C.muted[3])
	GameTooltip:Show()
end)
ageSortBtn:SetScript("OnLeave", function(self) self.bg:SetColorTexture(unpack(C.panel)); GameTooltip:Hide() end)

-- Class popover (shadcn Command list inside a Popover) ------------------------
local CM_W, CM_ROW_H, CM_PAD = 230, 28, 4
local classMenu = CreateFrame("Frame", nil, F)
classMenu:SetFrameStrata("DIALOG")
classMenu:SetWidth(CM_W)
classMenu:SetPoint("TOPRIGHT", classesChip, "BOTTOMRIGHT", 0, -6)
classMenu:EnableMouse(true)
classMenu:Hide()
Surface(classMenu)

local cmTitle = Label(classMenu, 11, C.muted)
cmTitle:SetPoint("TOPLEFT", 12, -11)
cmTitle:SetText("Hide groups that have a…")
local cmHeadLine = Fill(classMenu, C.border, "ARTWORK")
cmHeadLine:SetHeight(1)
cmHeadLine:SetPoint("TOPLEFT", 1, -32)
cmHeadLine:SetPoint("TOPRIGHT", -1, -32)
local CM_TOP = 32 + CM_PAD

classMenu.rows = {}
local cmSep = Fill(classMenu, C.border, "ARTWORK")
cmSep:SetHeight(1)
local cmClear = CreateFrame("Button", nil, classMenu)
cmClear:SetHeight(CM_ROW_H)
cmClear.hl = NineSlice(cmClear, "round", { 0, 0, 0, 0 })
cmClear.label = Label(cmClear, 12, C.text, "CENTER")
cmClear.label:SetPoint("CENTER")
cmClear.label:SetText("Clear filters")
cmClear:SetScript("OnEnter", function(self) self.hl:SetColorTexture(unpack(C.hover)) end)
cmClear:SetScript("OnLeave", function(self) self.hl:SetColorTexture(0, 0, 0, 0) end)

local function PaintClassRow(row)
	local on = HiddenClasses()[row.class] == true
	row.box:SetChecked(on)
	local r, g, b = ClassColor(row.class)
	row.label:SetTextColor(r, g, b)
end

local function ClassCounts()
	local counts = {}
	for _, r in ipairs(results) do
		local seen = {}
		for _, m in ipairs(r.members) do
			local c = Readable(m.class, nil)
			if c and not seen[c] then
				seen[c] = true
				counts[c] = (counts[c] or 0) + 1
			end
		end
	end
	return counts
end

local function BuildClassMenu()
	local classes = AllClasses()
	local counts = ClassCounts()
	for i, cl in ipairs(classes) do
		local row = classMenu.rows[i]
		if not row then
			row = CreateFrame("Button", nil, classMenu)
			row:SetHeight(CM_ROW_H)
			row:SetPoint("TOPLEFT", CM_PAD, -(CM_TOP + (i - 1) * CM_ROW_H))
			row:SetPoint("TOPRIGHT", -CM_PAD, -(CM_TOP + (i - 1) * CM_ROW_H))
			row.hl = NineSlice(row, "round", { 0, 0, 0, 0 })
			row.box = CheckBox(row, 14)
			row.box:SetPoint("LEFT", 8, 0)
			row.icon = row:CreateTexture(nil, "ARTWORK")
			row.icon:SetSize(16, 16)
			row.icon:SetPoint("LEFT", row.box, "RIGHT", 9, 0)
			row.label = Label(row, 13, C.text)
			row.label:SetPoint("LEFT", row.icon, "RIGHT", 7, 0)
			row.count = Label(row, 11, C.faint, "RIGHT")
			row.count:SetPoint("RIGHT", -9, 0)
			row:SetScript("OnEnter", function(self) self.hl:SetColorTexture(unpack(C.hover)) end)
			row:SetScript("OnLeave", function(self) self.hl:SetColorTexture(0, 0, 0, 0) end)
			row:SetScript("OnClick", function(self)
				local hidden = HiddenClasses()
				hidden[self.class] = (not hidden[self.class]) or nil
				OnClassFilterChanged()
			end)
			classMenu.rows[i] = row
		end
		row.class = cl.file
		row.label:SetText(cl.name)
		row.count:SetText(counts[cl.file] or "")
		SetClassIcon(row.icon, cl.file)
		PaintClassRow(row)
		row:Show()
	end
	for i = #classes + 1, #classMenu.rows do classMenu.rows[i]:Hide() end

	local y = CM_TOP + #classes * CM_ROW_H + CM_PAD
	if HiddenCount() > 0 then
		cmSep:ClearAllPoints()
		cmSep:SetPoint("TOPLEFT", 1, -y)
		cmSep:SetPoint("TOPRIGHT", -1, -y)
		cmClear:ClearAllPoints()
		cmClear:SetPoint("TOPLEFT", CM_PAD, -(y + CM_PAD))
		cmClear:SetPoint("TOPRIGHT", -CM_PAD, -(y + CM_PAD))
		cmSep:Show(); cmClear:Show()
		y = y + CM_PAD + CM_ROW_H + CM_PAD
	else
		cmSep:Hide(); cmClear:Hide()
	end
	classMenu:SetHeight(y)
end

local function UpdateClassChips()
	local mine, localized = MyClass()
	local hidden = HiddenClasses()
	local n = HiddenCount()

	-- Faceted button: "+ Hide classes | [icon] [icon] ..." (class-colour outlines)
	local chip = classesChip
	local w = 9 + 14 + 6 + chip.label:GetStringWidth() + 10
	for _, b in ipairs(chip.badges) do b:Hide() end
	local files = {}
	for _, cl in ipairs(AllClasses()) do
		if hidden[cl.file] then files[#files + 1] = cl.file end
	end
	if #files > 0 then
		chip.sep:ClearAllPoints()
		chip.sep:SetPoint("LEFT", chip.label, "RIGHT", 9, 0)
		chip.sep:Show()
		local prev = chip.sep
		for i, file in ipairs(files) do
			local b = chip.badges[i]
			if not b then
				b = ClassBadge(chip)
				chip.badges[i] = b
			end
			b:SetClass(file)
			b:ClearAllPoints()
			b:SetPoint("LEFT", prev, "RIGHT", i == 1 and 8 or 3, 0)
			b:Show()
			w = w + (i == 1 and 8 or 3) + BADGE
			prev = b
		end
		w = w + 6 -- sep gap (10) + this leaves ~6px after the last icon
	else
		chip.sep:Hide()
	end
	chip:SetWidth(w)
	if n > 0 then SetOutline(chip.edges, C.accent[1], C.accent[2], C.accent[3], 0.45) else SetOutline(chip.edges, unpack(C.border)) end

	-- Toggle: pressed = green tint + checked box
	local mineOn = mine ~= nil and hidden[mine] == true
	myChip.label:SetText("No " .. (localized or "my class"))
	myChip.box:SetChecked(mineOn)
	myChip.on = mineOn
	if mineOn then
		myChip.bg:SetColorTexture(C.accent[1], C.accent[2], C.accent[3], 0.10)
		SetOutline(myChip.edges, C.accent[1], C.accent[2], C.accent[3], 0.45)
		myChip.label:SetTextColor(C.accent[1], C.accent[2], C.accent[3])
	else
		myChip.bg:SetColorTexture(unpack(C.panel))
		SetOutline(myChip.edges, unpack(C.border))
		myChip.label:SetTextColor(unpack(C.text))
	end
	myChip:SetWidth(8 + 14 + 7 + myChip.label:GetStringWidth() + 11)

	resetBtn:SetShown(n > 0)

	if classMenu:IsShown() then BuildClassMenu() end
end

myChip:SetScript("OnClick", function()
	local mine = MyClass()
	if not mine then return end
	local hidden = HiddenClasses()
	hidden[mine] = (not hidden[mine]) or nil
	OnClassFilterChanged()
end)
myChip:SetScript("OnEnter", function(self)
	if not self.on then self.bg:SetColorTexture(unpack(C.hover)) end
	local _, localized = MyClass()
	GameTooltip:SetOwner(self, "ANCHOR_TOP")
	GameTooltip:AddLine("Hide groups that already have a " .. (localized or "player of your class"), 1, 1, 1)
	GameTooltip:Show()
end)
myChip:SetScript("OnLeave", function(self)
	if not self.on then self.bg:SetColorTexture(unpack(C.panel)) end
	GameTooltip:Hide()
end)

classesChip:SetScript("OnClick", function()
	if classMenu:IsShown() then
		classMenu:Hide()
	else
		BuildClassMenu()
		classMenu:Show()
	end
end)

local function ClearClassFilters()
	wipe(HiddenClasses())
	OnClassFilterChanged()
end
cmClear:SetScript("OnClick", ClearClassFilters)
resetBtn:SetScript("OnClick", ClearClassFilters)

classMenu:SetScript("OnShow", function(self) self:RegisterEvent("GLOBAL_MOUSE_DOWN") end)
classMenu:SetScript("OnHide", function(self) self:UnregisterEvent("GLOBAL_MOUSE_DOWN") end)
classMenu:SetScript("OnEvent", function(self)
	if not self:IsMouseOver() and not classesChip:IsMouseOver() then self:Hide() end
end)

-- Column headings (shadcn table head: small, muted, sentence case) -----------
local colTop = COL_TOP
local function ColHead(text, x, justify, anchor)
	local fs = Label(F, 11, C.muted, justify)
	fs:SetText(text)
	fs:SetPoint(anchor or "TOPLEFT", x, -(colTop + 6))
	return fs
end
ColHead("Party", PAD + 8)
local groupHead = ColHead("Group", PAD + SLOTS_W + 20)
ColHead("Age", -(PAD + 10), "RIGHT", "TOPRIGHT")
local colLine = Fill(F, C.border, "ARTWORK")
colLine:SetHeight(1)
colLine:SetPoint("TOPLEFT", PAD, -(colTop + COLHEAD_H - 1))
colLine:SetPoint("TOPRIGHT", -PAD, -(colTop + COLHEAD_H - 1))

-- List --------------------------------------------------------------------
local list = CreateFrame("Frame", nil, F)
list:SetPoint("TOPLEFT", PAD, -(colTop + COLHEAD_H))
list:SetPoint("TOPRIGHT", -PAD, -(colTop + COLHEAD_H))
list:SetHeight(LIST_H)
list:EnableMouseWheel(true)

local track = Fill(list, { 1, 1, 1, 0.04 }, "ARTWORK")
track:SetWidth(2)
track:SetPoint("TOPRIGHT", 6, 0)
track:SetPoint("BOTTOMRIGHT", 6, 0)
local thumb = Fill(list, { 1, 1, 1, 0.28 }, "OVERLAY")
thumb:SetWidth(2)

local emptyText = Label(list, 13, C.muted, "CENTER")
emptyText:SetPoint("CENTER", 0, 20)
emptyText:SetWordWrap(true)
emptyText:SetWidth(WIDTH - 80)

local function CreateSlot(parent)
	local s = CreateFrame("Frame", nil, parent)
	s:SetSize(SLOT_W, SLOT_H)
	-- Up to three side-by-side colour bands for a multi-role player.
	s.segs = {}
	for i = 1, 3 do
		s.segs[i] = s:CreateTexture(nil, "BACKGROUND", nil, 1)
		s.segs[i]:Hide()
	end
	s.bg = s:CreateTexture(nil, "BACKGROUND")
	s.bg:SetAllPoints()
	s.edges = Outline(s, C.line)
	s.icon = s:CreateTexture(nil, "ARTWORK")
	s.icon:SetSize(16, 16)
	s.icon:SetPoint("LEFT", 4, 0)
	s.level = Label(s, 13, { 1, 1, 1 }, "RIGHT")
	s.level:SetPoint("RIGHT", -5, 0)
	s.level:SetShadowOffset(1, -1)
	s.level:SetShadowColor(0, 0, 0, 0.55)
	s.empty = Label(s, 11, C.faint, "CENTER")
	s.empty:SetPoint("CENTER")
	return s
end

local function PaintSlot(s, slot)
	local m = slot.member
	if m then
		local c = ROLE_COLOR[m.role] or ROLE_COLOR.NONE
		s.bg:SetColorTexture(c[1], c[2], c[3], 0.92)
		local offered = m.offered
		for i, seg in ipairs(s.segs) do
			local role = offered and offered[i]
			if role then
				local rc = ROLE_COLOR[role]
				local w = s:GetWidth() / #offered
				seg:ClearAllPoints()
				seg:SetPoint("TOPLEFT", (i - 1) * w, 0)
				seg:SetPoint("BOTTOMLEFT", (i - 1) * w, 0)
				seg:SetWidth(w)
				seg:SetColorTexture(rc[1], rc[2], rc[3], 0.92)
				seg:Show()
			else
				seg:Hide()
			end
		end
		SetOutline(s.edges, 1, 1, 1, 0.12)
		SetClassIcon(s.icon, m.class)
		local lvl = Readable(m.level, nil)
		if lvl == nil and m.level ~= nil then
			s.level:SetText(m.level) -- secret: let the client draw it
		elseif type(lvl) == "number" and lvl > 0 then
			s.level:SetText(lvl)
		else
			s.level:SetText("?")
		end
		s.level:Show()
		s.empty:Hide()
	else
		local c = ROLE_COLOR[slot.role]
		s.bg:SetColorTexture(c[1], c[2], c[3], 0.10)
		for _, seg in ipairs(s.segs) do seg:Hide() end
		SetOutline(s.edges, c[1], c[2], c[3], 0.45)
		s.icon:Hide()
		s.level:Hide()
		s.empty:SetText(ROLE_LETTER[slot.role])
		s.empty:SetTextColor(c[1], c[2], c[3], 0.85)
		s.empty:Show()
	end
end

local rows = {}

local function ShowTooltip(row)
	local r = row.result
	if not r then return end
	GameTooltip:SetOwner(row, "ANCHOR_RIGHT", 6, 0)
	local heading = ReadableString(r.title) or r.acts[1] or "Group"
	GameTooltip:AddLine(heading, 1, 1, 1)
	if #r.acts > 0 then
		GameTooltip:AddLine(table.concat(r.acts, ", "), C.muted[1], C.muted[2], C.muted[3], true)
	end
	if r.notes ~= nil and (not canaccess(r.notes) or r.notes ~= "") then
		GameTooltip:AddLine(" ")
		GameTooltip:AddLine(r.notes, 0.92, 0.92, 0.92, true)
	end
	if #r.members > 0 then
		GameTooltip:AddLine(" ")
		for _, m in ipairs(r.members) do
			local cr, cg, cb = ClassColor(m.class)
			local rc = ROLE_COLOR[m.role] or ROLE_COLOR.NONE
			local roleName = m.role == "TANK" and "Tank" or m.role == "HEALER" and "Healer"
				or m.role == "DAMAGER" and "DPS" or "—"
			local lvl = Readable(m.level, nil)
			local right = roleName .. (type(lvl) == "number" and ("  ·  " .. lvl) or "")
			GameTooltip:AddDoubleLine(m.name or "?", right, cr, cg, cb, rc[1], rc[2], rc[3])
		end
	end
	if r.isSolo and r.members[1] and type(r.members[1].roles) == "table" then
		local roles = r.members[1].roles
		local can = {}
		if roles.tank then can[#can + 1] = "Tank" end
		if roles.healer then can[#can + 1] = "Healer" end
		if roles.dps then can[#can + 1] = "DPS" end
		if #can > 0 then
			GameTooltip:AddLine("Signed up as: " .. table.concat(can, " or "), C.muted[1], C.muted[2], C.muted[3])
		end
	end
	GameTooltip:AddLine(" ")
	GameTooltip:AddLine(r.isSolo and "Click: whisper  ·  Shift-click: invite" or "Click: whisper leader",
		C.faint[1], C.faint[2], C.faint[3])
	GameTooltip:Show()
end

-- Whichever chat input is open (or was last open), across client versions.
local function ChatBox()
	local fns = {
		ChatFrameUtil and ChatFrameUtil.GetActiveWindow,
		ChatEdit_GetActiveWindow,
		ChatFrameUtil and ChatFrameUtil.GetLastActiveWindow,
		ChatEdit_GetLastActiveWindow,
	}
	for _, fn in ipairs(fns) do
		local ok, box = pcall(fn)
		if ok and box and box.IsShown and box:IsShown() then return box end
	end
	local box = (DEFAULT_CHAT_FRAME and DEFAULT_CHAT_FRAME.editBox) or _G.ChatFrame1EditBox
	if box and box:IsShown() then return box end
end

local function OpenTell(name)
	if ChatFrameUtil and ChatFrameUtil.SendTell then
		ChatFrameUtil.SendTell(name)
	elseif ChatFrame_SendTell then
		ChatFrame_SendTell(name)
	end
end

-- Opens a whisper to `name` with the saved message already typed after it.
-- Nothing is sent: the player still presses Enter.
-- The tell box switches into whisper mode a moment after it opens (which
-- clears the text), so the message is added on the next frame, and only if
-- the box doesn't have it already.
local function Whisper(name)
	OpenTell(name)
	local msg = db and db.whisper
	if type(msg) ~= "string" or msg == "" then return end
	local function Fill()
		local box = ChatBox()
		if not box then return false end
		local cur = box:GetText() or ""
		if cur:find(msg, 1, true) then return true end
		box:SetText(cur .. msg)
		box:SetCursorPosition(#box:GetText())
		return true
	end
	C_Timer.After(0, function()
		if not Fill() then C_Timer.After(0.05, Fill) end
	end)
end

local function Invite(name)
	if C_PartyInfo and C_PartyInfo.InviteUnit then
		C_PartyInfo.InviteUnit(name)
	elseif InviteUnit then
		InviteUnit(name)
	end
end

local function RowClick(row)
	local r = row.result
	if not r then return end
	local name = ReadableString(r.leader) or (r.members[1] and ReadableString(r.members[1].name))
	if not name then
		print("|cff33ff99HackrLFG|r: player name is hidden while you're in an instance.")
		return
	end
	if IsShiftKeyDown() then Invite(name) else Whisper(name) end
end

-- Rows are placed by Render (big groups are taller), so they start unanchored.
local SLOT_TOP = (ROW_H - SLOT_H) / 2
local BIG_ROW_H = ROW_H + SLOT_H + SLOT_GAP
-- Live row metrics; ApplyLayout changes them for the size settings.
local L = { rowH = ROW_H, bigRowH = BIG_ROW_H }
local MAX_SLOTS = #SLOT_ORDER * 2
local ROW_FILL = { 1, 1, 1, 0.015 }

for i = 1, NUM_ROWS do
	local row = CreateFrame("Button", nil, list)
	row:SetHeight(ROW_H)
	row:RegisterForClicks("LeftButtonUp")
	-- shadcn table row: barely-there fill, highlight on hover.
	row.bg = NineSlice(row, "round", ROW_FILL)
	row.self = Fill(row, C.accent, "ARTWORK")
	row.self:SetWidth(2)
	row.self:SetPoint("TOPLEFT", 0, -6)
	row.self:SetPoint("BOTTOMLEFT", 0, 6)

	-- Slots 1-5 are the first party, 6-10 a second party under it.
	row.slots = {}
	for s = 1, MAX_SLOTS do
		local col = (s - 1) % #SLOT_ORDER
		local line = math.floor((s - 1) / #SLOT_ORDER)
		local slot = CreateSlot(row)
		slot:SetPoint("TOPLEFT", 6 + col * (SLOT_W + SLOT_GAP), -(SLOT_TOP + line * (SLOT_H + SLOT_GAP)))
		row.slots[s] = slot
	end

	local textX = 6 + SLOTS_W + 14
	row.age = Label(row, 11, C.faint, "RIGHT")
	row.age:SetPoint("RIGHT", -10, 0)
	row.age:SetWidth(34)

	row.title = Label(row, 13, C.text)
	row.title:SetPoint("TOPLEFT", textX, -4)
	row.title:SetPoint("RIGHT", row.age, "LEFT", -8, 0)
	row.title:SetHeight(15)

	row.notes = Label(row, 11, C.muted)
	row.notes:SetPoint("TOPLEFT", row.title, "BOTTOMLEFT", 0, -1)
	row.notes:SetPoint("RIGHT", row.age, "LEFT", -8, 0)
	row.notes:SetHeight(13)

	-- Big groups only: "6/10  ·  1 Tank  ·  2 Healer  ·  3 DPS" under the notes.
	row.extra = Label(row, 11, C.faint)
	row.extra:SetPoint("TOPLEFT", row.notes, "BOTTOMLEFT", 0, -6)
	row.extra:SetPoint("RIGHT", row.age, "LEFT", -8, 0)
	row.extra:SetHeight(13)

	row:SetScript("OnEnter", function(self) self.bg:SetColorTexture(unpack(C.hover)); ShowTooltip(self) end)
	row:SetScript("OnLeave", function(self) self.bg:SetColorTexture(unpack(ROW_FILL)); GameTooltip:Hide() end)
	row:SetScript("OnClick", RowClick)
	rows[i] = row
end

-- Footer ------------------------------------------------------------------
local footLine = Fill(F, C.line, "ARTWORK")
footLine:SetHeight(1)
footLine:SetPoint("BOTTOMLEFT", 0, FOOTER_H)
footLine:SetPoint("BOTTOMRIGHT", 0, FOOTER_H)

local legend = {}
local lx = PAD
for _, key in ipairs({ "TANK", "HEALER", "DAMAGER" }) do
	local c = ROLE_COLOR[key]
	local sw = Fill(F, c, "ARTWORK")
	sw:SetSize(8, 8)
	sw:SetPoint("BOTTOMLEFT", lx, 9)
	local t = Label(F, 11, C.muted)
	t:SetPoint("LEFT", sw, "RIGHT", 5, 0)
	t:SetText(key == "DAMAGER" and "DPS" or key == "TANK" and "Tank" or "Healer")
	lx = lx + 16 + t:GetStringWidth() + 14
	legend[#legend + 1] = t
end
local hint = Label(F, 11, C.faint, "RIGHT")
hint:SetPoint("BOTTOMRIGHT", -PAD, 8)
hint:SetText("Click: whisper  ·  Shift-click: invite solo  ·  -word excludes")

---------------------------------------------------------------------------
-- Rendering
---------------------------------------------------------------------------

local function ParseTerms(text)
	local include, exclude = {}, {}
	for word in (text or ""):lower():gmatch("%S+") do
		if word:sub(1, 1) == "-" and #word > 1 then
			exclude[#exclude + 1] = word:sub(2)
		else
			include[#include + 1] = word
		end
	end
	return include, exclude
end

local function Matches(r, include, exclude)
	for _, w in ipairs(include) do
		if not r.hay:find(w, 1, true) then return false end
	end
	for _, w in ipairs(exclude) do
		if r.hay:find(w, 1, true) then return false end
	end
	return true
end

local function RowHeight(r)
	return r.big and L.bigRowH or L.rowH
end

-- The largest offset that still fills the list down to the last listing.
local function MaxOffset()
	local h = 0
	for i = #visible, 1, -1 do
		h = h + RowHeight(visible[i]) + (h > 0 and ROW_GAP or 0)
		if h > LIST_H then return i end
	end
	return 0
end

local function TallyText(r)
	local t = r.tally
	local size = r.maxPlayers > 0 and r.maxPlayers or MAX_SLOTS
	local parts = { "|cffc8cdd8" .. (r.num or #r.members) .. "/" .. size .. "|r" }
	local function add(n, word, c)
		if n > 0 then
			parts[#parts + 1] = ("|cff%02x%02x%02x%d %s|r"):format(
				math.floor(math.min(c[1] + 0.15, 1) * 255), math.floor(math.min(c[2] + 0.15, 1) * 255),
				math.floor(math.min(c[3] + 0.15, 1) * 255), n, word)
		end
	end
	add(t.TANK, t.TANK == 1 and "Tank" or "Tanks", ROLE_COLOR.TANK)
	add(t.HEALER, t.HEALER == 1 and "Healer" or "Healers", ROLE_COLOR.HEALER)
	add(t.DAMAGER, "DPS", ROLE_COLOR.DAMAGER)
	if t.NONE > 0 then parts[#parts + 1] = t.NONE .. " unknown" end
	if r.overflow > 0 then parts[#parts + 1] = "+" .. r.overflow .. " not shown" end
	return table.concat(parts, "  ·  ")
end

local function Render()
	local maxOffset = MaxOffset()
	offset = math.min(math.max(offset, 0), maxOffset)

	local y, idx, shown = 0, offset + 1, 0
	for _, row in ipairs(rows) do
		local r = visible[idx]
		if r and y + RowHeight(r) > LIST_H then r = nil end -- no room left
		row.result = r
		if r then
			local h = RowHeight(r)
			row:ClearAllPoints()
			row:SetPoint("TOPLEFT", 0, -y)
			row:SetPoint("TOPRIGHT", 0, -y)
			row:SetHeight(h)
			y, idx, shown = y + h + ROW_GAP, idx + 1, shown + 1

			for s, slotFrame in ipairs(row.slots) do
				if r.slots[s] then
					PaintSlot(slotFrame, r.slots[s])
					slotFrame:Show()
				else
					slotFrame:Hide()
				end
			end
			if r.big then
				row.extra:SetText(TallyText(r))
				row.extra:Show()
			else
				row.extra:Hide()
			end

			local titleText = ReadableString(r.title)
			local actText = #r.acts > 0 and table.concat(r.acts, ", ") or nil
			if r.isSolo then
				local m = r.members[1]
				local name = m and ReadableString(m.name)
				local area = m and ReadableString(m.area)
				titleText = (actText and (actText .. "  ·  ") or "") .. (name or "Solo player")
					.. (area and ("  |cff6b7280" .. area .. "|r") or "")
			elseif titleText and actText then
				titleText = titleText .. "  |cff8b93a5" .. actText .. "|r"
			end
			if titleText then
				row.title:SetText(titleText)
			elseif r.title ~= nil and not canaccess(r.title) then
				row.title:SetText(r.title) -- secret: let the client draw it
			else
				row.title:SetText(actText or "Group")
			end

			if r.notes ~= nil and not canaccess(r.notes) then
				row.notes:SetText(r.notes)
			else
				local n = ReadableString(r.notes)
				row.notes:SetText(n and n:gsub("[\r\n]+", "  ") or "|cff4b5160No notes|r")
			end

			row.age:SetText(FormatAge(r.age))
			row.self:SetShown(r.hasSelf)
			row:Show()
		else
			row:Hide()
		end
	end

	-- scrollbar
	if maxOffset > 0 then
		local h = math.max(LIST_H * shown / #visible, 20)
		thumb:SetHeight(h)
		thumb:ClearAllPoints()
		thumb:SetPoint("TOPRIGHT", list, "TOPRIGHT", 6, -(LIST_H - h) * (offset / maxOffset))
		thumb:Show(); track:Show()
	else
		thumb:Hide(); track:Hide()
	end

	local query = search:GetText()
	local classOn = HiddenCount() > 0
	if #results == 0 then
		emptyText:SetText("No listings yet.\nPick a dungeon on the left, or just press |cffffffffSearch|r for all of them.")
		emptyText:Show()
	elseif #visible == 0 and query == "" and classOn then
		emptyText:SetText("Every listing has a class you're hiding.\n|cff8b93a5Change it with the class filters above.|r")
		emptyText:Show()
	elseif #visible == 0 then
		local hidden = 0
		for _, r in ipairs(results) do if r.notesHidden then hidden = hidden + 1 end end
		if hidden > 0 then
			emptyText:SetText("Nothing matches \"" .. query .. "\".\n|cff8b93a5The game hides the notes text of "
				.. hidden .. " listings from addons, so notes can't be searched.|r")
		else
			emptyText:SetText("Nothing matches \"" .. query .. "\".")
		end
		emptyText:Show()
	else
		emptyText:Hide()
	end

	if query ~= "" or classOn then
		countText:SetText(#visible .. " of " .. #results .. " listings")
	else
		countText:SetText(#results .. " listings")
	end
end

local function ApplyFilter()
	local text = search:GetText() or ""
	placeholder:SetShown(text == "")
	clearBtn:SetShown(text ~= "")
	local include, exclude = ParseTerms(text)
	local hidden = HiddenClasses()
	local skipClass = next(hidden) ~= nil
	wipe(visible)
	for _, r in ipairs(results) do
		if ((#include == 0 and #exclude == 0) or Matches(r, include, exclude))
			and not (skipClass and HasHiddenClass(r, hidden)) then
			visible[#visible + 1] = r
		end
	end
	local mode = db and db.sort
	if mode == "new" or mode == "old" then
		table.sort(visible, function(a, b)
			local aa, ba = Readable(a.age, nil), Readable(b.age, nil)
			if type(aa) ~= "number" or type(ba) ~= "number" then
				if type(aa) == "number" then return true end   -- unknown ages last
				if type(ba) == "number" then return false end
				return a.index < b.index
			end
			if aa == ba then return a.index < b.index end
			if mode == "new" then return aa < ba end
			return aa > ba
		end)
	end
	Render()
end

local function Rebuild()
	wipe(results)
	for _, id in ipairs(GetResultIDs()) do
		local r = ReadResult(id)
		if r then
			results[#results + 1] = r
			r.index = #results
		end
	end
	ApplyFilter()
end

local pending = false
local function QueueRebuild()
	if pending or not F:IsShown() then return end
	pending = true
	C_Timer.After(0.15, function()
		pending = false
		if F:IsShown() then Rebuild() end
	end)
end

search:SetScript("OnTextChanged", function() offset = 0; ApplyFilter() end)
ageSortBtn:SetScript("OnClick", function()
	db.sort = (db.sort == nil and "new") or (db.sort == "new" and "old") or nil
	offset = 0
	UpdateSortLabel()
	ApplyFilter()
end)
function OnClassFilterChanged()
	offset = 0
	UpdateClassChips()
	ApplyFilter()
end
list:SetScript("OnMouseWheel", function(_, delta)
	offset = offset - delta * 3
	Render()
end)

---------------------------------------------------------------------------
-- Dungeon picker + our own search
--
-- Blizzard's finder only searches activities whose suggested level range
-- holds your level. HackrLFG searches the whole category (or the one
-- dungeon you picked) itself, so every listing comes back.
---------------------------------------------------------------------------

local activityCache = {}
local function CategoryActivities(categoryID)
	if activityCache[categoryID] then return activityCache[categoryID] end
	local list = {}
	local ok, ids = pcall(C_LFGList.GetAvailableActivities, categoryID)
	if ok and type(ids) == "table" then
		for _, id in ipairs(ids) do
			local info = C_LFGList.GetActivityInfoTable and C_LFGList.GetActivityInfoTable(id)
			list[#list + 1] = {
				id   = id,
				name = ActivityName(id) or ("Activity " .. id),
				min  = info and Readable(info.minLevelSuggestion, 0) or 0,
				max  = info and Readable(info.maxLevelSuggestion, 0) or 0,
			}
		end
	end
	table.sort(list, function(a, b)
		if a.min ~= b.min then return a.min < b.min end
		return a.name < b.name
	end)
	if #list > 0 then activityCache[categoryID] = list end
	return list
end

local function Categories()
	local out = {}
	local ok, ids = pcall(C_LFGList.GetAvailableCategories)
	if not ok or type(ids) ~= "table" then return out end
	for _, id in ipairs(ids) do
		local okInfo, info = pcall(C_LFGList.GetLfgCategoryInfo, id)
		local name = okInfo and type(info) == "table" and ReadableString(info.name)
		if name and #CategoryActivities(id) > 0 then
			out[#out + 1] = { id = id, name = name }
		end
	end
	return out
end

local function CurrentCategory()
	local cats = Categories()
	for _, c in ipairs(cats) do
		if c.id == db.category then return c end
	end
	for _, c in ipairs(cats) do
		if c.name:lower():find("dungeon", 1, true) then return c end
	end
	return cats[1]
end

local function Suits(a)
	local lvl = UnitLevel("player") or 0
	return (a.min == 0 or a.min <= lvl) and (a.max == 0 or a.max >= lvl)
end

local function RangeText(a)
	if a.min > 0 and a.max > 0 and a.max ~= a.min then return a.min .. "–" .. a.max end
	if a.min > 0 and a.max == 0 then return a.min .. "+" end
	if a.min > 0 then return tostring(a.min) end
	return ""
end

local function SelectionLabel()
	local cat = CurrentCategory()
	if not cat then return "Group Finder not ready" end
	if db.activity == "LEVEL" then return cat.name .. "  ·  My level" end
	if type(db.activity) == "number" then
		for _, a in ipairs(CategoryActivities(cat.id)) do
			if a.id == db.activity then return a.name end
		end
	end
	return "All " .. cat.name
end

local function UpdateDropLabel()
	dropBtn.label:SetText(SelectionLabel())
end

local function RunSearch()
	local cat = CurrentCategory()
	if not cat then
		print("|cff33ff99HackrLFG|r: the Group Finder isn't available yet; open it once with |cffffffffI|r.")
		return
	end
	local ids = {}
	for _, a in ipairs(CategoryActivities(cat.id)) do
		if db.activity == a.id or (db.activity == "LEVEL" and Suits(a)) then
			ids[#ids + 1] = a.id
		end
	end
	if #ids == 0 then -- "All", or nothing matched
		for _, a in ipairs(CategoryActivities(cat.id)) do ids[#ids + 1] = a.id end
	end
	local ok, err = pcall(C_LFGList.Search, cat.id, 0, 0, nil, false, nil, ids)
	if ok then
		offset = 0
		countText:SetText("Searching…")
	else
		print("|cff33ff99HackrLFG|r: search failed: " .. tostring(err))
	end
end

goBtn:SetScript("OnClick", RunSearch)

-- The popup -----------------------------------------------------------------
local MENU_W, MENU_ROWS, MENU_ROW_H, TABS_H = 300, 14, 26, 40

local menu = CreateFrame("Frame", nil, F)
menu:SetFrameStrata("DIALOG")
menu:SetWidth(MENU_W)
menu:SetPoint("TOPLEFT", dropBtn, "BOTTOMLEFT", 0, -6)
menu:EnableMouse(true)
menu:EnableMouseWheel(true)
menu:Hide()
Surface(menu)
-- shadcn TabsList: a muted pill holding the category tabs.
local tabList = CreateFrame("Frame", nil, menu)
tabList:SetPoint("TOPLEFT", 6, -6)
tabList:SetPoint("TOPRIGHT", -6, -6)
tabList:SetHeight(TABS_H - 10)
NineSlice(tabList, "round", { 1, 1, 1, 0.05 }, "ARTWORK")

menu.offset = 0
menu.tabs, menu.items, menu.entries = {}, {}, {}

local RefreshMenu

local function PickEntry(entry)
	db.activity = entry.key
	menu:Hide()
	UpdateDropLabel()
	RunSearch()
end

for i = 1, MENU_ROWS do
	local b = CreateFrame("Button", nil, menu)
	b:SetHeight(MENU_ROW_H)
	b:SetPoint("TOPLEFT", 4, -(TABS_H + 4 + (i - 1) * MENU_ROW_H))
	b:SetPoint("TOPRIGHT", -4, -(TABS_H + 4 + (i - 1) * MENU_ROW_H))
	b.hl = NineSlice(b, "round", { 0, 0, 0, 0 })
	b.mark = Icon(b, "check", 13, C.accent)
	b.mark:SetPoint("RIGHT", -8, 0)
	b.label = Label(b, 13, C.text)
	b.label:SetPoint("LEFT", 10, 0)
	b.label:SetPoint("RIGHT", -84, 0)
	b.range = Label(b, 11, C.faint, "RIGHT")
	b.range:SetPoint("RIGHT", -28, 0)
	b:SetScript("OnEnter", function(self) self.hl:SetColorTexture(unpack(C.hover)) end)
	b:SetScript("OnLeave", function(self) self.hl:SetColorTexture(0, 0, 0, 0) end)
	b:SetScript("OnClick", function(self) if self.entry then PickEntry(self.entry) end end)
	menu.items[i] = b
end

local function MakeTab(i)
	local t = CreateFrame("Button", nil, tabList)
	t:SetHeight(TABS_H - 16)
	t.bar = NineSlice(t, "round", C.badge, "ARTWORK", 1) -- active tab surface
	t.label = Label(t, 12, C.muted, "CENTER")
	t.label:SetPoint("CENTER", 0, 0)
	t:SetScript("OnClick", function(self)
		db.category = self.categoryID
		db.activity = "ALL"
		menu.offset = 0
		UpdateDropLabel()
		RefreshMenu()
	end)
	menu.tabs[i] = t
	return t
end

function RefreshMenu()
	local cats = Categories()
	local cur = CurrentCategory()
	local tabW = math.floor((MENU_W - 12 - 6) / math.max(#cats, 1))
	for i, c in ipairs(cats) do
		local t = menu.tabs[i] or MakeTab(i)
		t:ClearAllPoints()
		t:SetPoint("TOPLEFT", 3 + (i - 1) * tabW, -3)
		t:SetWidth(tabW)
		t.categoryID = c.id
		t.label:SetText(c.name)
		local on = cur and cur.id == c.id
		t.label:SetTextColor(unpack(on and C.text or C.muted))
		t.bar:SetShown(on)
		t:Show()
	end
	for i = #cats + 1, #menu.tabs do menu.tabs[i]:Hide() end

	local entries = menu.entries
	wipe(entries)
	if cur then
		local acts = CategoryActivities(cur.id)
		local suited = 0
		for _, a in ipairs(acts) do if Suits(a) then suited = suited + 1 end end
		entries[#entries + 1] = { key = "ALL", label = "All " .. cur.name, range = #acts .. "", accent = true }
		entries[#entries + 1] = { key = "LEVEL", label = "Around my level", range = suited .. "", accent = true }
		for _, a in ipairs(acts) do
			entries[#entries + 1] = { key = a.id, label = a.name, range = RangeText(a), dim = not Suits(a) }
		end
	end

	local shown = math.min(#entries, MENU_ROWS)
	menu.offset = math.min(math.max(menu.offset, 0), math.max(0, #entries - MENU_ROWS))
	for i, b in ipairs(menu.items) do
		local e = entries[i + menu.offset]
		b.entry = e
		if e then
			local selected = (db.activity == e.key) or (e.key == "ALL" and db.activity ~= "LEVEL" and type(db.activity) ~= "number")
			b.label:SetText(e.label)
			if e.accent then
				b.label:SetTextColor(C.accent[1], C.accent[2], C.accent[3])
			elseif e.dim then
				b.label:SetTextColor(unpack(C.muted))
			else
				b.label:SetTextColor(unpack(C.text))
			end
			b.range:SetText(e.range or "")
			b.mark:SetShown(selected)
			b:Show()
		else
			b:Hide()
		end
	end
	menu:SetHeight(TABS_H + 6 + math.max(shown, 1) * MENU_ROW_H)
end

menu:SetScript("OnMouseWheel", function(self, delta)
	self.offset = self.offset - delta * 3
	RefreshMenu()
end)
menu:SetScript("OnShow", function(self) self:RegisterEvent("GLOBAL_MOUSE_DOWN") end)
menu:SetScript("OnHide", function(self) self:UnregisterEvent("GLOBAL_MOUSE_DOWN") end)
menu:SetScript("OnEvent", function(self)
	if not self:IsMouseOver() and not dropBtn:IsMouseOver() then self:Hide() end
end)

dropBtn:SetScript("OnClick", function()
	if menu:IsShown() then
		menu:Hide()
	else
		menu.offset = 0
		RefreshMenu()
		menu:Show()
	end
end)

---------------------------------------------------------------------------
-- List yourself
--
-- Lists you (or your group, if you lead one) for the dungeon chosen in the
-- picker, or for every dungeon around your level. Roles are the same ones
-- Blizzard's Listing tab saves (C_LFGListRoles). Addons cannot write the
-- notes text on this client; that stays in Blizzard's Group Finder.
---------------------------------------------------------------------------

local LP_W = 300
local GREEN = ROLE_COLOR.HEALER

local listBtn = FlatButton(F, "List me", 92)
listBtn:SetPoint("RIGHT", closeBtn, "LEFT", -6, 0)
listBtn.dot = Fill(listBtn, GREEN, "OVERLAY")
listBtn.dot:SetSize(6, 6)
listBtn.dot:SetPoint("LEFT", 10, 0)
listBtn.dot:Hide()

local lp = CreateFrame("Frame", nil, F)
lp:SetFrameStrata("DIALOG")
lp:SetWidth(LP_W)
lp:SetPoint("TOPRIGHT", listBtn, "BOTTOMRIGHT", 0, -6)
lp:EnableMouse(true)
lp:Hide()
Surface(lp)

local lpTitle = Label(lp, 14, C.text)
lpTitle:SetPoint("TOPLEFT", 14, -14)
lpTitle:SetText("List yourself")

local lpStatus = Label(lp, 11, C.muted, "RIGHT")
lpStatus:SetPoint("TOPRIGHT", -14, -16)

local function SmallCaps(text, y)
	local fs = Label(lp, 10, C.faint)
	fs:SetPoint("TOPLEFT", 14, y)
	fs:SetText(text)
	return fs
end

SmallCaps("ROLES", -42)
local roleState = { tank = false, healer = false, dps = false }
local roleToggles = {}
local ROLE_KEYS = {
	{ key = "tank",   label = "Tank",   color = ROLE_COLOR.TANK },
	{ key = "healer", label = "Healer", color = ROLE_COLOR.HEALER },
	{ key = "dps",    label = "DPS",    color = ROLE_COLOR.DAMAGER },
}
local TOGGLE_W = math.floor((LP_W - 28 - 12) / 3)

local function PaintToggle(t)
	local c, on = t.spec.color, roleState[t.spec.key]
	t.bg:SetColorTexture(c[1], c[2], c[3], on and 0.92 or 0.10)
	SetOutline(t.edges, c[1], c[2], c[3], on and 0.0 or 0.45)
	if on then t.label:SetTextColor(1, 1, 1) else t.label:SetTextColor(c[1], c[2], c[3]) end
end

for i, spec in ipairs(ROLE_KEYS) do
	local t = CreateFrame("Button", nil, lp)
	t:SetSize(TOGGLE_W, 28)
	t:SetPoint("TOPLEFT", 14 + (i - 1) * (TOGGLE_W + 6), -56)
	t.spec = spec
	t.bg = NineSlice(t, "round", C.panel)
	t.edges = NineSlice(t, "ring", C.border, "BORDER")
	t.label = Label(t, 13, C.text, "CENTER")
	t.label:SetPoint("CENTER")
	t.label:SetText(spec.label)
	t:SetScript("OnClick", function(self)
		roleState[self.spec.key] = not roleState[self.spec.key]
		PaintToggle(self)
	end)
	roleToggles[i] = t
end

SmallCaps("FOR", -96)
local lpTarget = Label(lp, 13, C.text)
lpTarget:SetPoint("TOPLEFT", 14, -110)
lpTarget:SetPoint("RIGHT", lp, "RIGHT", -14, 0)
lpTarget:SetWordWrap(true)
lpTarget:SetHeight(32)
lpTarget:SetJustifyV("TOP")

local lpNote = Label(lp, 10, C.faint)
lpNote:SetPoint("TOPLEFT", 14, -146)
lpNote:SetPoint("RIGHT", lp, "RIGHT", -14, 0)
lpNote:SetWordWrap(true)
lpNote:SetText("Change the dungeon with the picker. Notes can only be written in Blizzard's Group Finder (I).")

local postBtn = FlatButton(lp, "List me", LP_W - 28)
postBtn:SetHeight(30)
postBtn:SetPoint("BOTTOMLEFT", 14, 14)
MakePrimary(postBtn)

local delistBtn = FlatButton(lp, "Remove listing", 0)
delistBtn:SetHeight(30)
delistBtn:SetPoint("BOTTOMRIGHT", -14, 14)
delistBtn.label:SetFont(FONT, 13, "")
delistBtn.label:SetTextColor(ROLE_COLOR.DAMAGER[1] + 0.08, ROLE_COLOR.DAMAGER[2] + 0.15, ROLE_COLOR.DAMAGER[3] + 0.15)

lp:SetHeight(146 + 28 + 14 + 30 + 14)

local function Say(text) print("|cff33ff99HackrLFG|r: " .. text) end

-- What we would list for: the picker's dungeon, or everything near your level.
local function ListingTarget()
	local cat = CurrentCategory()
	if not cat then return nil, "Group Finder isn't ready yet." end
	local acts = CategoryActivities(cat.id)
	if type(db.activity) == "number" then
		for _, a in ipairs(acts) do
			if a.id == db.activity then return { a.id }, a.name end
		end
	end
	if db.activity == "LEVEL" then
		local ids = {}
		for _, a in ipairs(acts) do if Suits(a) then ids[#ids + 1] = a.id end end
		if #ids > 0 then return ids, cat.name .. " around my level (" .. #ids .. ")" end
	end
	return nil, "Pick a dungeon, or \"Around my level\", in the picker first."
end

local function ActiveListing()
	if not (C_LFGList and C_LFGList.HasActiveEntryInfo) then return nil end
	local ok, has = pcall(C_LFGList.HasActiveEntryInfo)
	if not ok or Readable(has, false) ~= true then return nil end
	local okE, entry = pcall(C_LFGList.GetActiveEntryInfo)
	local ids = okE and type(entry) == "table" and Readable(entry.activityIDs, nil)
	if type(ids) == "table" and #ids > 0 then
		if #ids == 1 then return ActivityName(ids[1]) or "1 dungeon" end
		return #ids .. " dungeons"
	end
	return "a group"
end

local function UpdateListUI()
	if not db then return end
	local active = ActiveListing()
	listBtn.dot:SetShown(active ~= nil)
	listBtn.label:ClearAllPoints()
	if active then
		listBtn.label:SetText("Listed")
		listBtn.label:SetPoint("CENTER", 5, 0)
		lpStatus:SetText("|cff35b86eListed:|r " .. active)
		postBtn:SetWidth((LP_W - 28 - 8) / 2)
		postBtn.label:SetText("Update")
		delistBtn:SetWidth((LP_W - 28 - 8) / 2)
		delistBtn:Show()
	else
		listBtn.label:SetText("List me")
		listBtn.label:SetPoint("CENTER")
		lpStatus:SetText("Not listed")
		postBtn:SetWidth(LP_W - 28)
		postBtn.label:SetText("List me")
		delistBtn:Hide()
	end
	local ids, label = ListingTarget()
	lpTarget:SetText(label or "")
	lpTarget:SetTextColor(unpack(ids and C.text or C.muted))
end

local function LoadRoles()
	local roles
	if C_LFGListRoles and C_LFGListRoles.GetRoles then
		local ok, r = pcall(C_LFGListRoles.GetRoles)
		if ok and type(r) == "table" then roles = r end
	end
	roleState.tank = roles and roles.tank and true or false
	roleState.healer = roles and roles.healer and true or false
	roleState.dps = roles and roles.dps and true or false
	for _, t in ipairs(roleToggles) do PaintToggle(t) end
end

local pendingPost -- what we just asked for, so the result event can report it

local function Post()
	local ids, label = ListingTarget()
	if not ids then Say(label) return end
	if not (roleState.tank or roleState.healer or roleState.dps) then
		Say("pick at least one role.")
		return
	end
	if C_LFGListRoles and C_LFGListRoles.SetRoles then
		pcall(C_LFGListRoles.SetRoles, { tank = roleState.tank, healer = roleState.healer, dps = roleState.dps })
	end
	if not (C_LFGList and C_LFGList.CreateListing) then
		Say("this client doesn't let addons list you; use the Group Finder (I).")
		return
	end
	local update = ActiveListing() ~= nil
	pendingPost = { label = label, update = update }
	local ok, err = pcall(function()
		local data = { activityIDs = ids, newPlayerFriendly = false }
		if update then C_LFGList.UpdateListing(data) else C_LFGList.CreateListing(data) end
	end)
	if not ok then
		pendingPost = nil
		Say("couldn't list you (" .. tostring(err) .. ").")
	else
		lpStatus:SetText("Posting…")
	end
end

postBtn:SetScript("OnClick", Post)
delistBtn:SetScript("OnClick", function()
	local ok, err = pcall(C_LFGList.RemoveListing)
	if not ok then Say("couldn't remove your listing (" .. tostring(err) .. ").") end
end)

lp:SetScript("OnShow", function(self)
	LoadRoles()
	UpdateListUI()
	self:RegisterEvent("GLOBAL_MOUSE_DOWN")
end)
lp:SetScript("OnHide", function(self) self:UnregisterEvent("GLOBAL_MOUSE_DOWN") end)
lp:SetScript("OnEvent", function(self)
	if not self:IsMouseOver() and not listBtn:IsMouseOver() and not dropBtn:IsMouseOver() and not menu:IsMouseOver() then
		self:Hide()
	end
end)

listBtn:SetScript("OnClick", function()
	menu:Hide()
	lp:SetShown(not lp:IsShown())
end)

-- The picker changes what we would list for; keep the panel in step.
hooksecurefunc(dropBtn.label, "SetText", function()
	if lp:IsShown() then UpdateListUI() end
end)

local listWatch = CreateFrame("Frame")
listWatch:RegisterEvent("LFG_LIST_ACTIVE_ENTRY_UPDATE")
listWatch:RegisterEvent("GROUP_ROSTER_UPDATE")
listWatch:RegisterEvent("ADDON_ACTION_BLOCKED")
listWatch:RegisterEvent("ADDON_ACTION_FORBIDDEN")
listWatch:SetScript("OnEvent", function(_, event, addon)
	if event == "ADDON_ACTION_BLOCKED" or event == "ADDON_ACTION_FORBIDDEN" then
		if addon == ADDON_NAME and pendingPost then
			pendingPost = nil
			Say("the game blocked listing from an addon; use the Group Finder (I).")
		end
		return
	end
	if event == "LFG_LIST_ACTIVE_ENTRY_UPDATE" and pendingPost then
		Say((pendingPost.update and "listing changed to " or "listed for ") .. pendingPost.label .. ".")
		pendingPost = nil
	end
	UpdateListUI()
end)

---------------------------------------------------------------------------
-- Positioning, show/hide, events
---------------------------------------------------------------------------

local function Place()
	F:ClearAllPoints()
	if db.moved and db.pos then
		F:SetPoint(db.pos[1], UIParent, db.pos[2], db.pos[3], db.pos[4])
		return
	end
	local anchor = LFGParentFrame or LFGBrowseFrame
	if anchor and anchor:IsShown() then
		F:SetPoint("TOPLEFT", anchor, "TOPRIGHT", 12, 0)
	else
		F:SetPoint("CENTER", UIParent, "CENTER", 0, 40)
	end
end

---------------------------------------------------------------------------
-- Settings
--
-- A popover under the gear button in the header. Stored in db.scale (whole
-- window), db.textSize (listing text and levels), db.slotSize (the
-- Tank/Healer/DPS boxes) and db.autoShow.
---------------------------------------------------------------------------

-- Built inside its own function: the main chunk is at Lua's 200-local limit.
local ApplyLayout, sp
do (function()

	local TEXT_SIZES = {
		{ key = "small",   label = "Small",   delta = -1 },
		{ key = "default", label = "Default", delta = 0 },
		{ key = "large",   label = "Large",   delta = 2 },
		{ key = "xl",      label = "Larger",  delta = 4 },
	}
	local SLOT_SIZES = {
		{ key = "default", label = "Default", scale = 1 },
		{ key = "large",   label = "Large",   scale = 1.2 },
		{ key = "xl",      label = "Larger",  scale = 1.4 },
	}
	local SCALE_MIN, SCALE_MAX, SCALE_STEP = 0.7, 1.5, 0.05

	local function PickSize(options, key)
		local fallback
		for _, o in ipairs(options) do
			if o.key == key then return o end
			if o.key == "default" then fallback = o end
		end
		return fallback
	end

	-- Resize the listing rows for the text and slot size settings. The list
	-- keeps its height, so bigger rows just means fewer of them on screen.
	function ApplyLayout()
		local t = PickSize(TEXT_SIZES, db and db.textSize).delta
		local k = PickSize(SLOT_SIZES, db and db.slotSize).scale
		local sw, sh = math.floor(SLOT_W * k + 0.5), math.floor(SLOT_H * k + 0.5)
		local slotsW = #SLOT_ORDER * sw + (#SLOT_ORDER - 1) * SLOT_GAP
		local titleS, smallS = 13 + t, 11 + t
		local titleH, smallH = titleS + 2, smallS + 2
		local block = titleH + 1 + smallH
		local rowH = math.max(sh + 12, block + 5)
		local textTop = math.floor((rowH - block) / 2 + 0.5)
		local slotTop = (rowH - sh) / 2
		local textX = 6 + slotsW + 14
		local iconS = math.floor(16 * k + 0.5)
		local levelS = math.min(math.floor(13 * k + 0.5) + t, sh - 4)
		local letterS = math.floor(11 * k + 0.5) + t

		L.rowH = rowH
		L.bigRowH = math.max(rowH + sh + SLOT_GAP, textTop + block + 6 + smallH + 6)

		for _, row in ipairs(rows) do
			for s, slot in ipairs(row.slots) do
				local col = (s - 1) % #SLOT_ORDER
				local line = math.floor((s - 1) / #SLOT_ORDER)
				slot:SetSize(sw, sh)
				slot:ClearAllPoints()
				slot:SetPoint("TOPLEFT", 6 + col * (sw + SLOT_GAP), -(slotTop + line * (sh + SLOT_GAP)))
				slot.icon:SetSize(iconS, iconS)
				slot.level:SetFont(FONT, levelS, "")
				slot.empty:SetFont(FONT, letterS, "")
			end
			row.age:SetFont(FONT, smallS, "")
			row.age:SetWidth(34 + 3 * math.max(t, 0))
			row.title:SetFont(FONT, titleS, "")
			row.title:SetHeight(titleH)
			row.title:ClearAllPoints()
			row.title:SetPoint("TOPLEFT", textX, -textTop)
			row.title:SetPoint("RIGHT", row.age, "LEFT", -8, 0)
			row.notes:SetFont(FONT, smallS, "")
			row.notes:SetHeight(smallH)
			row.extra:SetFont(FONT, smallS, "")
			row.extra:SetHeight(smallH)
		end
		groupHead:SetPoint("TOPLEFT", PAD + slotsW + 20, -(colTop + 6))
		if F:IsShown() then Render() end
	end

	-- Scale the whole window. A window the player has dragged keeps its
	-- top-left corner where it is.
	local function ApplyScale(scale)
		scale = math.min(math.max(tonumber(scale) or 1, SCALE_MIN), SCALE_MAX)
		scale = math.floor(scale / SCALE_STEP + 0.5) * SCALE_STEP
		db.scale = math.abs(scale - 1) < 0.001 and nil or scale
		local old = F:GetScale()
		if math.abs(old - scale) < 0.001 then return end
		local left, top = F:GetLeft(), F:GetTop()
		F:SetScale(scale)
		if db.moved and left and top then
			local x, y = left * old / scale, top * old / scale
			F:ClearAllPoints()
			F:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", x, y)
			db.pos = { "TOPLEFT", "BOTTOMLEFT", x, y }
		end
	end

	-- Gear button (shadcn ghost icon button), between "List me" and close.
	local gearBtn = CreateFrame("Button", nil, F)
	gearBtn:SetSize(28, 28)
	gearBtn:SetPoint("RIGHT", closeBtn, "LEFT", -2, 0)
	gearBtn.bg = NineSlice(gearBtn, "round", { 0, 0, 0, 0 })
	gearBtn.icon = Icon(gearBtn, "gear", 15, C.muted)
	gearBtn.icon:SetPoint("CENTER")
	listBtn:ClearAllPoints()
	listBtn:SetPoint("RIGHT", gearBtn, "LEFT", -6, 0)

	local SP_W, SP_PAD = 300, 16
	sp = CreateFrame("Frame", nil, F)
	sp:SetFrameStrata("DIALOG")
	sp:SetWidth(SP_W)
	sp:SetPoint("TOPRIGHT", gearBtn, "BOTTOMRIGHT", 0, -6)
	sp:EnableMouse(true)
	sp:Hide()
	Surface(sp)

	local function PaintGear(hover)
		local open = sp:IsShown()
		gearBtn.bg:SetColorTexture(1, 1, 1, (open or hover) and 0.06 or 0)
		gearBtn.icon:SetVertexColor(unpack((open or hover) and C.text or C.muted))
	end
	gearBtn:SetScript("OnEnter", function(self)
		PaintGear(true)
		GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
		GameTooltip:AddLine("Settings", 1, 1, 1)
		GameTooltip:Show()
	end)
	gearBtn:SetScript("OnLeave", function() PaintGear(false); GameTooltip:Hide() end)

	-- Card header
	local spTitle = Label(sp, 15, C.text)
	spTitle:SetPoint("TOPLEFT", SP_PAD, -SP_PAD)
	spTitle:SetText("Settings")
	local spDesc = Label(sp, 12, C.muted)
	spDesc:SetPoint("TOPLEFT", spTitle, "BOTTOMLEFT", 0, -4)
	spDesc:SetText("Make HackrLFG easier to read.")

	local function Separator(y)
		local line = Fill(sp, C.border, "ARTWORK")
		line:SetHeight(1)
		line:SetPoint("TOPLEFT", 0, -y)
		line:SetPoint("TOPRIGHT", 0, -y)
	end

	-- shadcn form item: label, muted description, then the control.
	local function Field(y, label, desc)
		local l = Label(sp, 13, C.text)
		l:SetPoint("TOPLEFT", SP_PAD, -y)
		l:SetText(label)
		local d = Label(sp, 11, C.muted)
		d:SetPoint("TOPLEFT", SP_PAD, -(y + 18))
		d:SetText(desc)
		return l, d
	end

	-- shadcn ToggleGroup: a muted pill with the picked option raised.
	local function Segmented(y, options, onPick)
		local box = CreateFrame("Frame", nil, sp)
		box:SetPoint("TOPLEFT", SP_PAD, -y)
		box:SetPoint("TOPRIGHT", -SP_PAD, -y)
		box:SetHeight(30)
		NineSlice(box, "round", { 1, 1, 1, 0.05 }, "ARTWORK")
		local w = (SP_W - 2 * SP_PAD - 6 - (#options - 1) * 2) / #options
		box.items = {}
		for i, o in ipairs(options) do
			local b = CreateFrame("Button", nil, box)
			b:SetSize(w, 24)
			b:SetPoint("LEFT", 3 + (i - 1) * (w + 2), 0)
			b.bar = NineSlice(b, "round", C.badge, "ARTWORK", 1, 4)
			b.label = Label(b, 12, C.muted, "CENTER")
			b.label:SetPoint("CENTER")
			b.label:SetText(o.label)
			b.key = o.key
			b:SetScript("OnClick", function(self) onPick(self.key) end)
			b:SetScript("OnEnter", function(self) if not self.on then self.label:SetTextColor(unpack(C.text)) end end)
			b:SetScript("OnLeave", function(self) if not self.on then self.label:SetTextColor(unpack(C.muted)) end end)
			box.items[i] = b
		end
		function box:Set(key)
			for _, b in ipairs(self.items) do
				b.on = b.key == key
				b.bar:SetShown(b.on)
				b.label:SetTextColor(unpack(b.on and C.text or C.muted))
			end
		end
		return box
	end

	-- Window scale: shadcn Slider (track, green range, round thumb).
	local y = 66
	Separator(y - 12)
	Field(y, "Window scale", "Size of the whole window.")
	local scaleValue = Label(sp, 13, C.muted, "RIGHT")
	scaleValue:SetPoint("TOPRIGHT", -SP_PAD, -y)

	local slider = CreateFrame("Slider", nil, sp)
	slider:SetOrientation("HORIZONTAL")
	slider:SetPoint("TOPLEFT", SP_PAD, -(y + 40))
	slider:SetPoint("TOPRIGHT", -SP_PAD, -(y + 40))
	slider:SetHeight(18)
	slider:SetHitRectInsets(0, 0, -4, -4)
	slider:SetMinMaxValues(SCALE_MIN, SCALE_MAX)
	slider:SetValueStep(SCALE_STEP)
	slider:SetObeyStepOnDrag(true)
	slider:EnableMouseWheel(true)
	slider:SetThumbTexture(TEX .. "round")
	local thumb = slider:GetThumbTexture()
	thumb:SetSize(18, 18)
	thumb:SetAlpha(0)

	local track = CreateFrame("Frame", nil, slider)
	track:SetPoint("LEFT")
	track:SetPoint("RIGHT")
	track:SetHeight(6)
	track:SetFrameLevel(slider:GetFrameLevel() + 1)
	NineSlice(track, "round", { 1, 1, 1, 0.10 }, "ARTWORK", 0, 3)
	local range = CreateFrame("Frame", nil, track)
	range:SetPoint("TOPLEFT")
	range:SetPoint("BOTTOMLEFT")
	range:SetPoint("RIGHT", thumb, "CENTER")
	range:SetFrameLevel(slider:GetFrameLevel() + 2)
	NineSlice(range, "round", C.accent, "ARTWORK", 0, 3)
	local knob = CreateFrame("Frame", nil, slider)
	knob:SetSize(16, 16)
	knob:SetPoint("CENTER", thumb, "CENTER")
	knob:SetFrameLevel(slider:GetFrameLevel() + 3)
	NineSlice(knob, "round", C.popover, "ARTWORK", 0, 8)
	knob.edge = NineSlice(knob, "ring_sm", C.accent, "OVERLAY", 0, 8)

	-- The window (and this panel) only rescales when the mouse is let go;
	-- rescaling mid-drag would move the slider out from under the cursor.
	slider:SetScript("OnValueChanged", function(self, v)
		v = math.floor(v / SCALE_STEP + 0.5) * SCALE_STEP
		scaleValue:SetText(math.floor(v * 100 + 0.5) .. "%")
		if not self.dragging and not self.syncing then ApplyScale(v) end
	end)
	slider:SetScript("OnMouseDown", function(self) self.dragging = true end)
	slider:SetScript("OnMouseUp", function(self)
		self.dragging = false
		ApplyScale(self:GetValue())
	end)
	slider:SetScript("OnMouseWheel", function(self, delta)
		self:SetValue(self:GetValue() + delta * SCALE_STEP)
	end)
	slider:SetScript("OnEnter", function() knob.edge:SetColorTexture(unpack(PRIMARY_HOVER)) end)
	slider:SetScript("OnLeave", function() knob.edge:SetColorTexture(unpack(C.accent)) end)

	-- Text size / role slot size
	y = y + 40 + 18 + 20
	Field(y, "Text size", "Group names, notes, levels and age.")
	local textSeg
	textSeg = Segmented(y + 40, TEXT_SIZES, function(key)
		db.textSize = key ~= "default" and key or nil
		ApplyLayout()
		textSeg:Set(key)
	end)

	y = y + 40 + 30 + 20
	Field(y, "Role slot size", "The Tank, Healer and DPS boxes.")
	local slotSeg
	slotSeg = Segmented(y + 40, SLOT_SIZES, function(key)
		db.slotSize = key ~= "default" and key or nil
		ApplyLayout()
		slotSeg:Set(key)
	end)

	-- Open with the Group Finder: shadcn Switch, the whole row clickable.
	y = y + 40 + 30 + 20
	Separator(y - 4)
	y = y + 12
	local autoRow = CreateFrame("Button", nil, sp)
	autoRow:SetPoint("TOPLEFT", 0, -y)
	autoRow:SetPoint("TOPRIGHT", 0, -y)
	autoRow:SetHeight(34)
	local autoLabel = Label(autoRow, 13, C.text)
	autoLabel:SetPoint("TOPLEFT", SP_PAD, 0)
	autoLabel:SetText("Open with Group Finder")
	local autoDesc = Label(autoRow, 11, C.muted)
	autoDesc:SetPoint("TOPLEFT", SP_PAD, -18)
	autoDesc:SetText("Show this window when you press I.")

	local switch = CreateFrame("Frame", nil, autoRow)
	switch:SetSize(36, 20)
	switch:SetPoint("RIGHT", -SP_PAD, 0)
	switch.track = NineSlice(switch, "round", C.border, "ARTWORK", 0, 10)
	switch.knob = CreateFrame("Frame", nil, switch)
	switch.knob:SetSize(16, 16)
	switch.knob.fill = NineSlice(switch.knob, "round", C.text, "ARTWORK", 0, 8)
	function switch:Set(on)
		self.knob:ClearAllPoints()
		if on then
			self.knob:SetPoint("RIGHT", -2, 0)
			self.track:SetColorTexture(unpack(C.accent))
			self.knob.fill:SetColorTexture(unpack(C.popover))
		else
			self.knob:SetPoint("LEFT", 2, 0)
			self.track:SetColorTexture(0.25, 0.25, 0.27, 1)
			self.knob.fill:SetColorTexture(unpack(C.text))
		end
	end
	autoRow:SetScript("OnClick", function()
		db.autoShow = not db.autoShow
		switch:Set(db.autoShow)
	end)

	-- Footer: two outline buttons.
	y = y + 34 + 16
	Separator(y)
	y = y + 14
	local BTN_W = (SP_W - 2 * SP_PAD - 8) / 2
	local resetPosBtn = FlatButton(sp, "Reset position", BTN_W)
	resetPosBtn:SetPoint("TOPLEFT", SP_PAD, -y)
	local resetSizeBtn = FlatButton(sp, "Reset sizes", BTN_W)
	resetSizeBtn:SetPoint("TOPRIGHT", -SP_PAD, -y)
	sp:SetHeight(y + 28 + SP_PAD)

	local function SyncSettings()
		slider.syncing = true
		slider:SetValue(db.scale or 1)
		slider.syncing = false
		scaleValue:SetText(math.floor((db.scale or 1) * 100 + 0.5) .. "%")
		textSeg:Set(PickSize(TEXT_SIZES, db.textSize).key)
		slotSeg:Set(PickSize(SLOT_SIZES, db.slotSize).key)
		switch:Set(db.autoShow)
	end

	resetPosBtn:SetScript("OnClick", function()
		db.moved, db.pos = nil, nil
		Place()
	end)
	resetSizeBtn:SetScript("OnClick", function()
		db.textSize, db.slotSize = nil, nil
		ApplyScale(1)
		ApplyLayout()
		SyncSettings()
	end)

	sp:SetScript("OnShow", function(self)
		SyncSettings()
		PaintGear(false)
		self:RegisterEvent("GLOBAL_MOUSE_DOWN")
	end)
	sp:SetScript("OnHide", function(self)
		self:UnregisterEvent("GLOBAL_MOUSE_DOWN")
		PaintGear(gearBtn:IsMouseOver())
	end)
	sp:SetScript("OnEvent", function(self)
		if not self:IsMouseOver() and not gearBtn:IsMouseOver() then self:Hide() end
	end)
	gearBtn:SetScript("OnClick", function()
		menu:Hide()
		lp:Hide()
		sp:SetShown(not sp:IsShown())
	end)
end)() end

F:SetScript("OnShow", function() Place(); UpdateDropLabel(); UpdateSortLabel(); UpdateClassChips(); UpdateWhisperBox(); UpdateListUI(); Rebuild() end)
F:SetScript("OnHide", function() search:ClearFocus(); whisperBox:ClearFocus(); menu:Hide(); lp:Hide(); sp:Hide() end)

local autoShown = false
local hooked = {}
local function HookBlizzard()
	for _, name in ipairs({ "LFGParentFrame", "LFGBrowseFrame" }) do
		local frame = _G[name]
		if frame and not hooked[name] then
			hooked[name] = true
			frame:HookScript("OnShow", function()
				if db and db.autoShow and not F:IsShown() then
					autoShown = true
					F:Show()
				end
			end)
			frame:HookScript("OnHide", function()
				if autoShown and not (LFGParentFrame and LFGParentFrame:IsShown()) then
					autoShown = false
					F:Hide()
				end
			end)
		end
	end
end

F:RegisterEvent("ADDON_LOADED")
F:RegisterEvent("PLAYER_LOGIN")
F:RegisterEvent("LFG_LIST_SEARCH_RESULTS_RECEIVED")
F:RegisterEvent("LFG_LIST_SEARCH_RESULT_UPDATED")
F:RegisterEvent("LFG_LIST_SEARCH_FAILED")
F:SetScript("OnEvent", function(_, event, arg1)
	if event == "ADDON_LOADED" then
		if arg1 == ADDON_NAME then
			HackrLFGDB = HackrLFGDB or {}
			db = HackrLFGDB
			if db.autoShow == nil then db.autoShow = true end
			if db.activity == nil then db.activity = "ALL" end
			F:SetScale(db.scale or 1)
			ApplyLayout()
		end
		HookBlizzard()
	elseif event == "PLAYER_LOGIN" then
		HookBlizzard()
	elseif event == "LFG_LIST_SEARCH_FAILED" then
		if F:IsShown() then countText:SetText("Search failed — try again") end
	else
		QueueRebuild()
	end
end)

SLASH_HACKRLFG1 = "/gl"
SLASH_HACKRLFG2 = "/hackrlfg"
SLASH_HACKRLFG3 = "/hlfg"
SlashCmdList.HACKRLFG = function(msg)
	msg = (msg or ""):lower():match("^%s*(.-)%s*$")
	if msg == "auto" then
		db.autoShow = not db.autoShow
		print("|cff33ff99HackrLFG|r: open with Group Finder " .. (db.autoShow and "ON" or "OFF"))
	elseif msg == "reset" then
		db.moved, db.pos = nil, nil
		if F:IsShown() then Place() end
		print("|cff33ff99HackrLFG|r: position reset.")
	elseif msg == "settings" or msg == "config" or msg == "options" then
		autoShown = false
		F:Show()
		sp:Show()
	elseif msg == "help" then
		print("|cff33ff99HackrLFG|r commands (/hlfg, /hackrlfg or /gl):")
		print("  |cffffffff/hlfg|r  show or hide the window")
		print("  |cffffffff/hlfg auto|r  open with the Group Finder on/off")
		print("  |cffffffff/hlfg settings|r  window scale, text size and more")
		print("  |cffffffff/hlfg reset|r  move the window back to its default spot")
	else
		autoShown = false
		F:SetShown(not F:IsShown())
	end
end
