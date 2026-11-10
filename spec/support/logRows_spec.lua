local LogFormat = require("src.utils.logFormat")
local LogRows = require("spec.support.logRows")

describe("LogRows", function()
  local function emitted(rows, totals)
    local captured
    local Logger = require("src.utils.logger")
    local stub = require("luassert.stub")
    local logStub = stub(Logger, "log")
    local report = LogFormat.report("TAG", "side=Taiwan", "Do things")
    for _, row in ipairs(rows) do report.add(row.tag, row.fields, row.details) end
    report.emit(totals)
    captured = logStub.calls[1].vals[2]
    logStub:revert()
    return captured
  end

  it("should read rows, quoted values and header totals from a report", function()
    local message = emitted({
      { tag = "OK", fields = { unit = "A Bn, 1st Bde", action = "built", launcher = "1/1" },
        details = { { tag = "SKIP", fields = { reason = "none" } } } },
      { tag = "WARN", fields = { unit = "B", reason = "late" } },
    }, { mode = "auto" })

    local parsed = LogRows.parse(message)

    assert.are.equal("auto", parsed.header.mode)
    assert.are.equal("2", parsed.header.total)
    assert.are.equal("OK", parsed.rows[1].tag)
    assert.are.equal("A Bn, 1st Bde", parsed.rows[1].fields.unit)
    assert.are.equal("1/1", parsed.rows[1].fields.launcher)
    assert.are.equal(2, parsed.rows[2].depth)
    assert.are.equal("late", LogRows.find(message, { unit = "B" }).fields.reason)
    assert.is_nil(LogRows.find(message, { unit = "C" }))
  end)

  it("should read a lone line", function()
    local parsed = LogRows.parse(LogFormat.line("WARN", { unit = "FU1", reason = "no_buildings_in_mask" }))

    assert.are.equal("WARN", parsed.rows[1].tag)
    assert.are.equal(0, parsed.rows[1].depth)
    assert.are.equal("no_buildings_in_mask", parsed.rows[1].fields.reason)
  end)
end)
