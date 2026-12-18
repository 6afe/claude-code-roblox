--!strict
--[[
	PerfBudget.luau — mobile performance budgets as data + a judge.

	Pure module: no game services, no Instances. Safe on client,
	server, or in a Lune/TestEZ test. Pair with PerfMonitor.luau
	(which measures frame times) and the roblox-performance skill
	(which explains how to profile). This module answers one
	question mechanically: "does this measured sample pass the tier
	we ship to?"

		local PerfBudget = require(...)
		local report = PerfBudget.Evaluate("Low", {
			FrameP95Ms = 28, HitchesPerMinute = 1, MemoryMb = 640,
			Instances = 7200, Triangles = 132000, TextureMb = 110,
			Particles = 1200, Characters = 14, JoinSeconds = 12,
			NetworkKbPerSecond = 41,
		})
		print(PerfBudget.FormatReport(report)) -- grep-able PASS/FAIL rows

	Trust/honesty model:
	- Numbers are STARTING budgets to validate on your weakest real
	  device, not platform limits and not a promise that passing
	  them feels good. The Low tier is a ship gate only if low-end
	  Android is actually your audience.
	- Missing measurements report MEASURE, never PASS. A budget you
	  did not measure is not a budget you met — Evaluate returns
	  Pass = false while any row is unmeasured, so CI cannot go
	  green on absent data.
	- Graphics/streaming scale between tiers; gameplay never does.
]]

export type TierName = "Low" | "Mid" | "High"

export type Budget = {
	FrameP95Ms: number,
	HitchesPerMinute: number,
	MemoryMb: number,
	Instances: number,
	Triangles: number,
	TextureMb: number,
	Particles: number,
	Characters: number,
	JoinSeconds: number,
	NetworkKbPerSecond: number,
}

export type Sample = {
	FrameP95Ms: number?,
	HitchesPerMinute: number?,
	MemoryMb: number?,
	Instances: number?,
	Triangles: number?,
	TextureMb: number?,
	Particles: number?,
	Characters: number?,
	JoinSeconds: number?,
	NetworkKbPerSecond: number?,
}

export type Row = {
	Name: string,
	Budget: number,
	Measured: number?,
	Status: string, -- "PASS" | "FAIL" | "MEASURE"
}

export type Report = {
	Tier: TierName,
	Pass: boolean,
	Rows: { Row },
}

local PerfBudget = {}

PerfBudget.Tiers = {
	Low = {
		FrameP95Ms = 33,
		HitchesPerMinute = 2,
		MemoryMb = 700,
		Instances = 8000,
		Triangles = 150000,
		TextureMb = 128,
		Particles = 1500,
		Characters = 16,
		JoinSeconds = 15,
		NetworkKbPerSecond = 50,
	},
	Mid = {
		FrameP95Ms = 22,
		HitchesPerMinute = 1,
		MemoryMb = 1100,
		Instances = 15000,
		Triangles = 400000,
		TextureMb = 256,
		Particles = 4000,
		Characters = 32,
		JoinSeconds = 10,
		NetworkKbPerSecond = 50,
	},
	High = {
		FrameP95Ms = 16.6,
		HitchesPerMinute = 0,
		MemoryMb = 1600,
		Instances = 30000,
		Triangles = 1000000,
		TextureMb = 512,
		Particles = 10000,
		Characters = 64,
		JoinSeconds = 6,
		NetworkKbPerSecond = 50,
	},
} :: { [TierName]: Budget }

-- Per-system sustained network ceilings (msgs/s per player). Snapshot
-- systems (inventory/trade/quest/player-state) send on change only;
-- a system that needs a per-frame remote is redesigned, not budgeted.
PerfBudget.NetworkRows = {
	CombatFeedback = 10,
	AbilityState = 2,
	InventorySnapshot = 2,
	TradeSync = 2,
	QuestSync = 1,
	PlayerStateSync = 2,
	MatchmakingStatus = 1,
} :: { [string]: number }

local ROW_ORDER = {
	"FrameP95Ms",
	"HitchesPerMinute",
	"MemoryMb",
	"Instances",
	"Triangles",
	"TextureMb",
	"Particles",
	"Characters",
	"JoinSeconds",
	"NetworkKbPerSecond",
}

function PerfBudget.Evaluate(tier: TierName, sample: Sample): Report
	local budget = PerfBudget.Tiers[tier]
	assert(budget, "unknown tier " .. tostring(tier))
	local rows: { Row } = {}
	local pass = true
	for _, name in ROW_ORDER do
		local limit = (budget :: any)[name] :: number
		local measured = (sample :: any)[name] :: number?
		local status: string
		if measured == nil or measured ~= measured then
			status = "MEASURE"
			pass = false
		elseif measured <= limit then
			status = "PASS"
		else
			status = "FAIL"
			pass = false
		end
		table.insert(rows, {
			Name = name,
			Budget = limit,
			Measured = measured,
			Status = status,
		})
	end
	return { Tier = tier, Pass = pass, Rows = rows }
end

function PerfBudget.FormatReport(report: Report): string
	local lines: { string } = {}
	table.insert(
		lines,
		string.format(
			"[perf-budget] tier=%s verdict=%s",
			report.Tier,
			if report.Pass then "PASS" else "FAIL"
		)
	)
	for _, row in report.Rows do
		local measuredText = if row.Measured ~= nil
			then string.format("%.1f", row.Measured)
			else "unmeasured"
		table.insert(
			lines,
			string.format("  %-20s %-7s measured=%s budget=%.1f", row.Name, row.Status, measuredText, row.Budget)
		)
	end
	return table.concat(lines, "\n")
end

return PerfBudget
